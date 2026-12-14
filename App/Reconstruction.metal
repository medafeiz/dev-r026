#include "Surface.h"
struct Varying { float4 position [[position]]; float code [[flat]]; };
vertex Varying surfaceVertex(uint i [[vertex_id]],device const float4 *v [[buffer(0)]],
                            constant float4x4 &matrix [[buffer(1)]]) {
    return {matrix*float4(v[i].xyz,1),v[i].w};
}
fragment float surfaceCode(Varying v [[stage_in]]) { return v.code; }

kernel void rasterLight(constant Frame &f [[buffer(0)]],texture2d_array<float> tex [[texture(0)]],
                       depth2d<float> depth [[texture(1)]],texture2d<float,access::read> codes [[texture(2)]],
                       depth2d<float> shadow [[texture(3)]],texture2d<float,access::write> raw [[texture(4)]],
                       sampler smp [[sampler(0)]],uint2 tid [[thread_position_in_grid]]) {
    float2 uv=(float2(tid)+0.5)/float2(raw.get_width(),raw.get_height());
    float3 p=reconstruct(uv,depth.read(tid),f);
    float3 d=normalize(p-f.eye.xyz);
    Hit h={p,uint(codes.read(tid).r),length(p-f.eye.xyz)};
    float3 c=skyLight(d,f,true);
    if(h.code) {
        Atlas atlas={tex,smp};
        Surface s=material(h,-d,atlas,f);
        c=brdf(s,-d,f.sun.xyz)*sunlight(f)*visibilityMap(p,shadow,f)+s.color*s.glow;
        c+=diffuse(s)*skyLight(s.n,f,false)*0.48;
        if(clearBlock(s.id)) c+=s.color*0.24;
        c=finish(c,h,d,f,shadow);
    } else c=haze(c,uint(f.medium.z),18);
    raw.write(float4(c,1),tid);
}

using Input=texture2d<float,access::read>;
using Output=texture2d<float,access::write>;
float4 gatherSparse(Input image,Input codes,depth2d<float> depth,uint2 tid,uint code,float z,float4 config) {
    if(config.x==0||code==0) return 0;
    int step=int(config.z);
    if(step==1 && config.y>=1) return image.read(tid);
    int2 start=int2(tid)/step*step+step/2;
    float4 sum=0;
    for(int y=-1;y<=1;y++) for(int x=-1;x<=1;x++) {
        int2 p=start+int2(x,y)*step;
        if(any(p<0)||any(p>=int2(image.get_width(),image.get_height()))) continue;
        uint2 q=uint2(p);
        if(uint(codes.read(q).r)!=code) continue;
        float w=1/(1+length(float2(q)-float2(tid))+abs(depth.read(q)-z)*2000);
        sum+=w*image.read(q);
    }
    return sum.a>0 ? float4(sum.rgb/sum.a,1) : float4(0);
}

