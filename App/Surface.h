#pragma once
#include <metal_stdlib>
using namespace metal;

struct Frame {
    float4x4 clip, inverseClip, lastClip, lightClip;
    float4 eye, sun, previous, params, gi, spec, limits, effects, medium, sky, post, grading, target, jitter, edit, lamp;
    float4 solar, moon, weather, atmosphere;
};
// solar.w = artistic daylight shadow strength (eclipse is applied on CPU)
// atmosphere.w = day-blended night environment scale
// params = frame number, history cap, reset, path
// gi/spec = bounces, samples, divisor, range
// limits = GI gain, spec cutoff, interfaces, caustic mode
// effects = shadow samples, shadow range, sun radius, RT terrain radius (negative disables colored transmission)
// medium = AO samples, AO range, camera medium, max visible distance
// sky = cloud mode, volume, time in seconds, brightness
// post = bloom, shutter, focus, vignette
// grading = grain, exposure, curve, EDR headroom
// jitter = current and previous subpixel offsets
// lamp = emitter count, exposed to rain, signed refresh period (+ peripheral GI), previous wind time
static inline float peripheralRate(float2 uv,float rate,bool enabled) {
    float2 v=uv*2-1;
    return enabled && dot(v,v)>0.72f ? max(0.25f,rate*0.5f) : rate;
}
// The four phases cover every 2x2 group, including the quarter-rate
// pattern. Half rate is a superset so neighboring rate bands agree.
static inline uint2 sampleOwner(float4 config,uint2 tid,uint frame) {
    uint div=uint(config.z);
    uint2 cell=tid/div;
    if(config.y<0.5f) cell=(cell&~1u)+uint2((frame^(frame>>1u))&1u,(frame>>1u)&1u);
    else if(config.y<1) cell.x=(cell.x&~1u)+((frame^cell.y)&1u);
    return cell*div+div/2u;
}
static inline int sampleBudget(float4 config,uint2 tid,uint frame) {
    return config.x>0 && all(sampleOwner(config,tid,frame)==tid) ? int(max(1.f,config.y)) : 0;
}
// Static voxel faces have a constant coordinate along their normal. Keep its
// two low bits in unused raster fields (18 and 23). This separates adjacent
// terraces even when their depth difference falls inside the sparse gate.
// Actors and instruments already use these fields for their packed normals.
static inline uint layerCode(uint code,float3 point) {
    if(code==0 || (code&524288u)!=0) return code;
    uint axis=(code&7u)/2u;
    uint plane=uint(int(floor(point[axis])));
    return code|((plane&1u)<<18u)|((plane&2u)<<22u);
}
// Store 24 bits exactly in two signed half-float integers. Use -1 for
// a signed zero payload so the high flags cannot disappear on comparison.
static inline float2 historyKey(uint code) {
    float2 v=float2(code&2047u,(code>>11u)&2047u);
    if(code&4194304u) v.x=-1-v.x;
    if(code&8388608u) v.y=-1-v.y;
    return v;
}
static inline bool sameLayer(uint code,float z,uint other,float oz) {
    return code==other && abs(z-oz)<=max(0.000015f,(1-z)*0.065f);
}
static inline int guidedBudget(float4 config,uint2 tid,uint frame,uint code,float z,
                               texture2d<float,access::read> codes,depth2d<float> depth) {
    if(config.x==0) return 0;
    uint2 q=sampleOwner(config,tid,frame);
    if(all(q==tid)) return int(max(1.f,config.y));
    // An undersampled silhouette cannot borrow a different surface. Trace
    // one current-frame path locally rather than leaving a permanent hole.
    if(any(q>=uint2(codes.get_width(),codes.get_height()))) return 1;
    return sameLayer(code,z,uint(codes.read(q).r),depth.read(q)) ? 0 : 1;
}
struct Hit { float3 p; uint code; float t; };
struct Surface {
    float3 p, n, axis, color;
    float rough, metalness, glow, opacity;
    uint id, outside;
};
struct Emitter { float4 center, color, direction; };
struct RadianceSample {
    float4 total;
    float4 normal;
    float4 first;
};
struct Atlas {
    texture2d_array<float> tex;
    sampler smp;
    constant Emitter *lights;
    constant uint *faces;
    float4 wind;
    device atomic_uint *giCounts=nullptr;
    const device uint *radianceAddresses=nullptr;
    const device RadianceSample *radiance=nullptr;
    uint radianceEpoch=0;
    bool updatingRadiance=false;
    device atomic_uint *intersectionCount=nullptr;
};
static inline float coneFactor(Emitter e,float3 direction) {
    if(e.direction.w<0) return 1;
    float inner=mix(e.direction.w,1.f,0.35f);
    return smoothstep(e.direction.w,inner,dot(direction,e.direction.xyz));
}
constant float pi = 3.14159265f;
static inline float peak(float3 c) { return max(c.r,max(c.g,c.b)); }
// Store eligibility separately from the sparse sample's validity. A rough
// texel must never acquire a neighboring glossy texel's reflection. TIR
// is carried by the current transmission path when interfaces are enabled.
static inline uint effectMask(float3 modulation,float rough,float cutoff,bool tir) {
    return (peak(modulation)>0 ? 1u : 0u) | (rough<=cutoff && !tir ? 2u : 0u);
}
static inline uint nextBits(thread uint &s) {
    s = 1664525u*s+1013904223u;
    uint x = ((s >> ((s >> 28u)+4u)) ^ s)*277803737u;
    return (x >> 22u)^x;
}
static inline float rnd(thread uint &s) {
    return float(nextBits(s))*2.3283064e-10f;
}
// Base-two digital net. Apply the binary Pascal transform for the
// second coordinate, then reverse the two 16-bit fields in parallel.
static inline float2 diffusePair(uint pixel,uint index) {
    uint n=index&65535u, m=n;
    m^=(m&0xaaaau)>>1;
    m^=(m&0xccccu)>>2;
    m^=(m&0xf0f0u)>>4;
    m^=m>>8;
    uint r=n|(m<<16);
    r=((r&0x55555555u)<<1)|((r>>1)&0x55555555u);
    r=((r&0x33333333u)<<2)|((r>>2)&0x33333333u);
    r=((r&0x0f0f0f0fu)<<4)|((r>>4)&0x0f0f0f0fu);
    r=((r&0x00ff00ffu)<<8)|((r>>8)&0x00ff00ffu);
    uint key=pixel^0x9e3779b9u;
    r^=nextBits(key);
    return (float2(r&65535u,r>>16)+0.5f)/65536.f;
}
static inline uint diffuseSequence(float4 config,uint2 tid,uint frame) {
    // Scheduled sparse sites advance once per visit. Extra silhouette
    // samples draw from another part of the sequence on intervening frames.
    if(sampleBudget(config,tid,frame)==0) return frame+32768u;
    if(config.y<0.5f) return frame>>2;
    if(config.y<1.f) return frame>>1;
    return frame*uint(config.y);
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
    if((code&524288u)!=0) {
        uint bits=((code>>11u)&255u)|((code>>20u)<<8u);
        uint id=(code>>3u)&255u;
        if(id>=65 && id<=70) {
            bits|=(code&7u)<<12u;
            float az=float(bits&255u)*(pi/128.f);
            float el=(float(bits>>8u)-63.f)*(pi/126.f);
            return float3(cos(az)*cos(el),sin(el),sin(az)*cos(el));
        }
        float a=float(bits&63u)*(pi/32)-pi;
        float e=(float(bits>>6u)/63.f-0.5f)*pi;
        return float3(cos(a)*cos(e),sin(e),sin(a)*cos(e));
    }
    float3 n=0;
    n[(code&7u)/2u]=(code&1u) ? -1.f : 1.f;
    return n;
}
// Face (3 bits), material (8), outside medium (7), plane (18,23),
// dynamic flag (19), biome (20...21), horizon (22).
static inline bool clearBlock(uint m) { return (m>=10 && m<=12) || (m>=20 && m<=35) || (m>=66 && m<=70); }
static inline bool acceptsGI(uint code,float3 p,float4 prev,float2 last,constant Frame &f) {
    return code!=0 && (code&524288u)==0 && !clearBlock((code>>3u)&255u) &&
           f.params.z==0 && prev.w>0.001f && all(last>0) && all(last<1) &&
           !(f.edit.w>0 && distance(p,f.edit.xyz)<=f.edit.w);
}
static inline bool compatibleGI(float4 meta,float2 key,float dist) {
    return all(meta.xy==key) && abs(meta.w-dist)<=clamp(dist*0.008f,0.045f,0.38f);
}
static inline float luminanceGI(float3 c) { return dot(c,float3(0.2126,0.7152,0.0722)); }
static inline bool stableGI(float4 h,float moment) {
    float mean=luminanceGI(h.rgb);
    float limit=0.035f+0.25f*mean;
    return h.a>=4 && moment-mean*mean<=limit*limit;
}
// Nested subsets of the existing lattice. Never spread nominal visits
// farther apart than four real frames, including the peripheral band.
static inline float4 refreshGrid(float4 config,float period) {
    config.y=max(0.25f,min(1.f,config.y)/period);
    return config;
}
static inline float2 surfaceUV(float3 p,float3 axis) {
    return float2(abs(axis.x)>0 ? p.z : p.x,abs(axis.y)>0 ? p.z : -p.y);
}
static inline float4 windField(constant Frame &f) {
    return float4(f.eye.xz,f.sky.z,f.weather.y);
}
static inline bool foliage(uint id) {
    return (id>=7 && id<=9) || (id>=53 && id<=55) || id==62 || id==63;
}
// Displace the coverage on fixed cards. Raster, sun and secondary rays all
// see the same moving silhouette without rebuilding static terrain BLAS.
static inline float sway(uint id,float3 p,float3 axis,float4 wind) {
    if(!foliage(id) || id==54) return 0;
    float2 delta=p.xz-wind.xy;
    float fade=1-smoothstep(22.f*22,60.f*60,dot(delta,delta));
    if(fade<=0) return 0;
    float2 root=floor(p.xz);
    float t=wind.z*(id==55 ? 0.91f : 1.8f);
    float phase=dot(root,float2(0.41,0.17));
    float gust=sin(phase+t)+0.35f*sin(2.38f*t+phase*0.61f);
    float height=fract(p.y);
    float flex=id==7 ? 0.026f : 0.097f*height*height;
    float strength=id==55 ? 0.56f : 0.65f+wind.w*0.6f;
    return fade*gust*strength*flex*(abs(axis.x)>0.5f ? 0.54f : 1.f);
}
static inline bool covered(uint code,float3 p,texture2d_array<float> tex,constant uint *faces,float4 wind) {
    uint id=(code>>3u)&255u;
    if(!foliage(id)) return true;
    constexpr sampler mask(coord::normalized,address::repeat,filter::nearest);
    float3 axis=normalFor(code);
    float2 uv=surfaceUV(p,axis);
    float x=uv.x;
    uv.x-=sway(id,p,axis,wind);
    if(id!=7 && floor(x)!=floor(uv.x)) return false;
    return tex.sample(mask,uv,faces[id*6+(code&7u)],level(0)).a>=0.5;
}
static inline float3 decodeSRGB(float3 c) {
    return select(c/12.92f,powr((c+0.055f)/1.055f,float3(2.4f)),c>0.04045f);
}
static inline float ior(uint m) { return m==10 ? 1.333 : m==12 ? 1.62 : m==35 ? 1.74 : m==67 ? 1.6 : m==70 ? 1.47 : clearBlock(m) ? 1.51 : 1; }
// Per-block extinction in linear RGB for the 16 tinted media. All channels
// remain nonnegative so longer paths can only lose transmitted energy.
constant float3 glassLoss[16] = {
    {0.04,0.68,0.81},{0.09,1.53,1.78},{0.04,0.18,1.36},{0.44,0.04,1.32},
    {1.72,0.16,0.85},{1.82,0.21,0.39},{1.25,0.07,0.02},{0.81,0.31,0.03},
    {1.42,1.05,0.07},{0.56,0.82,0.03},{0.23,1.14,0.08},{0.04,0.83,0.26},
    {0.91,0.87,0.78},{0.14,0.05,0.02},{0.09,0.08,0.06},{0.64,0.11,0.08}
};
static inline float3 absorption(uint m) {
    if(m==66) return float3(0.18,19,24);
    if(m>=67 && m<=70) return float3(0.04,0.018,0.012);
    if(m>=20 && m<=35) return glassLoss[m-20];
    return m==10 ? float3(0.14,0.046,0.021) : m==12 ? float3(0.04,0.45,1.42) :
           m==11 ? float3(0.055,0.018,0.012) : float3(0);
}
static inline float3 haze(float3 color,uint m,float d,constant Frame &f) {
    if(m==0) return color;
    float3 transmission=exp(-absorption(m)*d);
    return color*transmission + (m==10 ? float3(0.018,0.15,0.19)*(1-transmission)*f.sky.w : float3(0));
}
// Shadow transmission only needs the base sample, geometric axis and media.
// Keep the same UV, parallax and footprint as a full surface hit.
static inline Surface material(Hit h,float3 outgoing,Atlas atlas,constant Frame &f,bool transmissionOnly=false) {
    uint id=(h.code>>3u)&255u;
    bool shaped=id>=65 && id<=70;
    uint slice=atlas.faces[id*6+(shaped ? 4u : h.code&7u)];
    float3 axis=normalFor(h.code);
    float3 n=dot(axis,outgoing)>0 ? axis : -axis;
    float3 u=abs(axis.x)>0 ? float3(0,0,1) : float3(1,0,0);
    float3 v=abs(axis.y)>0 ? float3(0,0,1) : float3(0,-1,0);
    float2 uv=surfaceUV(h.p,axis);
    uv.x-=sway(id,h.p,axis,atlas.wind);
    float invSize=max(0.00002f,h.t*f.target.w);
    float2 gradX=float2(invSize/max(0.15f,abs(dot(n,outgoing))),0);
    float2 gradY=float2(0,invSize);
    if (f.previous.w>0.5) {
        float relief=atlas.tex.sample(atlas.smp,uv,slice+2,level(0)).a-0.5;
        uv+=relief*0.045*float2(dot(outgoing,u),dot(outgoing,v))/max(0.24f,abs(dot(n,outgoing)));
    }
    float4 base=atlas.tex.sample(atlas.smp,uv,slice,gradient2d(gradX,gradY));
    float opacity=clearBlock(id) ? min(base.a,id==10 ? 0.07f : 0.10f) : 1.f;
    uint outside=shaped ? 0u : (h.code>>11u)&127u;
    if(transmissionOnly)
        return {h.p,n,axis,decodeSRGB(base.rgb),0,0,0,opacity,id,outside};
    float3 mer=atlas.tex.sample(atlas.smp,uv,slice+1,gradient2d(gradX,gradY)).rgb;
    if(!clearBlock(id) && mer.g<0.01 && mer.r<0.5) {
        float wet=f.weather.z*saturate(axis.y*0.72f+0.28f);
        base.rgb*=1-0.19f*wet;
        mer.b=mix(mer.b,0.19f,wet);
    }
    if((h.code&524288u)==0 && ((id==1 && (h.code&7u)!=3) || id==7 || id==8)) {
        uint biome=(h.code>>20u)&3u;
        float3 foliage=biome==1 ? float3(1.02,0.96,0.58) : biome==2 ? float3(0.60,0.93,0.79) :
                       biome==3 ? float3(0.49,1.09,0.55) : float3(0.72,1.08,0.50);
        // Only neutral foliage texels accept a biome tint. Colored dirt on
        // grass sides, already painted blades, wood and flowers keep their RGB.
        float chroma=peak(base.rgb)-min(base.r,min(base.g,base.b));
        base.rgb*=mix(foliage,float3(1),smoothstep(0.025f,0.11f,chroma));
    }
    if (f.eye.w>0 && !shaped) {
        float2 xy=atlas.tex.sample(atlas.smp,uv,slice+2,gradient2d(gradX,gradY)).rg*2-1;
        n=normalize(n+u*xy.x-v*xy.y);
    }
    if (id==10 && abs(axis.y)>0.5) {
        n=normalize(n+float3(0.065*sin(h.p.x*3.7+f.sky.z*1.9),0,0.049*cos(h.p.z*4.2-f.sky.z*1.5)));
    }
    float glow=mer.g*12;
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
    return {h.p,n,axis,decodeSRGB(base.rgb),max(0.04f,mer.b),mer.r,glow,opacity,id,outside};
}
static inline float3 fresnel(float3 f0,float nv) { return f0+(1-f0)*powr(saturate(1-nv),5.f); }
static inline float3 f0(Surface s) {
    float i=ior(s.id);
    float r=(i-1)/(i+1);
    return mix(float3(clearBlock(s.id) ? r*r : 0.04f),s.color,s.metalness);
}
static inline float smith(float nv,float a2) { return 2*nv/max(0.0001f,nv+sqrt(a2+(1-a2)*nv*nv)); }
// Dupuy & Benyoub (2023), spherical-cap GGX VNDF for isotropic materials.
// Work in world space by scaling the components tangent to the surface.
static inline float3 visibleGGX(float3 n,float3 wo,float alpha,float u,float v) {
    float3 view=normalize(alpha*wo+(1-alpha)*dot(wo,n)*n);
    float z=1-min(u,0.999999f)*(1+saturate(dot(n,view)));
    float3 bisector=view+direction(n,z,2*pi*v);
    return normalize(alpha*bisector+(1-alpha)*dot(bisector,n)*n);
}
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
// A convex voxel has at most one front-facing side on each axis.
// Plant emitters instead use the mesh's two double-sided cutout cards.
static inline uint facingEmitter(uint packed,uint axis,float side) {
    bool card=(packed&255u)>=53u && (packed&255u)<=55u;
    uint face=axis*2u+uint(!card && side<0);
    return (packed&(256u<<face))!=0 && abs(side)>(card ? 0.001f : 0.501f) ? face : 6u;
}
static inline float3 incidentFace(Emitter e,uint axis,float2 uv,Surface s,float3 wo,Atlas atlas,
                                  thread float3 &wi,thread float &reach) {
    uint packed=uint(e.color.w), id=packed&255u;
    bool card=id>=53 && id<=55;
    float3 offset=s.p-e.center.xyz;
    float side=offset[axis];
    uint face=facingEmitter(packed,axis,side);
    if(face==6u) return 0;
    float3 q=e.center.xyz;
    if(!card) q[axis]+=side>0 ? 0.5f : -0.5f;
    q[(axis+1u)%3u]+=uv.x-0.5f;
    q[(axis+2u)%3u]+=uv.y-0.5f;
    float3 delta=q-s.p;
    float r2=dot(delta,delta);
    if(r2<0.000064f || dot(s.n,delta)<=0) return 0;
    float inv=rsqrt(r2);
    wi=delta*inv;
    reach=r2*inv-0.004f;
    float3 emission;
    if(id>=50 && id<=52) {
        emission=decodeSRGB(e.color.rgb)*e.center.w*coneFactor(e,-wi);
    } else {
        if(card && !covered((id<<3u)|face,q,atlas.tex,atlas.faces,atlas.wind)) return 0;
        uint slice=atlas.faces[id*6+face];
        float3 normal=normalFor(face);
        float2 st=surfaceUV(q,normal);
        if(card) st.x-=sway(id,q,normal,atlas.wind);
        float mer=atlas.tex.sample(atlas.smp,st,slice+1,level(0)).g;
        if(mer==0) return 0;
        emission=decodeSRGB(atlas.tex.sample(atlas.smp,st,slice,level(0)).rgb)*mer*12.f;
    }
    // Unit area, projected at both ends. Bound the near-field quadrature
    // by a hemisphere. Glossy energy comes exclusively from traced hits.
    float solid=min(pi,abs(wi[axis])/r2);
    float3 F=fresnel(f0(s),saturate(dot(wo,normalize(wo+wi))));
    return emission*(1-F)*diffuse(s)*(saturate(dot(s.n,wi))*solid/pi);
}
static inline float3 sunlight(constant Frame &f) {
    float3 solar=mix(float3(1,0.37,0.13),float3(1,0.955,0.87),smoothstep(0.f,0.46f,f.sun.y));
    float3 lunar=mix(float3(0.53,0.68,1),float3(1,0.22,0.075),f.moon.w);
    return (dot(f.sun.xyz,f.solar.xyz)>0.9999f ? solar : lunar)*f.sun.w;
}

