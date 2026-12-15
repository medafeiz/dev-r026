#include "Surface.h"
#include <metal_raytracing>
using namespace raytracing;
using Scene = instance_acceleration_structure;

Hit trace(Scene scene,Atlas atlas,float3 p,float3 d,float reach) {
    ray r;
    r.origin=p;
    r.direction=d;
    r.min_distance=0.003;
    r.max_distance=reach;
    intersector<triangle_data,instancing> query;
    query.assume_geometry_type(geometry_type::triangle);
    query.accept_any_intersection(false);
    // Closest-hit continuation keeps the same coverage predicate as raster
    // while retaining fast opaque intersections for the usual solid hit.
    for(int pass=0;pass<32 && r.min_distance<reach;pass++) {
        auto hit=query.intersect(r,scene,255);
        if(hit.type==intersection_type::none) break;
        uint code=uint(*(const device float*)hit.primitive_data);
        float3 point=p+d*hit.distance;
        if(covered(code,point,atlas.tex,atlas.faces,atlas.wind)) return {point,code,hit.distance};
        r.min_distance=hit.distance+0.0005f;
    }
    return {p+d*reach,0,reach};
}

float3 shadowRay(Scene scene,float3 p,float3 d,Atlas atlas,constant Frame &f,float reach) {
    float3 result=1;
    float remaining=reach;
    uint inside=0;
    for(int i=0;i<8 && remaining>0.004;i++) {
        Hit h=trace(scene,atlas,p,d,remaining);
        if(!h.code) return result*exp(-absorption(inside)*remaining);
        if(f.effects.w==0) return 0;
        Surface s=material(h,-d,atlas,f);
        if(!clearBlock(s.id) && s.opacity>0.99) return 0;
        result*=exp(-absorption(inside)*h.t);
        result*=mix(float3(1),s.color,0.35f)*(1-s.opacity);
        inside=dot(s.axis,d)<0 ? s.id : s.outside;
        remaining-=h.t;
        p=h.p;
    }
    return result;
}

float3 lighting(Surface s,float3 wo,Scene scene,Atlas atlas,depth2d<float> shadow,
                constant Frame &f,thread uint &seed,bool primary,bool diffusePath) {
    float3 c=s.color*s.glow;
    uint countLamps=min(4u,uint(f.lamp.x));
    // A diffuse vertex samples one emitter by unoccluded contribution.
    // Weighting by inverse selection probability keeps the sum unbiased
    // relative to the same projected-area approximation as the primary hit.
    float total=0, chosen=0, distanceToLight=0;
    float3 samplePower=0, sampleDirection=0;
    for(uint k=0;k<countLamps;k++) {
        float3 wi=0; float reach=0;
        float3 power=incidentLamp(atlas.lights[k],s,wo,wi,reach);
        float w=peak(power);
        if(w<=0) continue;
        if(diffusePath) {
            total+=w;
            if(rnd(seed)*total<w) {
                chosen=w; samplePower=power; sampleDirection=wi; distanceToLight=reach;
            }
        } else {
            if(f.effects.x>0) power*=shadowRay(scene,s.p,wi,atlas,f,reach);
            c+=power;
        }
    }
    if(chosen>0) {
        if(f.effects.x>0) samplePower*=shadowRay(scene,s.p,sampleDirection,atlas,f,distanceToLight);
        c+=samplePower*(total/chosen);
    }
    if(f.effects.x==0) {
        return c+brdf(s,wo,f.sun.xyz)*incoming(s.p,f)*visibilityMap(s.p,shadow,f);
    }
    int count=primary ? int(f.effects.x) : 1;
    float3 sum=0;
    for(int j=0;j<count;j++) {
        float a=rnd(seed), b=rnd(seed);
        float3 wi=direction(f.sun.xyz,mix(1.f,cos(f.effects.z),a),2*pi*b);
        if(dot(wi,s.n)>0)
            sum+=brdf(s,wo,wi)*shadowRay(scene,s.p,wi,atlas,f,f.effects.y);
    }
    if(peak(sum)<=0) return c;
    return c+incoming(s.p,f)*sum/float(count);
}

