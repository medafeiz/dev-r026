#pragma once
#include <metal_stdlib>
using namespace metal;

struct Frame {
    float4x4 clip, inverseClip, lastClip, lightClip;
    float4 eye, sun, previous, params, gi, spec, limits, effects, medium, sky, post, grading, target, jitter, edit, lamp;
    float4 solar, moon, weather, atmosphere;
};
// params = frame number, history cap, reset, path
// gi/spec = bounces, samples, divisor, range
// limits = GI gain, spec cutoff, interfaces, caustic mode
// effects = shadow samples, shadow range, sun radius, transmit shadow
// medium = AO samples, AO range, camera medium, max visible distance
// sky = cloud mode, volume, time in seconds, brightness
// post = bloom, shutter, focus, vignette
// grading = grain, exposure, curve, EDR headroom
// jitter = current and previous subpixel offsets
struct Hit { float3 p; uint code; float t; };
struct Surface {
    float3 p, n, axis, color;
    float rough, metalness, glow, opacity;
    uint id, outside;
};
struct Emitter { float4 center, color, direction; };
struct Atlas {
    texture2d_array<float> tex;
    sampler smp;
    constant Emitter *lights;
    constant uint *faces;
};
static inline float coneFactor(Emitter e,float3 direction) {
    if(e.direction.w<0) return 1;
    float inner=mix(e.direction.w,1.f,0.35f);
    return smoothstep(e.direction.w,inner,dot(direction,e.direction.xyz));
}
constant float pi = 3.14159265f;
static inline float peak(float3 c) { return max(c.r,max(c.g,c.b)); }
static inline float rnd(thread uint &s) {
    s = 1664525u*s+1013904223u;
    uint x = ((s >> ((s >> 28u)+4u)) ^ s)*277803737u;
    return float((x >> 22u)^x)*2.3283064e-10f;
}
static inline float3 direction(float3 n,float cosine,float angle) {
    float3 a = normalize(cross(abs(n.y)<0.99f ? float3(0,1,0) : float3(1,0,0),n));
    return cosine*n + sqrt(saturate(1-cosine*cosine))*(a*cos(angle)+cross(n,a)*sin(angle));
}
static inline float2 ndc(float2 uv) { return uv*float2(2,-2)+float2(-1,1); }
static inline float2 project(float4 p) { return p.xy/p.w*float2(0.5,-0.5)+0.5; }
static inline float3 reconstruct(float2 uv, float z, constant Frame &f) {
    float4 w = f.inverseClip*float4(ndc(uv),z,1);
    return w.xyz/w.w;
}
static inline float3 normalFor(uint code) {
    float3 n=0;
    n[(code&7u)/2u]=(code&1u) ? -1.f : 1.f;
    return n;
}
// Face (3 bits), material (8), outside medium (8), dynamic flag (19), biome (20...21).
static inline bool clearBlock(uint m) { return (m>=10 && m<=12) || (m>=20 && m<=35); }
static inline float2 surfaceUV(float3 p,float3 axis) {
    return float2(abs(axis.x)>0 ? p.z : p.x,abs(axis.y)>0 ? p.z : -p.y);
}
static inline bool covered(uint code,float3 p,texture2d_array<float> tex,constant uint *faces) {
    uint id=(code>>3u)&255u;
    if(id<7 || id>9) return true;
    constexpr sampler mask(coord::normalized,address::repeat,filter::nearest);
    return tex.sample(mask,surfaceUV(p,normalFor(code)),faces[id*6+(code&7u)],level(0)).a>=0.5;
}
static inline float3 decodeSRGB(float3 c) {
    return select(c/12.92f,powr((c+0.055f)/1.055f,float3(2.4f)),c>0.04045f);
}
static inline float ior(uint m) { return m==10 ? 1.333 : m==12 ? 1.62 : m==35 ? 1.74 : clearBlock(m) ? 1.51 : 1; }
// Per-block extinction in linear RGB for the 16 tinted media. All channels
// remain nonnegative so longer paths can only lose transmitted energy.
constant float3 glassLoss[16] = {
    {0.04,0.68,0.81},{0.09,1.53,1.78},{0.04,0.18,1.36},{0.44,0.04,1.32},
    {1.72,0.16,0.85},{1.82,0.21,0.39},{1.25,0.07,0.02},{0.81,0.31,0.03},
    {1.42,1.05,0.07},{0.56,0.82,0.03},{0.23,1.14,0.08},{0.04,0.83,0.26},
    {0.91,0.87,0.78},{0.14,0.05,0.02},{0.09,0.08,0.06},{0.64,0.11,0.08}
};
static inline float3 absorption(uint m) {
    if(m>=20 && m<=35) return glassLoss[m-20];
    return m==10 ? float3(0.14,0.046,0.021) : m==12 ? float3(0.04,0.45,1.42) :
           m==11 ? float3(0.055,0.018,0.012) : float3(0);
}
static inline float3 haze(float3 color,uint m,float d) {
    float3 transmission=exp(-absorption(m)*d);
    return color*transmission + (m==10 ? float3(0.018,0.15,0.19)*(1-transmission) : float3(0));
}
static inline Surface material(Hit h,float3 outgoing,Atlas atlas,constant Frame &f) {
    uint id=(h.code>>3u)&255u;
    uint slice=atlas.faces[id*6+(h.code&7u)];
    float3 axis=normalFor(h.code);
    float3 n=dot(axis,outgoing)>0 ? axis : -axis;
    float3 u=abs(axis.x)>0 ? float3(0,0,1) : float3(1,0,0);
    float3 v=abs(axis.y)>0 ? float3(0,0,1) : float3(0,-1,0);
    float2 uv=surfaceUV(h.p,axis);
    float invSize=max(0.00002f,h.t*f.target.w);
    float2 gradX=float2(invSize/max(0.15f,abs(dot(n,outgoing))),0);
    float2 gradY=float2(0,invSize);
    if (f.previous.w>0.5) {
        float relief=atlas.tex.sample(atlas.smp,uv,slice+2,level(0)).a-0.5;
        uv+=relief*0.045*float2(dot(outgoing,u),dot(outgoing,v))/max(0.24f,abs(dot(n,outgoing)));
    }
    float4 base=atlas.tex.sample(atlas.smp,uv,slice,gradient2d(gradX,gradY));
    float3 mer=atlas.tex.sample(atlas.smp,uv,slice+1,gradient2d(gradX,gradY)).rgb;
    if(!clearBlock(id) && mer.g<0.01 && mer.r<0.5) {
        float wet=f.weather.z*saturate(axis.y*0.72f+0.28f);
        base.rgb*=1-0.19f*wet;
        mer.b=mix(mer.b,0.19f,wet);
    }
    if((id==1 && (h.code&7u)!=3) || id==7 || id==8) {
        uint biome=(h.code>>20u)&3u;
        float3 foliage=biome==1 ? float3(1.02,0.96,0.58) : biome==2 ? float3(0.60,0.93,0.79) :
                       biome==3 ? float3(0.49,1.09,0.55) : float3(0.72,1.08,0.50);
        // Only neutral foliage texels accept a biome tint. Colored dirt on
        // grass sides, already painted blades, wood and flowers keep their RGB.
        float chroma=peak(base.rgb)-min(base.r,min(base.g,base.b));
        base.rgb*=mix(foliage,float3(1),smoothstep(0.025f,0.11f,chroma));
    }
    if (f.eye.w>0) {
        float2 xy=atlas.tex.sample(atlas.smp,uv,slice+2,gradient2d(gradX,gradY)).rg*2-1;
        n=normalize(n+u*xy.x-v*xy.y);
    }
    if (id==10 && abs(axis.y)>0.5) {
        n=normalize(n+float3(0.065*sin(h.p.x*3.7+f.sky.z*1.9),0,0.049*cos(h.p.z*4.2-f.sky.z*1.5)));
    }
    float opacity=clearBlock(id) ? min(base.a,id==10 ? 0.07f : 0.10f) : 1.f;
    float glow=mer.g*6;
    if(id>=50 && id<=52) {
        float3 center=floor(h.p-axis*0.002f)+0.5f;
        for(uint j=0;j<uint(f.lamp.x);j++) {
            Emitter e=atlas.lights[j];
            if(all(e.center.xyz==center)) {
                base.rgb=e.color.rgb;
                glow=e.center.w*coneFactor(e,outgoing);
                break;
            }
        }
    }
    return {h.p,n,axis,decodeSRGB(base.rgb),max(0.04f,mer.b),mer.r,glow,opacity,id,(h.code>>11u)&255u};
}
static inline float3 fresnel(float3 f0,float nv) { return f0+(1-f0)*powr(saturate(1-nv),5.f); }
static inline float3 f0(Surface s) {
    float i=ior(s.id);
    float r=(i-1)/(i+1);
    return mix(float3(clearBlock(s.id) ? r*r : 0.04f),s.color,s.metalness);
}
static inline float smith(float nv,float a2) { return 2*nv/max(0.0001f,nv+sqrt(a2+(1-a2)*nv*nv)); }
static inline float3 diffuse(Surface s) { return s.color*(1-s.metalness)*(clearBlock(s.id) ? s.opacity : 1.f); }
static inline float3 brdf(Surface s,float3 wo,float3 wi) {
    float3 h=normalize(wo+wi);
    float nl=saturate(dot(s.n,wi)), nv=max(0.001f,dot(s.n,wo)), nh=saturate(dot(s.n,h));
    float a2=powr(s.rough,4.f);
    float t=nh*nh*(a2-1)+1;
    float D=a2/max(1e-10f,pi*t*t);
    float3 F=fresnel(f0(s),dot(wo,h));
    return (1-F)*diffuse(s)*(nl/pi)+F*D*smith(nv,a2)*smith(nl,a2)/(4*nv);
}
// Projected solid angle approximation for a unit emitter. Visibility in the
// hardware path is traced to just before the emitter's near face.
static inline float3 incidentLamp(Emitter e,Surface s,float3 wo,thread float3 &wi,thread float &reach) {
    float3 delta=e.center.xyz-s.p;
    float dist=length(delta);
    if(dist<=0.5 || dist>48) return 0;
    wi=delta/dist;
    reach=dist-0.5/peak(abs(wi))-0.004;
    if(reach<=0.003 || dot(wi,s.n)<=0) return 0;
    float projected=dot(abs(wi),float3(1));
    float falloff=projected/(dist*dist+0.25f);
    return brdf(s,wo,wi)*decodeSRGB(e.color.rgb)*e.center.w*coneFactor(e,-wi)*falloff;
}
static inline float3 sunlight(constant Frame &f) {
    return mix(float3(1,0.46,0.22),float3(1,0.94,0.81),smoothstep(0.f,0.42f,f.sun.y))*f.sun.w;
}
static inline float hashCloud(float3 p) {
    float3 q=fract(p*float3(0.1031,0.11369,0.13787));
    q+=dot(q,q.yzx+19.19);
    return fract((q.x+q.y)*q.z);
}
static inline float3 skyLight(float3 d,constant Frame &f,bool disc) {
    float t=powr(saturate(d.y+0.015),0.42f);
    float3 color=mix(float3(0.71,0.82,0.97),float3(0.095,0.35,0.83),t)*f.sky.w;
    float mu=saturate(dot(d,f.sun.xyz));
    color+=sunlight(f)*(0.06*powr(mu,20.f)+0.015*powr(mu,3.f));
    if (disc) color+=sunlight(f)*smoothstep(0.99994f,0.99999f,mu)*3;
    if (disc && d.y>0.04 && f.sky.x>0) {
        float density=0;
        int steps=f.sky.x==1 ? 1 : 9;
        for(int i=0;i<steps;i++) {
            float3 p=(f.eye.xyz+d*((146+i*1.5-f.eye.y)/d.y)+float3(f.sky.z,0,0))/14;
            float a=hashCloud(floor(p));
            if(steps>1) {
                float2 w=smoothstep(float2(0),float2(1),fract(p.xz));
                float3 k=floor(p);
                a=mix(mix(a,hashCloud(k+float3(1,0,0)),w.x),
                      mix(hashCloud(k+float3(0,0,1)),hashCloud(k+float3(1,0,1)),w.x),w.y);
            }
            density+=smoothstep(0.56f,0.83f,a)/float(steps);
        }
        color=mix(color,float3(f.sky.w*1.35),density*0.85);
    }
    return color;
}
static inline float visibilityMap(float3 p,depth2d<float> shadow,constant Frame &f) {
    float4 q=f.lightClip*float4(p,1);
    float2 uv=project(q);
    if(any(uv<0)||any(uv>1)||q.z>1||q.z<0) return 1;
    constexpr sampler cmp(coord::normalized, filter::linear, address::clamp_to_edge, compare_func::less_equal);
    return shadow.sample_compare(cmp,uv,q.z-0.001,level(0));
}
static inline float atmosphericLoss(Hit h,constant Frame &f) {
    float amount=smoothstep(f.medium.w*0.63,f.medium.w,h.t);
    return f.sky.y>0 ? max(amount,1-exp(-h.t*0.009f)) : amount;
}
static inline float3 finish(float3 c,Hit h,float3 d,constant Frame &f,depth2d<float> shadow) {
    float3 air=skyLight(d,f,false);
    float amount=atmosphericLoss(h,f);
    if(f.sky.y>0) {
        float inscatter=0;
        for(int i=0;i<6;i++) inscatter+=visibilityMap(f.eye.xyz+d*h.t*(i+0.5)/6,shadow,f)/6;
        air+=inscatter*sunlight(f)*powr(saturate(dot(d,f.sun.xyz)),8.f)*0.14;
    }
    float3 edge=abs(h.p-f.target.xyz-0.5);
    if(all(edge<=0.502) && int(edge.x>0.472)+int(edge.y>0.472)+int(edge.z>0.472)>=2) c+=0.43;
    return haze(mix(c,air,amount),uint(f.medium.z),h.t);
}