kernel void resolve(constant Frame &f [[buffer(0)]],depth2d<float> depth [[texture(1)]],
                   Input codes [[texture(2)]],Input raw [[texture(4)]],Input gi [[texture(5)]],Input spec [[texture(6)]],
                   Input history [[texture(7)]],Input oldGuide [[texture(8)]],Output filtered [[texture(9)]],
                   Output guide [[texture(10)]],Output motion [[texture(11)]],
                   uint2 tid [[thread_position_in_grid]]) {
    float2 size=float2(raw.get_width(),raw.get_height());
    float2 uv=(float2(tid)+0.5)/size;
    uint code=uint(codes.read(tid).r);
    float z=depth.read(tid);
    float3 p=reconstruct(uv,z,f);
    float4 prev=f.lastClip*float4(p,1);
    float2 last=project(prev);
    float2 velocity=(last-uv)*size+f.jitter.zw-f.jitter.xy;
    motion.write(float4(clamp(velocity,-8192.f,8192.f),0,0),tid);
    float dist=length(p-f.eye.xyz);
    float3 n=code ? normalFor(code) : float3(0);
    guide.write(float4(n,dist),tid);
    float4 g=gatherSparse(gi,codes,depth,tid,code,z,f.gi);
    float4 r=gatherSparse(spec,codes,depth,tid,code,z,f.spec);
    float3 color=raw.read(tid).rgb+g.rgb+r.rgb;
    float count=1;
    if(f.params.z==0 && prev.w>0 && all(last>0) && all(last<1) && code<8192) {
        uint2 q=uint2(last*size);
        float4 old=oldGuide.read(q);
        bool same=length(old.xyz-n)<0.05 && abs(old.w-length(p-f.previous.xyz))<max(0.07f,dist*0.015f);
        if(same) {
            float4 hist=history.read(q);
            float limit=min(f.params.y,64.f/(1+length(velocity)*0.16));
            count=min(hist.a+1,max(1.f,limit));
            float3 bounded=clamp(hist.rgb,color*0.2-0.06,color*3+0.28);
            color=mix(bounded,color,1/count);
        }
    }
    filtered.write(float4(color,count),tid);
}
kernel void postprocess(constant Frame &f [[buffer(0)]],Input filtered [[texture(0)]],
                        Input guide [[texture(1)]],Input motion [[texture(2)]],Output result [[texture(3)]],
                        uint2 tid [[thread_position_in_grid]]) {
    int2 high=int2(result.get_width(),result.get_height())-1;
    float2 uv=(float2(tid)+0.5)/float2(high+1);
    float4 center=filtered.read(tid);
    float4 base=guide.read(tid);
    float3 c=center.rgb;
    float w=1;
    float3 glow=0;
    float2 velocity=motion.read(tid).xy;
    float focus=guide.read(uint2(high/2)).a;
    int radius=1+int(f.post.z*min(5.f,abs(base.a-focus)*0.23f));
    for(int i=0;i<8;i++) {
        float a=float(i)*pi/4;
        float2 dir=float2(cos(a),sin(a));
        uint2 q=uint2(clamp(int2(tid)+int2(round(dir*float(radius)+velocity*f.post.y*(i-4)*0.09)),int2(0),high));
        float4 test=guide.read(q);
        float weight=exp(-abs(test.a-base.a)/max(0.08f,base.a*0.035f)-length(test.xyz-base.xyz)*5);
        weight=max(weight,0.32f*max(f.post.y,step(2.f,float(radius))));
        weight*=max(0.16f,1/sqrt(center.w));
        c+=filtered.read(q).rgb*weight;
        w+=weight;
        if(f.post.x>0) {
            uint2 b=uint2(clamp(int2(tid)+int2(dir*(i%2==0 ? 4.f : 8.f)),int2(0),high));
            glow+=max(float3(0),filtered.read(b).rgb-1.1);
        }
    }
    c=(c/w+glow*(0.028*f.post.x))*f.grading.y;
    float3 curve=f.grading.z==0 ? (c*(2.51*c+0.03))/(c*(2.43*c+0.59)+0.14) :
                 f.grading.z==1 ? c/(1+c) : 1-exp(-c);
    c=curve+max(c-1,0.f)*0.18*(f.grading.w-1);
    c*=1-f.post.w*dot(uv-0.5,uv-0.5)*0.58;
    uint seed=tid.x+tid.y*1721+uint(f.params.x)*333;
    c+=(rnd(seed)-0.5)*0.035*f.grading.x;
    result.write(float4(clamp(c,0.f,f.grading.w),1),tid);
}
struct Full { float4 p [[position]]; float2 uv; };
vertex Full screenVertex(uint i [[vertex_id]]) {
    float2 uv=float2((i<<1u)&2u,i&2u);
    return {float4(ndc(uv),0,1),uv};
}
fragment float4 displayColor(Full v [[stage_in]],texture2d<float> image [[texture(0)]]) {
    constexpr sampler s(filter::linear,address::clamp_to_edge);
    return float4(image.sample(s,v.uv).rgb,1);
}