struct DiffusePath { float3 first; float3 total; };
DiffusePath diffuseTrace(Surface s,float3 wo,Scene scene,Atlas atlas,depth2d<float> shadow,
                         constant Frame &f,thread uint &seed,bool separateAlbedo) {
    float3 throughput=1, sum=0, first=0;
    // Two actual diffuse segments unless the path escapes or has zero energy.
    for(int bounce=0;bounce<max(2,int(f.gi.x));bounce++) {
        float a=rnd(seed), b=rnd(seed);
        float3 wi=direction(s.n,sqrt(a),2*pi*b);
        // Cosine-weighted PDF cancels Lambert's cosine/pi term.
        if(bounce>0 || !separateAlbedo) throughput*=diffuse(s);
        throughput*=1-fresnel(f0(s),dot(wo,normalize(wi+wo)));
        if(peak(throughput)<=0) break;
        if(bounce>=2) {
            float survival=clamp(peak(throughput),0.1f,0.95f);
            if(rnd(seed)>survival) break;
            throughput/=survival;
        }
        Hit h=trace(scene,atlas,s.p,wi,f.gi.w);
        if(!h.code) {
            sum+=throughput*skyAt(s.p,wi,f,false);
            if(bounce==0) first=sum;
            break;
        }
        wo=-wi;
        s=material(h,wo,atlas,f);
        // Every preceding vertex already accounts for these lights via
        // explicit sampling. Keep emission from all unlisted materials.
        if(s.glow>0) {
            float3 center=floor(h.p-s.axis*0.002f)+0.5f;
            for(uint j=0;j<min(4u,uint(f.lamp.x));j++) {
                if(all(center==atlas.lights[j].center.xyz)) s.glow=0;
            }
        }
        sum+=throughput*lighting(s,wo,scene,atlas,shadow,f,seed,false,true);
        if(bounce==0) first=sum;
    }
    return {first*f.limits.x,sum*f.limits.x};
}

float3 indirect(Surface s,float3 wo,Scene scene,Atlas atlas,depth2d<float> shadow,
                constant Frame &f,thread uint &seed,bool separateAlbedo) {
    return diffuseTrace(s,wo,scene,atlas,shadow,f,seed,separateAlbedo).total;
}

// Engineering-only T04 dispatch. Split the same production path at its
// first diffuse vertex. There is no one-bounce rendering option.
kernel void measureDiffuse(constant Frame &f [[buffer(0)]],Scene scene [[buffer(1)]],
                           device float4 *out [[buffer(2)]],constant Emitter *lights [[buffer(3)]],
                           constant uint *faces [[buffer(4)]],texture2d_array<float> tex [[texture(0)]],
                           depth2d<float> shadow [[texture(1)]],sampler smp [[sampler(0)]],
                           uint i [[thread_position_in_grid]]) {
    Atlas atlas={tex,smp,lights,faces,windField(f)};
    uint seed=129407u+i*1723u;
    float3 receiver=float3(2.5,34.5,-4);
    float3 d=normalize(receiver-f.eye.xyz);
    Hit hit=trace(scene,atlas,f.eye.xyz,d,12);
    if(((hit.code>>3u)&255u)!=38u || distance(hit.p,receiver)>0.01f || f.gi.x!=2) {
        out[i]=-1;
        return;
    }
    Surface s=material(hit,-d,atlas,f);
    float3 direct=lighting(s,-d,scene,atlas,shadow,f,seed,true,false);
    DiffusePath path=diffuseTrace(s,-d,scene,atlas,shadow,f,seed,false);
    float3 luma=float3(0.2126,0.7152,0.0722);
    out[i]=float4(dot(direct,luma),dot(path.first,luma),dot(path.total-path.first,luma),dot(path.total,luma));
}

kernel void measureReceiver(constant Frame &f [[buffer(0)]],device float4 *out [[buffer(2)]],
                            texture2d<float,access::read> history [[texture(0)]],
                            texture2d<float,access::read> guides [[texture(1)]],
                            texture2d<float,access::read> albedo [[texture(2)]],uint i [[thread_position_in_grid]]) {
    float3 receiver=float3(2.5,34.5,-4);
    float4 h=f.clip*float4(receiver,1);
    float2 uv=project(h);
    out[i]=-1;
    if(h.w<=0 || any(uv<0) || any(uv>=1)) return;
    uint2 pixel=uint2(uv*float2(history.get_width(),history.get_height()));
    float4 meta=guides.read(pixel);
    if((uint(meta.x)>>3u)!=38u || abs(meta.w-distance(receiver,f.eye.xyz))>0.08f) return;
    float4 sampleGI=history.read(pixel);
    out[i]=float4(sampleGI.rgb*albedo.read(pixel).rgb,sampleGI.w);
}

float3 glossy(Surface s,float3 wo,Scene scene,Atlas atlas,depth2d<float> shadow,
              constant Frame &f,thread uint &seed) {
    float3 throughput=1, sum=0;
    for(int bounce=0;bounce<int(f.spec.x) && s.rough<=f.limits.y;bounce++) {
        float a=rnd(seed), b=rnd(seed);
        float a2=powr(s.rough,4.f);
        float3 h=direction(s.n,sqrt((1-a)/(1+(a2-1)*a)),2*pi*b);
        float3 wi=reflect(-wo,h);
        float nv=dot(s.n,wo),nl=dot(s.n,wi),vh=dot(wo,h);
        if(nv<=0 || nl<=0 || vh<=0) break;
        // GGX half-vector PDF, including the reflection Jacobian.
        throughput*=fresnel(f0(s),vh)*smith(nv,a2)*smith(nl,a2)*vh/max(1e-5f,nv*dot(s.n,h));
        Hit hit=trace(scene,atlas,s.p,wi,f.spec.w);
        if(!hit.code) { sum+=throughput*skyAt(s.p,wi,f,true); break; }
        wo=-wi;
        s=material(hit,wo,atlas,f);
        sum+=throughput*lighting(s,wo,scene,atlas,shadow,f,seed,false,false);
    }
    return sum;
}