static inline float hashCloud(float3 p) {
    float3 q=fract(p*float3(0.1031,0.11369,0.13787));
    q+=dot(q,q.yzx+19.19);
    return fract((q.x+q.y)*q.z);
}
static inline float noise3(float3 p) {
    float3 i=floor(p), a=fract(p);
    a=a*a*(3-2*a);
    float2 result;
    for(int j=0;j<2;j++) {
        float3 q=i+float3(0,0,j);
        result[j]=mix(mix(hashCloud(q),hashCloud(q+float3(1,0,0)),a.x),
                      mix(hashCloud(q+float3(0,1,0)),hashCloud(q+float3(1,1,0)),a.x),a.y);
    }
    return mix(result.x,result.y,a.z);
}
static inline float phaseHG(float mu,float g) {
    float d=max(0.01f,1+g*g-2*g*mu);
    return (1-g*g)/(4*pi*d*sqrt(d));
}
// Fixed-seed weather cells move with the same wind as the detail field.
static inline float weatherCell(float2 xz) {
    float2 p=xz*(1.f/213.f);
    float3 i=float3(floor(p),37.f);
    float2 a=fract(p);
    a=a*a*(3-2*a);
    return mix(mix(hashCloud(i),hashCloud(i+float3(1,0,0)),a.x),
               mix(hashCloud(i+float3(0,1,0)),hashCloud(i+float3(1,1,0)),a.x),a.y);
}
static inline float cloudProfile(float height,float mass) {
    float base=0.19f*(1-mass);
    float h=(height-base)/(0.22f+0.78f*mass);
    return smoothstep(0.f,0.14f,h)*(1-smoothstep(0.45f,1.f,h));
}
static inline float2 cloudBounds(constant Frame &f) {
    return f.sky.x<1.5f ? float2(137,175) : float2(120,248);
}
static inline float cloud(float3 p,constant Frame &f,float detail) {
    float2 bounds=cloudBounds(f);
    float h=(p.y-bounds.x)/(bounds.y-bounds.x);
    if(h<=0 || h>=1 || f.sky.x<0.5f) return 0;
    p.xz+=f.sky.z*float2(0.91,0.28);
    float cover=f.weather.x;
    if(f.sky.x<1.5f) {
        float3 cell=floor(p/float3(14,6,14));
        return step(1.12f-cover,hashCloud(cell))*step(0.21f,h)*step(h,0.73f);
    }
    float field=weatherCell(p.xz);
    float mass=smoothstep(0.29f,0.84f,field+0.29f*(cover-0.5f));
    float profile=cloudProfile(h,mass);
    if(profile<=0 || field+0.48f*cover<0.36f) return 0;
    float3 q=p*(1.f/64.f);
    float shape=noise3(q)+0.48f*cover-0.76f+(field-0.5f)*0.54f-(1-profile)*0.39f;
    // The detail octave can move shape by at most 0.16 * detail.
    // Both smoothstep plateaus are constant outside that interval.
    float excursion=0.16f*detail;
    if(shape+excursion<=-0.05f) return 0;
    if(detail>0 && shape-excursion<0.28f)
        shape+=detail*0.32f*(noise3(q*3.4f+9.f)-0.5f);
    return smoothstep(-0.05f,0.28f,shape)*profile*mix(0.55f,1.f,mass)
           *smoothstep(0.36f,0.49f,field+0.48f*cover);
}
static inline float cloudShadow(float3 p,constant Frame &f) {
    float2 bounds=cloudBounds(f);
    if(f.sky.x==0 || p.y>=bounds.y || f.sun.y<0.025f) return 1;
    float y=max(p.y,bounds.x);
    float dt=(bounds.y-y)/(3*max(0.09f,f.sun.y));
    float3 start=p+f.sun.xyz*((y-p.y)/f.sun.y);
    float optical=0;
    for(int i=0;i<3;i++) optical+=cloud(start+f.sun.xyz*((i+0.5f)*dt),f,0.f);
    return exp(-optical*dt*(f.sky.x<1.5f ? 0.086f : 0.044f));
}
static inline float3 incoming(float3 p,constant Frame &f) {
    if(f.sun.w<=0) return 0;
    return sunlight(f)*cloudShadow(p,f);
}
// Single-scattering slab with wavelength-dependent Rayleigh extinction,
// Mie phase and an isotropic approximation for higher orders.
static inline float3 atmosphere(float3 d,constant Frame &f) {
    float mu=clamp(dot(d,f.sun.xyz),-1.f,1.f);
    float airMass=1.f/max(0.08f,d.y+0.14f);
    float3 betaR=float3(0.0058,0.0135,0.0331);
    float betaM=0.004f+0.014f*f.atmosphere.x+0.012f*f.weather.y;
    float3 rayleigh=betaR*8.f, aerosol=float3(betaM*1.2f);
    float3 total=rayleigh+aerosol;
    float3 scattered=1-exp(-airMass*total);
    float rp=3*(1+mu*mu)/(16*pi);
    float3 source=(rp*rayleigh+phaseHG(mu,0.74f)*aerosol)/total;
    float3 multi=scattered*(0.32f+0.28f*scattered);
    float3 color=scattered*source*sunlight(f)*3.3f+multi*f.sky.w;
    color+=float3(0.00012,0.00024,0.0006)*(1-f.atmosphere.z)*f.atmosphere.w;
    color+=float3(0.9,0.29,0.09)*exp(-abs(f.solar.y)*13.f)*powr(saturate(1-d.y),5.f)*0.45f*f.atmosphere.w;
    color=mix(color,float3(dot(color,float3(0.28,0.55,0.17))),f.weather.y*0.62f);
    return color+f.weather.w*float3(0.6,0.76,1.1);
}
// Premultiplied in-scattering and remaining visibility up to the first hit.
static inline float4 cloudSegment(float3 origin,float3 d,float reach,constant Frame &f) {
    float4 clearPath=float4(0,0,0,1);
    float2 bounds=cloudBounds(f);
    if(f.sky.x<0.5f || max(origin.y,origin.y+d.y*reach)<=bounds.x ||
       min(origin.y,origin.y+d.y*reach)>=bounds.y) return clearPath;
    float start=0, end=reach;
    if(abs(d.y)>0.000001f) {
        float2 t=(bounds-origin.y)/d.y;
        start=max(0.f,min(t.x,t.y));
        end=min(reach,max(t.x,t.y));
    }
    if(end<=start) return clearPath;
    bool voxel=f.sky.x<1.5f;
    int samples=voxel ? 8 : 12;
    float span=end-start;
    float bias=voxel ? 0.f : 0.96f*smoothstep(150.f,800.f,span);
    float3 light=0;
    float trans=1, t=start;
    float3 source=sunlight(f)*(phaseHG(dot(d,f.sun.xyz),0.65f)+0.085f);
    for(int i=0;i<samples && trans>0.012f;i++) {
        float u=float(i+1)/float(samples);
        float next=start+span*mix(u,u*u,bias);
        float dt=next-t;
        float distanceAlong=t+0.5f*dt;
        t=next;
        float3 p=origin+d*distanceAlong;
        float density=cloud(p,f,1-smoothstep(360.f,540.f,distanceAlong));
        if(density<0.005f) continue;
        float3 scattered=0;
        if(f.sun.w>0) {
            float nearD=cloud(p+f.sun.xyz*6.f,f,0.f);
            float farD=cloud(p+f.sun.xyz*(voxel ? 13.f : 29.f),f,0.f);
            float tau=nearD*0.94f+farD*2.1f;
            scattered=source*exp(-tau)+sunlight(f)*(0.023f*exp(-0.42f*tau));
        }
        float extinction=1-exp(-density*dt*(voxel ? 0.9f : 0.078f));
        light+=trans*extinction*(scattered+f.weather.w);
        trans*=1-extinction;
    }
    return mix(float4(light,trans),clearPath,smoothstep(400.f,1500.f,start));
}
static inline float3 skyAt(float3 origin,float3 d,constant Frame &f,bool disc) {
    float3 color=atmosphere(d,f);
    if(!disc) return color;
    float radius=f.atmosphere.y;
    float sm=length(d-f.solar.xyz)/radius;
    float mm=length(d-f.moon.xyz)/radius;
    float night=(1-f.atmosphere.z)*f.atmosphere.w;
    if(d.y>-0.03f) {
        float3 stellar=d*420;
        float star=hashCloud(floor(stellar));
        color+=step(0.9986f,star)*(1-smoothstep(0.04f,0.49f,length(fract(stellar)-0.5f)))*night;
        color+=float3(1,0.83,0.58)*10*(1-smoothstep(0.91f,1.06f,sm))*saturate(f.solar.y*18+0.25f);
        if(mm<1.06f) {
            float3 tangent=(d-f.moon.xyz)/radius;
            float3 surface=normalize(tangent-f.moon.xyz*sqrt(saturate(1-dot(tangent,tangent))));
            float phase=saturate(dot(surface,f.solar.xyz));
            float maria=0.45f+0.4f*noise3(surface*4.f)+0.18f*noise3(surface*19.f);
            float3 moon=maria*(phase+0.018f)*mix(float3(1.7,1.81,2),float3(0.29,0.055,0.018),f.moon.w);
            float3 foreground=atmosphere(d,f)*(0.65f*f.atmosphere.z);
            color=mix(color,moon*f.atmosphere.w+foreground,1-smoothstep(0.93f,1.05f,mm));
        }
    }
    float4 volume=cloudSegment(origin,d,1500.f,f);
    return volume.rgb+volume.a*color;
}
// Diffuse misses see the sky hemisphere, without the solar lobe or cloud march.
static inline float3 diffuseSky(float3 d,constant Frame &f) {
    float horizon=smoothstep(-0.04f,0.22f,d.y);
    float3 sky=mix(float3(0.18,0.20,0.23),float3(0.075,0.13,0.22),saturate(d.y));
    // Limit only the analytic daytime sky estimate, strongest near the
    // horizon where finite GI rays can miss distant blockers.
    float fill=1-f.solar.w*f.atmosphere.z*mix(0.82f,0.48f,saturate(d.y));
    return horizon*(sky*(fill*f.sky.w)+f.weather.w*float3(0.6,0.76,1.1));
}
static inline float3 skyLight(float3 d,constant Frame &f,bool disc) {
    return skyAt(f.eye.xyz,d,f,disc);
}
static inline float visibilityMap(float3 p,depth2d<float> shadow,constant Frame &f,float beyond=0.f) {
    float4 q=f.lightClip*float4(p,1);
    float2 uv=project(q);
    if(any(uv<0)||any(uv>1)||q.z>1||q.z<0) return 1;
    constexpr sampler cmp(coord::normalized, filter::linear, address::clamp_to_edge, compare_func::less_equal);
    return shadow.sample_compare(cmp,uv,q.z-(0.64f+beyond)/1280.f,level(0));
}
static inline float3 mappedSun(Surface s,float3 wo,depth2d<float> shadow,constant Frame &f) {
    if(f.sun.w<=0 || dot(s.n,f.sun.xyz)<=0) return 0;
    float visible=visibilityMap(s.p,shadow,f);
    if(visible<=0) return 0;
    return brdf(s,wo,f.sun.xyz)*incoming(s.p,f)*visible;
}
static inline float atmosphericLoss(Hit h,constant Frame &f) {
    float amount=smoothstep(f.medium.w*0.81,f.medium.w,h.t);
    float density=0.00018f+0.00032f*f.sky.y+0.006f*f.atmosphere.x;
    return max(amount,1-exp(-h.t*density));
}
static inline float3 finish(float3 c,Hit h,float3 d,constant Frame &f,depth2d<float> shadow) {
    float amount=atmosphericLoss(h,f);
    float3 air=atmosphere(d,f);
    float mu=dot(d,f.sun.xyz);
    if(f.sky.y>0 && mu>0.45f && f.solar.y>0 && f.sun.w>0 && dot(f.sun.xyz,f.solar.xyz)>0.9999f) {
        float span=min(h.t,64.f);
        float visibility=0;
        for(int i=0;i<6;i++) {
            float3 p=f.eye.xyz+d*span*((i+0.5f)/6.f);
            visibility+=visibilityMap(p,shadow,f);
        }
        float phase=phaseHG(mu,0.72f)*smoothstep(0.45f,0.9f,mu);
        if(visibility>0) c+=incoming(f.eye.xyz+d*span*0.5f,f)*(visibility/6.f)*phase*(1-exp(-span*0.0012f));
    }
    return haze(mix(c,air,amount),uint(f.medium.z),h.t,f);
}
