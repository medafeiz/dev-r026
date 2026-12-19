#include "Surface.h"
struct Varying { float4 position [[position]]; float code [[flat]]; float3 world; };
vertex Varying surfaceVertex(uint i [[vertex_id]],device const float4 *v [[buffer(0)]],
                            constant float4x4 &matrix [[buffer(1)]]) {
    float4 vertexData=v[i];
    return {matrix*float4(vertexData.xyz,1),float(layerCode(uint(vertexData.w),vertexData.xyz)),vertexData.xyz};
}
fragment float surfaceCode(Varying v [[stage_in]],texture2d_array<float> tex [[texture(0)]],constant uint *faces [[buffer(4)]],
                           constant float4 &wind [[buffer(5)]]) {
    if(!covered(uint(v.code),v.world,tex,faces,wind)) discard_fragment();
    return v.code;
}
fragment void shadowCoverage(Varying v [[stage_in]],texture2d_array<float> tex [[texture(0)]],constant uint *faces [[buffer(4)]],
                             constant float4 &wind [[buffer(5)]]) {
    if(clearBlock((uint(v.code)>>3u)&255u)) discard_fragment();
    if(!covered(uint(v.code),v.world,tex,faces,wind)) discard_fragment();
}
// In raster mode reuse the unused RGBA16F indirect-light buffer for the
// nearest opaque surface. Split the packed integer to avoid half rounding.
fragment float4 opaqueLayer(Varying v [[stage_in]],texture2d_array<float> tex [[texture(0)]],
                            constant uint *faces [[buffer(4)]],constant float4 &wind [[buffer(5)]],
                            constant float4 &eye [[buffer(6)]]) {
    uint code=uint(v.code);
    if(clearBlock((code>>3u)&255u) || !covered(code,v.world,tex,faces,wind)) discard_fragment();
    return float4(float(code&2047u),float((code>>11u)&2047u),float(code>>22u),distance(v.world,eye.xyz));
}

static inline float2 pixelMotion(float2 previousUV,float2 pixel,float2 size,float2 jitterDelta) {
    return clamp(previousUV*size-pixel+jitterDelta,-8192.f,8192.f);
}
struct PoseMotion {
    float4 position [[position]];
    float4 previous;
    float2 jitter [[flat]];
};
vertex PoseMotion motionVertex(uint i [[vertex_id]],device const float4 *current [[buffer(0)]],
                               device const float4 *old [[buffer(1)]],constant Frame &f [[buffer(2)]]) {
    return {f.clip*float4(current[i].xyz,1),f.lastClip*float4(old[i].xyz,1),f.jitter.zw-f.jitter.xy};
}
fragment float2 motionColor(PoseMotion v [[stage_in]],constant float2 &size [[buffer(0)]]) {
    if(v.previous.w<=0.001) discard_fragment();
    return pixelMotion(project(v.previous),v.position.xy,size,v.jitter);
}