float3 crossInterface(Surface s,float3 d,thread uint &m,thread float3 &weight,float dispersion) {
    uint next=dot(d,s.axis)<0 ? s.id : s.outside;
    float a=ior(m), b=ior(next);
    if(m==67) a+=dispersion;
    if(next==67) b+=dispersion;
    float3 t=refract(d,s.n,a/b);
    if(dot(t,t)<0.001) return reflect(d,s.n);
    float r=(a-b)/(a+b);
    weight*=(1-fresnel(float3(r*r),-dot(s.n,d)))*(1-s.opacity);
    m=next;
    return normalize(t);
}

// A local light-space photon pass. Deposit refracted sunlight on receivers only.
uint photonIndex(float3 p,constant Frame &f) {
    int2 q=int2(floor((p.xz-f.eye.xz)*8))+256;
    return any(q<0)||any(q>=512) ? 262144u : uint(q.y*512+q.x);
}
kernel void photons(constant Frame &f [[buffer(0)]],Scene scene [[buffer(1)]],
                    constant uint *faces [[buffer(4)]],
                    constant Emitter *lights [[buffer(3)]],
                    device atomic_uint *map [[buffer(2)]],texture2d_array<float> tex [[texture(0)]],
                    sampler smp [[sampler(0)]],uint2 tid [[thread_position_in_grid]]) {
    if(f.sun.y<0.1) return;
    Atlas atlas={tex,smp,lights,faces,windField(f)};
    uint seed=tid.x+tid.y*512+uint(f.params.x)*101u;
    float2 offset=(float2(tid)+float2(rnd(seed),0.5)-256)/8;
    float3 p=f.eye.xyz+float3(offset.x,0,offset.y)+f.sun.xyz*64;
    float3 d=-f.sun.xyz, weight=1;
    uint m=0;
    for(int i=0;i<=int(f.limits.z);i++) {
        Hit h=trace(scene,atlas,p,d,126);
        if(!h.code) return;
        weight*=exp(-absorption(m)*h.t);
        Surface s=material(h,-d,atlas,f);
        if(!clearBlock(s.id)) {
            uint k=photonIndex(h.p,f);
            if(i>0 && k<262144 && s.n.y>0.5)
                atomic_fetch_add_explicit(map+k,uint(256*peak(weight)),memory_order_relaxed);
            return;
        }
        d=crossInterface(s,d,m,weight,0.f); p=h.p;
    }
}
float3 through(Surface s,float3 d,Scene scene,Atlas atlas,depth2d<float> shadow,
               device atomic_uint *map,constant Frame &f,thread uint &seed,float dispersion) {
    uint m=uint(f.medium.z);
    float3 weight=1, sum=0;
    for(int i=0;i<int(f.limits.z);i++) {
        uint previousMedium=m;
        d=crossInterface(s,d,m,weight,dispersion);
        if(s.id==34 && m!=previousMedium) {
            // Frosted dielectric. Scatter around the transmitted ray using
            // the material roughness, keeping samples on the transmitted side.
            float a=rnd(seed), b=rnd(seed);
            float3 scatter=direction(d,1-a*s.rough*s.rough*0.4f,2*pi*b);
            if(dot(scatter,s.n)<0) d=scatter;
        }
        Hit hit=trace(scene,atlas,s.p,d,f.medium.w);
        sum+=weight*haze(float3(0),m,hit.t);
        weight*=exp(-absorption(m)*hit.t);
        if(!hit.code) return sum+weight*skyAt(s.p,d,f,true);
        s=material(hit,-d,atlas,f);
        if(!clearBlock(s.id)) {
            float3 base=lighting(s,-d,scene,atlas,shadow,f,seed,false,false);
            if(f.gi.x>0) base+=indirect(s,-d,scene,atlas,shadow,f,seed,false);
            else base+=diffuse(s)*f.sky.w*0.2;
            if(f.limits.w==1 && m==10)
                base*=1+0.28*sin(7*s.p.x+f.sky.z)*cos(10*s.p.z-f.sky.z);
            if(f.limits.w==2) {
                uint k=photonIndex(s.p,f);
                if(k<262144 && s.n.y>0.5) {
                    float flux=float(atomic_load_explicit(map+k,memory_order_relaxed))/256;
                    // Add only the focused excess over the straight shadow estimate.
                    base+=diffuse(s)*incoming(s.p,f)*max(0.f,flux-1)*f.sun.y/pi;
                }
            }
            return sum+weight*base;
        }
    }
    return sum;
}

kernel void transport(constant Frame &f [[buffer(0)]], Scene scene [[buffer(1)]],
                     constant uint *faces [[buffer(4)]],
                     constant Emitter *lights [[buffer(3)]],
                     device atomic_uint *map [[buffer(2)]],
                     texture2d_array<float> tex [[texture(0)]], depth2d<float> depth [[texture(1)]],
                     texture2d<float,access::read> codes [[texture(2)]],depth2d<float> shadow [[texture(3)]],
                     texture2d<float,access::write> raw [[texture(4)]],texture2d<float,access::write> gi [[texture(5)]],
                     texture2d<float,access::write> spec [[texture(6)]],
                     texture2d<float,access::write> modulation [[texture(7)]],sampler smp [[sampler(0)]],
                     uint2 tid [[thread_position_in_grid]]) {
    float2 uv=(float2(tid)+0.5)/float2(raw.get_width(),raw.get_height());
    float3 p=reconstruct(uv,depth.read(tid),f);
    float3 d=normalize(p-f.eye.xyz);
    uint code=uint(codes.read(tid).r);
    Hit h={p,code,length(p-f.eye.xyz)};
    Atlas atlas={tex,smp,lights,faces,windField(f)};
    // Dynamic fragments and the outer raster horizon retain their primary depth.
    if(f.params.w>0 && (code&(524288u|4194304u))==0) h=trace(scene,atlas,f.eye.xyz,d,f.medium.w*1.5);
    float4 g=0, r=0;
    float3 albedo=0;
    float3 c=0;
    if(h.code) {
        uint seed=tid.x+tid.y*7589u+uint(f.params.x)*127819u;
        Surface s=material(h,-d,atlas,f);
        c=lighting(s,-d,scene,atlas,shadow,f,seed,true,false);
        float4 diffuseConfig=f.gi;
        diffuseConfig.y=peripheralRate(uv,f.gi.y,f.lamp.z>0);
        int ng=sampleBudget(diffuseConfig,tid,uint(f.params.x));
        int nr=sampleBudget(f.spec,tid,uint(f.params.x));
        float3 cameraWeight=exp(-absorption(uint(f.medium.z))*h.t)*(1-atmosphericLoss(h,f));
        albedo=diffuse(s)*cameraWeight;
        if(ng>0 && peak(albedo)>0) {
            for(int i=0;i<ng;i++) g.rgb+=indirect(s,-d,scene,atlas,shadow,f,seed,true);
            g=float4(g.rgb/float(ng),1);
        }
        // Total internal reflection is already followed at full energy by through().
        uint m=uint(f.medium.z);
        uint next=dot(d,s.axis)<0 ? s.id : s.outside;
        float eta=ior(m)/ior(next);
        float cosine=dot(d,s.n);
        bool internal=clearBlock(s.id) && f.limits.z>0 && eta*eta*(1-cosine*cosine)>1;
        if(nr>0 && !internal) {
            for(int i=0;i<nr;i++) r.rgb+=glossy(s,-d,scene,atlas,shadow,f,seed);
            r=float4(cameraWeight*r.rgb/float(nr),1);
        }
        if(f.gi.x==0) {
            float ao=1;
            for(int i=0;i<int(f.medium.x);i++) {
                float a=rnd(seed), b=rnd(seed);
                Hit occ=trace(scene,atlas,p,direction(s.n,sqrt(a),2*pi*b),f.medium.y);
                if(occ.code) ao-=(1-occ.t/f.medium.y)/f.medium.x;
            }
            c+=ao*diffuse(s)*skyLight(s.n,f,false)*0.48;
        }
        if(clearBlock(s.id)) {
            if(f.limits.z>0) {
                if(s.id==67) {
                    for(int channel=0;channel<3;channel++) {
                        float delta=(channel-1)*0.024f;
                        c[channel]+=through(s,d,scene,atlas,shadow,map,f,seed,delta)[channel];
                    }
                } else {
                    int paths=s.id==34 ? 4 : 1;
                    for(int j=0;j<paths;j++) c+=through(s,d,scene,atlas,shadow,map,f,seed,0.f)/float(paths);
                }
            }
            else c+=s.color*0.24;
        }
        c=finish(c,h,d,f,shadow,atlas);
    } else { c=haze(skyLight(d,f,true),uint(f.medium.z),18); }
    raw.write(float4(clamp(c,0.f,64.f),1),tid);
    gi.write(clamp(g,0.f,64.f),tid);
    spec.write(clamp(r,0.f,64.f),tid);
    modulation.write(float4(albedo,1),tid);
}