static inline float3 rasterShade(Surface s,float3 d,constant Frame &f,depth2d<float> shadow,Atlas atlas) {
    float3 c=mappedSun(s,-d,shadow,f)+s.color*s.glow;
    c+=diffuse(s)*diffuseSky(s.n,f);
    for(uint i=0;i<min(4u,uint(f.lamp.x));i++) {
        float3 wi=0; float reach=0;
        Emitter e=atlas.lights[i];
        if(distance(e.center.xyz,s.p)>48.f) continue;
        for(uint axis=0;axis<3;axis++)
            c+=incidentFace(e,axis,float2(0.5f),s,-d,atlas,wi,reach);
    }
    if(s.metalness>0 && !clearBlock(s.id)) {
        float3 reflected=reflect(d,s.n);
        c+=fresnel(f0(s),dot(s.n,-d))*skyLight(reflected,f,false)*s.metalness*(1-s.rough*0.55);
    }
    return c;
}
kernel void rasterLight(constant Frame &f [[buffer(0)]],constant Emitter *lights [[buffer(3)]],texture2d_array<float> tex [[texture(0)]],
                       constant uint *faces [[buffer(4)]],
                       depth2d<float> depth [[texture(1)]],texture2d<float,access::read> codes [[texture(2)]],
                       depth2d<float> shadow [[texture(3)]],texture2d<float,access::write> raw [[texture(4)]],
                       texture2d<float,access::read> behind [[texture(5)]],
                       sampler smp [[sampler(0)]],uint2 tid [[thread_position_in_grid]]) {
    float2 uv=(float2(tid)+0.5)/float2(raw.get_width(),raw.get_height());
    float3 p=reconstruct(uv,depth.read(tid),f);
    float3 d=normalize(p-f.eye.xyz);
    Hit h={p,uint(codes.read(tid).r),length(p-f.eye.xyz)};
    float3 c=0;
    if(h.code) {
        Atlas atlas={tex,smp,lights,faces,windField(f)};
        Surface s=material(h,-d,atlas,f);
        c=rasterShade(s,d,f,shadow,atlas);
        if(clearBlock(s.id)) {
            // Single-interface raster approximation. Never used by transport().
            float4 back=behind.read(tid);
            uint code=uint(back.x)|(uint(back.y)<<11u)|(uint(back.z)<<22u);
            float3 transmitted;
            if(code) {
                Hit opaque={f.eye.xyz+d*back.w,code,back.w};
                transmitted=rasterShade(material(opaque,-d,atlas,f),d,f,shadow,atlas);
            } else transmitted=skyLight(d,f,true);
            float nv=saturate(dot(-d,s.n));
            bool entering=dot(d,s.axis)<0;
            float eta=ior(uint(f.medium.z))/ior(entering ? s.id : s.outside);
            float3 F=eta*eta*(1-nv*nv)>1 ? float3(1) : fresnel(f0(s),nv);
            float gap=code ? max(0.f,back.w-h.t) : 24.f;
            float thickness=entering ? min(gap,s.id==10 ? 24.f : 1/max(0.25f,nv)) : 0.f;
            c+=(1-F)*(1-s.opacity)*haze(transmitted,s.id,thickness,f);
            c+=F*skyLight(reflect(d,s.n),f,false);
        }
        float4 volume=cloudSegment(f.eye.xyz,d,h.t,f);
        c=volume.rgb+volume.a*finish(c,h,d,f,shadow);
    } else c=haze(skyLight(d,f,true),uint(f.medium.z),18,f);
    raw.write(float4(c,0),tid);
}

using Input=texture2d<float,access::read>;
using Output=texture2d<float,access::write>;
static inline float3 outputContrast(float3 c,float contrast) {
    float y=dot(c,float3(0.2126,0.7152,0.0722));
    return c*(1.f+(contrast-1.f)*(y-0.18f)*saturate(1.f-y)*3.f);
}
// The simulator can execute the same sampling functions without any RT API.
kernel void verifySampling(device uint4 *counts [[buffer(0)]],device float4 *windTest [[buffer(1)]],
                           constant float4x4 *camera [[buffer(2)]],device float4 *velocities [[buffer(3)]],
                           constant float4 &jitter [[buffer(4)]],
                           uint tid [[thread_position_in_grid]]) {
    // Project, reconstruct from depth and reproject a fixed surface and
    // a translated one. This checks the inputs to interpolation only.
    float2 size=float2(1174,540);
    float4 world=float4((float(tid)-8)*0.05f,0.25f,-float(tid+2),1);
    float4 clip=camera[0]*world;
    float2 pixel=project(clip)*size;
    float4 point=camera[1]*float4(clip.xyz/clip.w,1);
    point/=point.w;
    float2 delta=jitter.zw-jitter.xy;
    float2 still=pixelMotion(project(camera[2]*point),pixel,size,delta);
    point.xy+=float2(0.25f,-0.125f);
    float2 shifted=pixelMotion(project(camera[2]*point),pixel,size,delta);
    velocities[tid]=float4(still,shifted);
    float2 uv=float2((float(tid)+0.5f)/16.f,0.5f);
    uint4 result=0;
    for(uint i=0;i<4;i++) {
        uint2 q=uint2(tid,0);
        result.x+=sampleBudget(float4(2,peripheralRate(uv,1,false),1,0),q,i);
        result.y+=sampleBudget(float4(2,peripheralRate(uv,1,true),1,0),q,i);
        result.z+=sampleBudget(float4(2,peripheralRate(uv,0.25,true),1,0),q,i);
        result.w+=sampleBudget(float4(0,1,1,0),q,i);
    }
    counts[tid]=result;
    uint4 check=0;
    for(uint i=0;i<4;i++) {
        float4 quarter=float4(2,0.25,2,0),halfRate=float4(2,0.5,2,0);
        uint2 location=uint2(tid%4,tid/4);
        uint2 q=sampleOwner(quarter,location,i);
        check.x+=uint(sampleBudget(quarter,location,i));
        check.y+=uint(sampleBudget(quarter,q,i));
        check.z+=uint(sampleBudget(halfRate,q,i));
        check.w+=uint(sameLayer(8,0.98,8,0.9801) && !sameLayer(8,0.98,8,0.99) &&
                      !sameLayer(8,0.98,9,0.98));
    }
    counts[16+tid]=check;
    uint4 refresh=0;
    uint2 site=uint2(tid%4,tid/4)*4u+2u;
    for(uint k=0;k<4;k++) {
        float4 base=float4(2,1,4,5);
        refresh.x+=uint(sampleBudget(refreshGrid(base,1),site,k));
        refresh.y+=uint(sampleBudget(refreshGrid(base,2),site,k));
        refresh.z+=uint(sampleBudget(refreshGrid(base,4),site,k));
    }
    float4 steady=float4(0.25f,0.25f,0.25f,4);
    float2 plane=historyKey(8u);
    float4 meta=float4(plane,0.0625f,16);
    refresh.w=uint(stableGI(steady,meta.z) && !stableGI(steady,0.5f) &&
                   !stableGI(float4(steady.rgb,3),meta.z) && compatibleGI(meta,plane,16) &&
                   !compatibleGI(meta,historyKey(9u),16) && !compatibleGI(meta,plane,15));
    counts[96+tid]=refresh;
    // With unit reflectance, alpha=1 and a normal view, integrating
    // Smith masking over the upper half of the sphere yields 1 - ln(2).
    float3 n=float3(0,1,0);
    float mu=(float(tid)+0.1f)/16.f;
    float3 eye=float3(sqrt(1-mu*mu),mu,0);
    float energy=0;
    uint visible=0,valid=0;
    for(uint k=0;k<64;k++) {
        float u=(float(k)+0.5f)/64.f, v=fract(float(k)*0.618034f);
        float3 h=visibleGGX(n,eye,0.16f,u,v);
        if(abs(length(h)-1)<0.0001f && h.y>0 && dot(eye,h)>0) visible++;
        float nl=dot(n,reflect(-eye,h));
        float weight=smith(max(nl,0.f),0.0256f);
        if(weight>=0 && weight<=1.00001f) valid++;
        float3 m=visibleGGX(n,n,1.f,u,v);
        energy+=smith(max(0.f,reflect(-n,m).y),1.f);
    }
    uint cells=0;
    for(uint j=0;j<64;j++) {
        float4 config=float4(2,0.25,1,0);
        uint2 pixel=uint2(tid&3u,tid>>2);
        if(sampleBudget(config,pixel,j)==0) continue;
        uint start=diffuseSequence(config,pixel,j);
        uint2 bin=uint2(diffusePair(tid,start)*4);
        cells|=1u<<(bin.x+4*bin.y);
    }
    counts[32+tid]=uint4(visible,valid,uint(energy*10000.f/64.f),cells);
    counts[48+tid]=uint4(effectMask(float3(0),0.2f,0.5f,true),
                         effectMask(float3(1),0.6f,0.5f,false),
                         effectMask(float3(0),0.5f,0.5f,false),
                         effectMask(float3(1),0.2f,0.5f,false));
    uint materialCode=(38u<<3u)|4u|(10u<<11u);
    float3 face=float3(float(tid),0,-32);
    uint nearCode=layerCode(materialCode,face);
    uint farCode=layerCode(materialCode,face-float3(0,0,1));
    uint sideCode=layerCode(materialCode,face+float3(1,1,0));
    uint actor=materialCode|524288u|(tid<<20u);
    float2 key=historyKey(actor);
    counts[64+tid]=uint4(!sameLayer(nearCode,0.9985415f,farCode,0.9985889f),
                         sameLayer(nearCode,0.9985415f,sideCode,0.9985889f),
                         ((farCode>>11u)&127u)==10u && any(historyKey(nearCode)!=historyKey(farCode)),
                         layerCode(actor,face)==actor && all(float2(half2(key))==key));
    uint media=0, cutouts=0;
    for(uint bit=0;bit<16;bit++) {
        uint id=tid*16+bit;
        if(clearBlock(id)) media|=1u<<bit;
        if(foliage(id)) cutouts|=1u<<bit;
    }
    uint side=tid%6u, mask=39u|(256u<<side);
    float signValue=(side&1u) ? -2.f : 2.f;
    bool exposed=facingEmitter(mask,side/2u,signValue)==side &&
        facingEmitter(mask,side/2u,-signValue)==6u && facingEmitter(mask,side/2u,0.25f)==6u;
    float3 testColor=float3(float(tid)*0.125f);
    bool stable=all(outputContrast(testColor,1.f)==testColor) &&
        all(outputContrast(float3(0),1.3f)==0) && all(outputContrast(float3(2),0.7f)==2);
    float cell=weatherCell(float2(float(tid)*137.f,-81.f));
    bool profileOK=cell>=0 && cell<=1 && cloudProfile(0.f,cell)==0 && cloudProfile(1.f,cell)==0 &&
        cloudProfile(0.88f,1.f)>0 && cloudProfile(0.1f,1.f)>0 && cloudProfile(0.1f,0.f)==0 && cloudProfile(0.6f,0.f)==0 && cloudProfile(0.31f,0.f)>0;
    counts[80+tid]=uint4(media,cutouts,uint(exposed),uint(stable && profileOK));
    float4 wind=float4(0,0,float(tid)*0.19f,1);
    float3 normal=float3(0,0,1);
    windTest[tid]=float4(sway(8,float3(0.5,1,0.5),normal,wind),
        sway(8,float3(0.5,1.95,0.5),normal,wind),sway(8,float3(65,1.95,0.5),normal,wind),
        sway(3,float3(0.5,1.95,0.5),normal,wind));
}
float4 gatherSparse(Input image,Input codes,depth2d<float> depth,uint2 tid,uint code,float z,float4 config,
                    uint frame,bool glossy) {
    if(config.x==0||code==0) return 0;
    int step=int(config.z);
    if(step==1 && config.y>=1) return image.read(tid);
    float4 center=image.read(tid);
    if(center.a>0 && (glossy || sampleBudget(config,tid,frame)==0)) return center;
    int2 start=int2(tid)/step*step+step/2;
    float4 sum=0;
    for(int y=-1;y<=1;y++) for(int x=-1;x<=1;x++) {
        int2 p=start+int2(x,y)*step;
        if(any(p<0)||any(p>=int2(image.get_width(),image.get_height()))) continue;
        uint2 q=uint2(p);
        // Fractional and deferred GI sites also carry zero alpha.
        // Reject empty taps before reading the layer.
        float4 tap=0;
        bool sparse=glossy || config.y<1;
        if(sparse) {
            tap=image.read(q);
            if(tap.a<=0) continue;
        }
        float oz=depth.read(q);
        if(!sameLayer(code,z,uint(codes.read(q).r),oz)) continue;
        if(!sparse) {
            tap=image.read(q);
            if(tap.a<=0) continue;
        }
        float2 delta=(float2(q)-float2(tid))/float(step);
        float spatial=dot(delta,delta);
        float w=1/(1+spatial+abs(oz-z)*2000);
        if(glossy) w/=0.075f+spatial;
        sum+=w*tap;
    }
    return sum.a>0 ? float4(sum.rgb/sum.a,1) : float4(0);
}

kernel void resolve(device atomic_uint *counts [[buffer(2)]],constant uint &measure [[buffer(5)]],
                    constant Frame &f [[buffer(0)]],depth2d<float> depth [[texture(1)]],
                   Input codes [[texture(2)]],Input raw [[texture(4)]],Input gi [[texture(5)]],Input spec [[texture(6)]],
                   Input history [[texture(7)]],Input oldGuide [[texture(8)]],Output filtered [[texture(9)]],
                   Output guide [[texture(10)]],Output motion [[texture(11)]],Output direct [[texture(12)]],
                   uint2 tid [[thread_position_in_grid]]) {
    float2 size=float2(raw.get_width(),raw.get_height());
    float2 uv=(float2(tid)+0.5)/size;
    uint code=uint(codes.read(tid).r);
    float z=depth.read(tid);
    float3 p=reconstruct(uv,z,f);
    float3 previousPoint=p;
    uint id=(code>>3u)&255u;
    if(foliage(id)) {
        float3 axis=normalFor(code);
        float4 before=float4(f.previous.xz,f.lamp.w,f.weather.y);
        previousPoint[abs(axis.x)>0.5f ? 2 : 0]+=sway(id,p,axis,before)-sway(id,p,axis,windField(f));
    }
    float4 prev=f.lastClip*float4(previousPoint,1);
    float2 last=prev.w>0.001 ? project(prev) : uv;
    float2 velocity=prev.w>0.001 ? pixelMotion(last,float2(tid)+0.5f,size,f.jitter.zw-f.jitter.xy) : float2(0);
    motion.write(float4(velocity,0,0),tid);
    float dist=length(p-f.eye.xyz);
    float2 key=historyKey(code);

    // Direct, transmission, sky and glossy radiance stay on the current frame.
    float4 lighting=raw.read(tid);
    uint mask=uint(lighting.a);
    if((mask&2u)!=0)
        lighting.rgb+=gatherSparse(spec,codes,depth,tid,code,z,f.spec,uint(f.params.x),true).rgb;
    direct.write(float4(lighting.rgb,1),tid);
    if(f.gi.x==0 || (mask&1u)==0) {
        filtered.write(float4(0),tid);
        guide.write(float4(key,0,dist),tid);
        return;
    }
    float4 diffuseConfig=f.gi;
    diffuseConfig.y=peripheralRate(uv,f.gi.y,f.lamp.z>0);
    float4 g=gatherSparse(gi,codes,depth,tid,code,z,diffuseConfig,uint(f.params.x),false);
    float y=luminanceGI(g.rgb);
    float moment=y*y;
    bool reused=false;
    if(acceptsGI(code,p,prev,last,f)) {
        float2 pixel=last*size-0.5;
        int2 corner=int2(floor(pixel));
        float2 fraction=fract(pixel);
        float previousDistance=length(previousPoint-f.previous.xyz);
        float4 old=0;
        float second=0, total=0;
        // Reject disocclusions per tap before interpolating history.
        for(int j=0;j<4;j++) {
            int2 offset=int2(j&1,j>>1);
            int2 q=corner+offset;
            if(any(q<0) || any(q>=int2(size))) continue;
            float4 meta=oldGuide.read(uint2(q));
            if(!compatibleGI(meta,key,previousDistance)) continue;
            float4 h=history.read(uint2(q));
            if(h.a<=0) continue;
            float2 w=1-abs(fraction-float2(offset));
            float weight=w.x*w.y;
            total+=weight;
            old+=h*weight;
            second+=meta.z*weight;
        }
        if(total>0.05) {
            reused=true;
            old/=total;
            second/=total;
            if(g.a==0) {
                g=old;
                moment=second;
            } else {
                float avg=luminanceGI(old.rgb);
                float sigma=sqrt(max(0.f,second-avg*avg));
                float delta=abs(y-avg);
                // Reduce confidence on lighting changes, never on camera speed alone.
                float change=smoothstep(0.08f+3*sigma,0.35f+6*sigma,delta);
                float confidence=min(1.f,total*2)*mix(1.f,0.4f,change);
                float count=min(f.params.y,1+old.a*confidence);
                g=float4(mix(old.rgb,g.rgb,1/count),count);
                moment=mix(second,moment,1/count);
            }
        }
    }
    if(measure) atomic_fetch_add_explicit(counts+(reused ? 8 : 9),1u,memory_order_relaxed);
    filtered.write(g,tid);
    guide.write(float4(key,moment,dist),tid);
}

static inline float3 smoothGI(Input history,Input guide,uint2 tid,int2 high,float4 base) {
    float4 center=history.read(tid);
    float l=luminanceGI(center.rgb);
    float sigma=sqrt(max(0.f,base.z-l*l));
    float noise=max(0.035f,sigma);
    float strength=clamp(1.6f/sqrt(max(center.a,1.f))+sigma*0.3f,0.18f,1.f);
    float3 sum=center.rgb;
    float w=center.a>0 ? 1.f : 0.f;
    for(int i=0;i<9;i++) {
        if(i==4) continue;
        int2 offset=int2(i%3-1,i/3-1);
        uint2 q=uint2(clamp(int2(tid)+offset,int2(0),high));
        float4 meta=guide.read(q);
        if(any(meta.xy!=base.xy)) continue;
        float4 h=history.read(q);
        if(h.a<1) continue;
        float dz=abs(meta.w-base.w)/max(0.07f,base.w*0.018f);
        float dl=abs(luminanceGI(h.rgb)-l)/(noise*3+0.18f);
        float weight=strength/(1+dz*dz+(center.a>1 ? dl*dl : 0.f));
        sum+=weight*h.rgb;
        w+=weight;
    }
    return sum/max(w,1e-5f);
}

// Read back the center row for the Simulator's controlled resolve test.
kernel void inspectHistory(device float4 *out [[buffer(0)]],Input history [[texture(0)]],
                           Input guides [[texture(1)]],Input direct [[texture(2)]],
                           uint x [[thread_position_in_grid]]) {
    uint2 q=uint2(x,history.get_height()/2);
    int2 high=int2(history.get_width(),history.get_height())-1;
    float4 sampleGI=history.read(q);
    out[x]=float4(sampleGI.x,sampleGI.w,direct.read(q).x,smoothGI(history,guides,q,high,guides.read(q)).x);
}

kernel void measureReceiver(constant Frame &f [[buffer(0)]],device float4 *out [[buffer(2)]],
                            texture2d<float,access::read> history [[texture(0)]],
                            texture2d<float,access::read> guides [[texture(1)]],
                            texture2d<float,access::read> albedo [[texture(2)]],uint i [[thread_position_in_grid]]) {
    float3 receiver=float3(2.5,34.5,-4);
    float4 h=f.clip*float4(receiver,1);
    float2 uv=project(h);
    out[0]=-1; out[1]=-1;
    if(h.w<=0 || any(uv<0) || any(uv>=1)) return;
    uint2 pixel=uint2(uv*float2(history.get_width(),history.get_height()));
    float4 meta=guides.read(pixel);
    if(meta.x<0 || (uint(meta.x)>>3u)!=38u || abs(meta.w-distance(receiver,f.eye.xyz))>0.08f) return;
    float4 sampleGI=history.read(pixel);
    float3 modulation=albedo.read(pixel).rgb;
    int2 high=int2(history.get_width(),history.get_height())-1;
    out[0]=float4(sampleGI.rgb*modulation,sampleGI.w);
    out[1]=float4(smoothGI(history,guides,pixel,high,meta)*modulation,sampleGI.w);
}

kernel void postprocess(constant Frame &f [[buffer(0)]],Input filtered [[texture(0)]],
                        Input guide [[texture(1)]],Input motion [[texture(2)]],Output result [[texture(3)]],
                        Input direct [[texture(4)]],Input modulation [[texture(5)]],
                        uint2 tid [[thread_position_in_grid]]) {
    int2 high=int2(result.get_width(),result.get_height())-1;
    float2 uv=(float2(tid)+0.5)/float2(high+1);
    float4 base=guide.read(tid);
    float3 c=direct.read(tid).rgb;
    if(f.gi.x>0 && f.limits.x>0 && any(base.xy!=0)) {
        float3 albedo=modulation.read(tid).rgb;
        if(peak(albedo)>0) c+=f.limits.x*albedo*smoothGI(filtered,guide,tid,high,base);
    }
    float w=1;
    float3 glow=0;
    float2 velocity=motion.read(tid).xy;
    float focus=guide.read(uint2(high/2)).a;
    float radius=f.post.z*min(5.f,abs(base.a-focus)*0.23f);
    bool blur=radius>=1 || (f.post.y>0 && length(velocity)>1);
    if(blur || f.post.x>0) for(int i=0;i<8;i++) {
        float a=float(i)*pi/4;
        float2 dir=float2(cos(a),sin(a));
        if(blur) {
            uint2 q=uint2(clamp(int2(tid)+int2(round(dir*radius+velocity*f.post.y*(i-4)*0.09)),int2(0),high));
            float3 sampleColor=direct.read(q).rgb;
            if(f.gi.x>0 && f.limits.x>0) sampleColor+=f.limits.x*filtered.read(q).rgb*modulation.read(q).rgb;
            c+=sampleColor;
            w+=1;
        }
        if(f.post.x>0) {
            uint2 b=uint2(clamp(int2(tid)+int2(dir*(i%2==0 ? 4.f : 8.f)),int2(0),high));
            glow+=max(float3(0),direct.read(b).rgb-1.1);
        }
    }
    c=(c/w+glow*(0.028*f.post.x))*f.grading.y;
    if(f.weather.y>0.01f && f.medium.z!=10 && f.lamp.y>0) {
        // Three depth-tested curtains of wind-driven rain in view space.
        float drops=0;
        for(int layer=0;layer<3;layer++) {
            float depth=2.f+4.f*layer;
            if(base.w<depth) continue;
            float2 cell=uv*float2(82+layer*29,9+layer*6);
            cell.y-=f.sky.z*(16+layer*4);
            cell.x+=cell.y*0.13f;
            float3 grid=float3(floor(cell),float(layer));
            float rndCell=hashCloud(grid);
            float2 rel=fract(cell);
            float x=abs(rel.x-0.1f-0.8f*hashCloud(grid+47));
            float streak=(1-smoothstep(0.02f,0.09f,x))*smoothstep(0.6f,0.91f,rel.y);
            drops+=step(1.f-f.weather.y*0.36f,rndCell)*streak;
        }
        c+=drops*float3(0.25,0.32,0.41)*(0.12f+f.sky.w);
    }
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
fragment float4 displayColor(Full v [[stage_in]],texture2d<float> image [[texture(0)]],
                             constant float2 &adjustment [[buffer(0)]]) {
    constexpr sampler s(filter::linear,address::clamp_to_edge);
    float3 c=image.sample(s,v.uv).rgb;
    if(adjustment.x>0) {
        float2 dx=float2(1.f/float(image.get_width()),0);
        float2 dy=float2(0,1.f/float(image.get_height()));
        float3 a=image.sample(s,v.uv-dx).rgb, b=image.sample(s,v.uv+dx).rgb;
        float3 l=image.sample(s,v.uv-dy).rgb, r=image.sample(s,v.uv+dy).rgb;
        float3 lo=min(c,min(min(a,b),min(l,r))), hi=max(c,max(max(a,b),max(l,r)));
        float3 detail=c-0.25f*(a+b+l+r);
        float strength=adjustment.x/(1.f+3.f*peak(hi-lo));
        c=clamp(c+detail*strength,lo,hi);
    }
    // Smooth luminance curve with fixed black, mid-gray and SDR white. Preserve EDR.
    return float4(outputContrast(c,adjustment.y),1);
}

// Draw only the visible edges after upscaling / interpolation. Never feed
// selection into GI, camera effects, temporal reconstruction, FG or photos.
struct Edge {
    float4 position [[position]];
    float4 current;
    float offset [[center_no_perspective]];
    float alpha [[flat]];
};
static inline float4 unjittered(float4 world,constant Frame &f,float2 size,float blend) {
    float4 a=f.clip*world;
    a.xy+=f.jitter.xy*float2(2,-2)*a.w/size;
    if(blend<=0) return a;
    float4 b=f.lastClip*world;
    b.xy+=f.jitter.zw*float2(2,-2)*b.w/size;
    return mix(a,b,blend);
}
vertex Edge outlineVertex(uint id [[vertex_id]],constant Frame &f [[buffer(0)]],
                          constant float4 &size [[buffer(1)]],constant float2 &style [[buffer(2)]]) {
    uint edge=id/6, vertexIndex=id%6, axis=edge/4, u=(axis+1)%3, v=(axis+2)%3;
    float3 a=f.target.xyz;
    a[u]+=float(edge&1u); a[v]+=float((edge>>1u)&1u);
    float3 b=a; b[axis]+=1;
    float3 toEye=mix(f.eye.xyz,f.previous.xyz,style.x)-a;
    bool front=toEye[u]*((edge&1u)?1.f:-1.f)>0 || toEye[v]*((edge&2u)?1.f:-1.f)>0;
    float4 p=unjittered(float4(a,1),f,size.zw,style.x);
    float4 q=unjittered(float4(b,1),f,size.zw,style.x);
    if(!front || max(p.w,q.w)<=0.05f) return {float4(0,0,-1,1),float4(1),0,0};
    if(min(p.w,q.w)<0.05f) {
        float t=(0.05f-p.w)/(q.w-p.w);
        if(p.w<0.05f) { p=mix(p,q,t); a=mix(a,b,t); }
        else { q=mix(p,q,t); b=mix(a,b,t); }
    }
    float2 line=(project(q)-project(p))*size.xy;
    float2 perpendicular=float2(-line.y,line.x)/max(length(line),0.001f);
    float side=vertexIndex==2 || vertexIndex>=4 ? 1.f : -1.f;
    bool end=vertexIndex==1 || vertexIndex==2 || vertexIndex==4;
    float4 pos=end ? q : p;
    pos.xy+=side*perpendicular*float2(2,-2)*pos.w/size.xy;
    return {pos,f.clip*float4(end ? b : a,1),side,style.y};
}
fragment float4 outlineColor(Edge v [[stage_in]],depth2d<float> depth [[texture(1)]]) {
    float2 uv=project(v.current);
    if(v.current.w<=0 || any(uv<0) || any(uv>=1)) discard_fragment();
    uint2 q=uint2(uv*float2(depth.get_width(),depth.get_height()));
    float z=v.current.z/v.current.w;
    if(depth.read(q)+max(0.000015f,0.003f*(1-z))<z) discard_fragment();
    float coverage=1-smoothstep(0.f,1.f,abs(v.offset));
    return float4(1,1,1,v.alpha*coverage);
}
