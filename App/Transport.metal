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
        if(atlas.intersectionCount)
            atomic_fetch_add_explicit(atlas.intersectionCount,1u,memory_order_relaxed);
        auto hit=query.intersect(r,scene,255);
        if(hit.type==intersection_type::none) break;
        uint code=uint(*(const device float*)hit.primitive_data);
        float3 point=p+d*hit.distance;
        if(covered(code,point,atlas.tex,atlas.faces,atlas.wind)) return {point,code,hit.distance};
        if(atlas.giCounts) atomic_fetch_add_explicit(atlas.giCounts+7,1u,memory_order_relaxed);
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
        if(!h.code) return inside==0 ? result : result*exp(-absorption(inside)*remaining);
        // trace() has already rejected holes in cutout foliage. Only media
        // can transmit light, so an opaque blocker needs no material fetch.
        if(f.effects.w<=0 || !clearBlock((h.code>>3u)&255u)) return 0;
        Surface s=material(h,-d,atlas,f,true);
        if(inside!=0) result*=exp(-absorption(inside)*h.t);
        result*=mix(float3(1),s.color,0.35f)*(1-s.opacity);
        inside=dot(s.axis,d)<0 ? s.id : s.outside;
        remaining-=h.t;
        p=h.p;
    }
    // Exhausting the continuation budget is not a clear line of sight.
    return remaining<=0.004f ? result : float3(0);
}

float3 lighting(Surface s,float3 wo,Scene scene,Atlas atlas,depth2d<float> shadow,
                constant Frame &f,thread uint &seed,bool primary,bool diffusePath) {
    float3 c=s.color*s.glow;
    uint countLamps=any(diffuse(s)>0) ? min(4u,uint(f.lamp.x)) : 0u;
    // One visibility ray per direct emitter, one across all emitters at a
    // diffuse vertex. Keep face selection independent of the sun and GGX.
    float total=0, chosen=0, distanceToLight=0;
    float3 samplePower=0, sampleDirection=0;
    for(uint k=0;k<countLamps;k++) {
        Emitter e=atlas.lights[k];
        if((uint(e.color.w)>>8u)==0u) continue;
        float3 delta=e.center.xyz-s.p;
        if(dot(delta,delta)>48.f*48.f || dot(s.n,delta)<-0.87f) continue;
        // Rank can change at a camera-cell boundary. Key the pattern by
        // voxel instead so reordering a retained lamp cannot scramble it.
        uint3 cellKey=as_type<uint3>(int3(floor(e.center.xyz)));
        uint faceSeed=seed^(cellKey.x*73856093u)^(cellKey.y*19349663u)^(cellKey.z*83492791u)^0x92d68ca2u;
        float2 uv=float2(0.5f);
        if(diffusePath || (uint(e.color.w)&255u)>=53u) {
            uv.x=rnd(faceSeed); uv.y=rnd(faceSeed);
        }
        for(uint axis=0;axis<3;axis++) {
            float3 wi=0; float reach=0;
            float3 power=incidentFace(e,axis,uv,s,wo,atlas,wi,reach);
            float w=peak(power);
            if(w<=0) continue;
            total+=w;
            if(chosen==0 || rnd(faceSeed)*total<w) {
                chosen=w; samplePower=power; sampleDirection=wi; distanceToLight=reach;
            }
        }
        if(!diffusePath && chosen>0) {
            float3 visibility=shadowRay(scene,s.p,sampleDirection,atlas,f,distanceToLight);
            c+=samplePower*visibility*(total/chosen);
            chosen=0; total=0;
        }
    }
    if(chosen>0) {
        if(diffusePath && atlas.giCounts) atomic_fetch_add_explicit(atlas.giCounts+2,1u,memory_order_relaxed);
        samplePower*=shadowRay(scene,s.p,sampleDirection,atlas,f,distanceToLight);
        c+=samplePower*(total/chosen);
    }
    if(f.sun.w<=0) return c;
    if(atlas.updatingRadiance) {
        float a=rnd(seed), b=rnd(seed);
        float3 wi=direction(f.sun.xyz,mix(1.f,cos(f.effects.z),a),2*pi*b);
        if(dot(wi,s.n)<=0) return c;
        return c+brdf(s,wo,wi)*sunlight(f)*shadowRay(scene,s.p,wi,atlas,f,f.effects.y);
    }
    if(f.effects.x==0) {
        if(diffusePath) return c+brdf(s,wo,f.sun.xyz)*sunlight(f)*visibilityMap(s.p,shadow,f);
        return c+mappedSun(s,wo,shadow,f);
    }
    int count=primary ? int(f.effects.x) : 1;
    float3 sum=0;
    float farVisibility=-1.f;
    for(int j=0;j<count;j++) {
        float a=rnd(seed), b=rnd(seed);
        float3 wi=direction(f.sun.xyz,mix(1.f,cos(f.effects.z),a),2*pi*b);
        if(dot(wi,s.n)<=0) continue;
        // Evaluate once at the first facing sample. Keep consuming the same
        // RNG pairs even when the entire outer visibility factor is zero.
        if(farVisibility<0) {
            // The outer ring is raster-only. Compare depths beyond the reliable
            // ray interval so local glass and soft penumbrae retain RT visibility.
            float edge=abs(f.effects.w)-distance(s.p.xz,f.eye.xz)-23.f;
            float reach=clamp(edge,0.f,f.effects.y);
            farVisibility=visibilityMap(s.p,shadow,f,reach*0.80f);
            if(farVisibility<1 && reach>1) {
                float outer=visibilityMap(s.p,shadow,f,reach);
                farVisibility=mix(farVisibility,outer,0.5f);
            }
        }
        if(farVisibility<=0) continue;
        if(diffusePath && atlas.giCounts) atomic_fetch_add_explicit(atlas.giCounts+3,1u,memory_order_relaxed);
        float3 visibility=shadowRay(scene,s.p,wi,atlas,f,f.effects.y);
        if(peak(visibility)>0) sum+=brdf(s,wo,wi)*visibility;
    }
    if(peak(sum)<=0) return c;

    return c+(diffusePath ? sunlight(f) : incoming(s.p,f))*sum*(farVisibility/float(count));
}

struct DiffusePath { float3 first; float3 total; };
DiffusePath diffuseTrace(Surface s,float3 wo,Scene scene,Atlas atlas,depth2d<float> shadow,
                         constant Frame &f,thread uint &seed,bool separateAlbedo,float2 initial) {
    float3 throughput=1, sum=0, first=0;
    // Two actual diffuse segments unless the path escapes or has zero energy.
    for(int bounce=0;bounce<2;bounce++) {
        float2 pair=initial;
        if(bounce>0 || !separateAlbedo) {
            pair.x=rnd(seed); pair.y=rnd(seed);
            throughput*=diffuse(s);
            if(peak(throughput)<=0) break;
        }
        float3 wi=direction(s.n,sqrt(pair.x),2*pi*pair.y);
        // Cosine-weighted PDF cancels Lambert's cosine/pi term.
        if(!atlas.updatingRadiance || bounce>0)
            throughput*=1-fresnel(f0(s),dot(wo,normalize(wi+wo)));
        if(peak(throughput)<=0) break;
        float3 receiver=s.p;
        if(atlas.giCounts) atomic_fetch_add_explicit(atlas.giCounts+(separateAlbedo ? 0 : 1),1u,memory_order_relaxed);
        if(atlas.giCounts) {
            if(foliage(s.id)) atomic_fetch_add_explicit(atlas.giCounts+5,1u,memory_order_relaxed);
            if(clearBlock(s.id)) atomic_fetch_add_explicit(atlas.giCounts+6,1u,memory_order_relaxed);
        }
        Hit h=trace(scene,atlas,s.p,wi,f.gi.w);
        if(!h.code) {
            sum+=throughput*diffuseSky(wi,f);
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
                Emitter e=atlas.lights[j];
                uint face=h.code&7u;
                if(all(center==e.center.xyz) && (uint(e.color.w)&(256u<<face))!=0 &&
                   distance(receiver,center)<=48.f) { s.glow=0; break; }
            }
        }
        sum+=throughput*lighting(s,wo,scene,atlas,shadow,f,seed,false,true);
        if(bounce==0) first=sum;
    }
    return {first,sum};
}

// The Swift address table contains one-based pages for exposed opaque
// faces. Four quadrature points on each face carry its directional
// irradiance (cosine-weighted about the stored shading normal).
// Alpha: positive hit, negative resident-but-cold, zero outside the cache.
float4 cachedDiffuse(Hit hit,Surface s,float3 wo,Atlas atlas) {
    uint face=hit.code&7u;
    if(atlas.radianceEpoch==0 || face>=6 || (hit.code&(524288u|4194304u)) ||
       clearBlock(s.id) || foliage(s.id) || dot(s.axis,wo)<=0) return 0;
    uint axis=face/2u, u=(axis+1u)%3u, v=(axis+2u)%3u;
    int3 cell=int3(floor(hit.p-s.axis*0.002f));
    int3 p=cell-int3(-10,31,-11);
    if(any(p<0)||any(p>=int3(21,11,23))) return 0;
    uint key=uint(((p.z*11+p.y)*21+p.x)*6)+face;
    uint page=atlas.radianceAddresses[key];
    if(page==0) return 0;
    float2 fraction=saturate((float2(hit.p[u]-float(cell[u]),hit.p[v]-float(cell[v]))-0.25f)*2);
    float4 sum=0;
    for(uint tap=0;tap<4;tap++) {
        RadianceSample probe=atlas.radiance[(page-1)*4+tap];
        if(uint(probe.normal.w)!=atlas.radianceEpoch ||
           uint(probe.first.w)!=(hit.code&2047u) || probe.total.w<1 ||
           dot(probe.normal.xyz,s.axis)<0.999f) continue;
        float2 weights=1-abs(fraction-float2(tap&1u,tap>>1u));
        float w=weights.x*weights.y;
        sum+=w*float4(probe.total.rgb,1);
    }
    if(sum.w<0.25f) return float4(0,0,0,-1);
    return float4(sum.rgb/sum.w*(1-fresnel(f0(s),dot(s.axis,wo))),1);
}

kernel void updateRadiance(constant Frame &f [[buffer(0)]], Scene scene [[buffer(1)]],
                          device atomic_uint *counts [[buffer(2)]],constant Emitter *lights [[buffer(3)]],
                          constant uint *faces [[buffer(4)]],constant uint4 &batch [[buffer(5)]],
                          const device int4 *jobs [[buffer(6)]],device RadianceSample *samples [[buffer(7)]],
                          texture2d_array<float> tex [[texture(0)]],depth2d<float> shadow [[texture(1)]],
                          sampler smp [[sampler(0)]],uint tid [[thread_position_in_grid]]) {
    uint i=batch.x+tid;
    int4 job=jobs[i/4];
    uint expected=uint(job.w), face=expected&7u, axis=face/2u, tap=i&3u;
    float3 n=normalFor(expected);
    float3 point=float3(job.xyz);
    point[axis]+=(face&1u)==0u ? 1.f : 0.f;
    point[(axis+1u)%3u]+=(tap&1u)==0u ? 0.25f : 0.75f;
    point[(axis+2u)%3u]+=(tap&2u)==0u ? 0.25f : 0.75f;
    Atlas atlas={tex,smp,lights,faces,windField(f)};
    atlas.updatingRadiance=true;
    if(batch.w!=0) atlas.intersectionCount=counts+4;
    Hit hit=trace(scene,atlas,point+n*0.03125f,-n,0.0625f);
    if((hit.code&2047u)!=expected || (hit.code&(524288u|4194304u)) ||
       abs(hit.t-0.03125f)>0.001f) {
        if(samples[i].normal.w==float(batch.y) && samples[i].total.w>0)
            atomic_fetch_add_explicit(counts+5,1u,memory_order_relaxed);
        samples[i].total=0;
        atomic_fetch_add_explicit(counts+2,1u,memory_order_relaxed);
        return;
    }
    Surface surface=material(hit,n,atlas,f);
    // Use the same world-space geometric hemisphere for all samples on
    // this face. Texture filtering at the viewing angle cannot change it.
    surface.n=n;
    RadianceSample old=samples[i];
    bool fresh=uint(old.normal.w)!=batch.y || old.total.w<1 || uint(old.first.w)!=expected;
    uint seed=(i+1u)*174763u^(batch.z+1u)*127819u;
    float2 pair;
    pair.x=rnd(seed); pair.y=rnd(seed);
    DiffusePath path=diffuseTrace(surface,surface.n,scene,atlas,shadow,f,seed,true,pair);
    float count=fresh ? 1.f : min(old.total.w+1.f,32.f);
    float3 total=clamp(path.total,0.f,64.f);
    float3 first=clamp(path.first,0.f,64.f);
    samples[i]=RadianceSample{float4(fresh ? total : mix(old.total.rgb,total,1/count),count),
                float4(surface.n,float(batch.y)),
                float4(fresh ? first : mix(old.first.rgb,first,1/count),float(expected))};
    if(fresh) atomic_fetch_add_explicit(counts,1u,memory_order_relaxed);
    atomic_fetch_add_explicit(counts+1,1u,memory_order_relaxed);
    if(peak(path.total-path.first)>1e-5f)
        atomic_fetch_add_explicit(counts+3,1u,memory_order_relaxed);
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
    DiffusePath path=diffuseTrace(s,-d,scene,atlas,shadow,f,seed,false,float2(0));
    float3 luma=float3(0.2126,0.7152,0.0722);
    out[i]=float4(dot(direct,luma),dot(path.first,luma),dot(path.total-path.first,luma),dot(path.total,luma));
}

// Secondary surfaces use the same linear emission, direct lighting and
// diffuse transport. A local GI stream leaves subsequent GGX samples intact.
float3 secondaryRadiance(Hit hit,Surface s,float3 wo,Scene scene,Atlas atlas,depth2d<float> shadow,
                         constant Frame &f,thread uint &seed) {
    float3 c=lighting(s,wo,scene,atlas,shadow,f,seed,false,false);
    if(!any(diffuse(s)>0)) return c;
    if(f.gi.x==0) return c+diffuse(s)*diffuseSky(s.n,f);
    if(f.limits.x<=0) return c;
    float4 cached=cachedDiffuse(hit,s,wo,atlas);
    if(cached.w>0) return c+f.limits.x*diffuse(s)*cached.rgb;
    if(cached.w<0) return c;
    uint indirectSeed=seed^0xf719365bu;
    return c+f.limits.x*diffuseTrace(s,wo,scene,atlas,shadow,f,indirectSeed,false,float2(0)).total;
}

float3 through(Surface s,float3 d,Scene scene,Atlas atlas,depth2d<float> shadow,
               device atomic_uint *map,constant Frame &f,thread uint &seed,float dispersion);

float3 glossy(Surface s,float3 wo,Scene scene,Atlas atlas,depth2d<float> shadow,device atomic_uint *map,
              constant Frame &f,thread uint &seed) {
    float3 throughput=1, sum=0;
    for(int bounce=0;bounce<int(f.spec.x) && s.rough<=f.limits.y;bounce++) {
        float a=rnd(seed), b=rnd(seed);
        if(dot(s.n,wo)<=0) break;
        float alpha=s.rough*s.rough;
        float3 h=visibleGGX(s.n,wo,alpha,a,b);
        float3 wi=reflect(-wo,h);
        float nl=dot(s.n,wi),vh=dot(wo,h);
        if(nl<=0 || vh<=0) break;
        // The visible-normal PDF cancels the outgoing Smith factor
        // and reflection Jacobian. Remaining throughput is bounded.
        throughput*=fresnel(f0(s),vh)*smith(nl,alpha*alpha);
        if(peak(throughput)<=0) break;
        Hit hit=trace(scene,atlas,s.p,wi,f.spec.w);
        if(!hit.code) { sum+=throughput*skyAt(s.p,wi,f,true); break; }
        wo=-wi;
        s=material(hit,wo,atlas,f);
        float3 radiance=secondaryRadiance(hit,s,wo,scene,atlas,shadow,f,seed);
        if(clearBlock(s.id) && f.limits.z>0) {
            uint transmittedSeed=seed^0x293a04efu;
            radiance+=through(s,wi,scene,atlas,shadow,map,f,transmittedSeed,0.f);
        }
        sum+=throughput*radiance;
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
    if(f.sun.w<=0 || f.sun.y<0.1) return;
    Atlas atlas={tex,smp,lights,faces,windField(f)};
    uint seed=tid.x+tid.y*512+uint(f.params.x)*101u;
    float2 offset=(float2(tid)+float2(rnd(seed),0.5)-256)/8;
    float3 p=f.eye.xyz+float3(offset.x,0,offset.y)+f.sun.xyz*64;
    float3 d=-f.sun.xyz, weight=1;
    uint m=0;
    for(int i=0;i<=int(f.limits.z);i++) {
        Hit h=trace(scene,atlas,p,d,126);
        if(!h.code) return;
        // No deposit is possible until a photon crosses a medium.
        if(i==0 && !clearBlock((h.code>>3u)&255u)) return;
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
        if(m!=0) {
            float3 attenuation=exp(-absorption(m)*hit.t);
            if(m==10) sum+=weight*(float3(0.018,0.15,0.19)*(1-attenuation)*f.sky.w);
            weight*=attenuation;
        }
        if(!hit.code) return sum+weight*skyAt(s.p,d,f,true);
        s=material(hit,-d,atlas,f);
        if(!clearBlock(s.id)) {
            float3 base=secondaryRadiance(hit,s,-d,scene,atlas,shadow,f,seed);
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

// Only defer a site when resolve will find a compatible nearest tap.
// Its bilinear weight is >= 1/4, above resolve's 0.05 acceptance floor.
static inline int freshBudget(float4 config,uint2 tid,uint code,float z,float3 rasterPoint,
                              constant Frame &f,texture2d<float,access::read> codes,depth2d<float> depth,
                              texture2d<float,access::read> history,texture2d<float,access::read> guides,
                              thread uint &start) {
    uint frame=uint(f.params.x);
    int budget=guidedBudget(config,tid,frame,code,z,codes,depth);
    float period=abs(f.lamp.z);
    if(period<=1 || f.params.z!=0 || f.params.w!=0 || config.y<=0.25f || code==0 ||
       (code&(524288u|4194304u))!=0 || foliage((code>>3u)&255u) || clearBlock((code>>3u)&255u))
        return budget;

    float4 grid=refreshGrid(config,period);
    uint2 owner=sampleOwner(config,tid,frame);
    uint2 anchor=sampleOwner(grid,tid,frame);
    if(all(tid==anchor)) {
        // Use consecutive digital-net indices on sparse visits, not every
        // second or fourth direction from the original sequence.
        start=diffuseSequence(grid,tid,frame)*uint(budget);
        return budget;
    }
    if(budget==0) {
        // A borrower whose original owner may rest must still have a live
        // same-layer gather tap or valid history. Protect thin disocclusions.
        if(all(owner==anchor) || guidedBudget(grid,tid,frame,code,z,codes,depth)==0) return 0;
    } else if(any(tid!=owner)) {
        // Local silhouette repairs have no lattice visit of their own.
        float4 repair=float4(2,1.f/period,1,0);
        if(sampleBudget(repair,tid,frame)>0) {
            start=32768u+diffuseSequence(repair,tid,frame);
            return budget;
        }
    }
    // A recurring forced phase must not take only even or odd directions.
    uint cycle=grid.y<0.5f ? 4u : 2u;
    start=(1u+frame%cycle)*40503u+(frame/cycle)*uint(max(1,budget));
    float4 prev=f.lastClip*float4(rasterPoint,1);
    float2 last=prev.w>0.001f ? project(prev) : float2(0);
    if(acceptsGI(code,rasterPoint,prev,last,f)) {
        float2 size=float2(codes.get_width(),codes.get_height());
        float2 pixel=last*size;
        float2 shift=abs(pixel-(float2(tid)+0.5f)+f.jitter.zw-f.jitter.xy);
        if(budget>0 && any(shift>1.f)) return budget;
        uint2 q=uint2(pixel);
        float4 meta=guides.read(q);
        if(compatibleGI(meta,historyKey(code),length(rasterPoint-f.previous.xyz))) {
            float4 h=history.read(q);
            if(budget==0 && h.a>0) return 0;
            if(stableGI(h,meta.z)) return 0;
        }
    }
    return max(1,budget);
}

kernel void transport(constant Frame &f [[buffer(0)]], Scene scene [[buffer(1)]],
                     constant uint &measure [[buffer(5)]],
                     const device uint *cacheAddresses [[buffer(6)]],
                     const device RadianceSample *cache [[buffer(7)]],
                     constant uint4 &cacheSettings [[buffer(8)]],
                     device atomic_uint *cacheDiagnostics [[buffer(9)]],
                     constant uint *faces [[buffer(4)]],
                     constant Emitter *lights [[buffer(3)]],
                     device atomic_uint *map [[buffer(2)]],
                     texture2d_array<float> tex [[texture(0)]], depth2d<float> depth [[texture(1)]],
                     texture2d<float,access::read> codes [[texture(2)]],depth2d<float> shadow [[texture(3)]],
                     texture2d<float,access::write> raw [[texture(4)]],texture2d<float,access::write> gi [[texture(5)]],
                     texture2d<float,access::write> spec [[texture(6)]],
                     texture2d<float,access::write> modulation [[texture(7)]],
                     texture2d<float,access::read> history [[texture(8)]],
                     texture2d<float,access::read> guides [[texture(9)]],sampler smp [[sampler(0)]],
                     uint2 tid [[thread_position_in_grid]]) {
    float2 uv=(float2(tid)+0.5)/float2(raw.get_width(),raw.get_height());
    float z=depth.read(tid);
    float3 p=reconstruct(uv,z,f);
    float3 rasterPoint=p;
    float3 d=normalize(p-f.eye.xyz);
    uint code=uint(codes.read(tid).r);
    Hit h={p,code,length(p-f.eye.xyz)};
    Atlas atlas={tex,smp,lights,faces,windField(f)};
    atlas.radianceAddresses=cacheAddresses;
    atlas.radiance=cache;
    atlas.radianceEpoch=cacheSettings.x;
    // Sparse fixed pixel lattice. No global atomic per ray and no phase
    // change between the two exact-pose audit captures.
    bool sampleCache=cacheSettings.y!=0 && all((tid&7u)==2u);
    bool audit=cacheSettings.z!=0;
    if(measure!=0) atlas.giCounts=map+262144;
    // Dynamic fragments and the outer raster horizon retain their primary depth.
    if(f.params.w>0 && (code&(524288u|4194304u))==0) h=trace(scene,atlas,f.eye.xyz,d,f.medium.w*1.5);
    float4 g=0, r=0;
    uint mask=0;
    float3 albedo=0;
    float3 c=0;
    if(h.code) {
        // Reconstructed depth can drift behind a voxel plane. Snap only
        // raster cube faces, never shaped, actor, water or crossed geometry.
        uint id=(h.code>>3u)&255u;
        if(f.params.w==0 && (h.code&(524288u|4194304u))==0 && id!=10 && !foliage(id)) {
            uint axis=(h.code&7u)/2u;
            h.p[axis]=round(h.p[axis]);
            p=h.p;
        }
        // Direct and glossy are current-frame signals. Separate their RNG
        // from the advancing GI sequence and its variable path lengths.
        uint pixel=tid.x+tid.y*7589u;
        uint seed=pixel;
        uint giSeed=pixel+uint(f.params.x)*127819u;
        Surface s=material(h,-d,atlas,f);
        if(!audit) c=lighting(s,-d,scene,atlas,shadow,f,seed,true,false);
        float4 diffuseConfig=f.gi;
        diffuseConfig.y=peripheralRate(uv,f.gi.y,f.lamp.z>0);
        float4 volume=audit ? float4(0,0,0,1) : cloudSegment(f.eye.xyz,d,h.t,f);
        float3 cameraWeight=volume.a*exp(-absorption(uint(f.medium.z))*h.t)*(1-atmosphericLoss(h,f));
        albedo=diffuse(s)*cameraWeight;
        uint m=uint(f.medium.z);
        uint next=dot(d,s.axis)<0 ? s.id : s.outside;
        float eta=ior(m)/ior(next);
        float cosine=dot(d,s.n);
        bool internal=clearBlock(s.id) && f.limits.z>0 && eta*eta*(1-cosine*cosine)>1;
        mask=effectMask(albedo,s.rough,f.limits.y,internal);
        if(f.limits.x<=0) mask&=~1u;
        uint start=0;
        int ng=0;
        if((mask&1u) && f.gi.x>0) {
            float4 cached=cachedDiffuse(h,s,-d,atlas);
            if(sampleCache)
                atomic_fetch_add_explicit(cacheDiagnostics+(cached.w>0 ? 1 : cached.w<0 ? 2 : 0),
                                          1u,memory_order_relaxed);
            if(cached.w>0) {
                float3 indirect=albedo*cached.rgb;
                if(sampleCache) {
                    uint3 rgb=uint3(round(clamp(indirect,0.f,64.f)*256));
                    for(uint j=0;j<3;j++)
                        atomic_fetch_add_explicit(cacheDiagnostics+4+j,rgb[j],memory_order_relaxed);
                }
                c+=f.limits.x*indirect;
                mask&=~1u;
            } else if(!audit) {
                start=diffuseSequence(diffuseConfig,tid,uint(f.params.x));
                if(cacheSettings.x!=0) {
                    // The resolve uses this same lattice. Do not promote
                    // every mismatched silhouette into an extra ray path.
                    ng=all(tid==sampleOwner(diffuseConfig,tid,uint(f.params.x))) ? 1 : 0;
                } else {
                    ng=freshBudget(diffuseConfig,tid,code,z,rasterPoint,f,codes,depth,history,guides,start);
                }
                if(sampleCache && ng>0)
                    atomic_fetch_add_explicit(cacheDiagnostics+3,uint(ng),memory_order_relaxed);
            }
        }
        if(audit) {
            raw.write(float4(clamp(c,0.f,64.f),0),tid);
            gi.write(float4(0),tid);
            spec.write(float4(0),tid);
            modulation.write(float4(0),tid);
            return;
        }
        if(ng>0) {
            if(atlas.giCounts) atomic_fetch_add_explicit(atlas.giCounts+4,1u,memory_order_relaxed);
            for(int i=0;i<ng;i++) {
                float2 pair=diffusePair(tid.x+tid.y*7589u,start+uint(i));
                g.rgb+=diffuseTrace(s,-d,scene,atlas,shadow,f,giSeed,true,pair).total;
            }
            g=float4(g.rgb/float(ng),1);
        }
        seed=pixel^0xa5937d31u;
        int nr=(mask&2u) ? guidedBudget(f.spec,tid,uint(f.params.x),code,z,codes,depth) : 0;
        if(nr>0) {
            for(int i=0;i<nr;i++) r.rgb+=glossy(s,-d,scene,atlas,shadow,map,f,seed);
            r=float4(cameraWeight*r.rgb/float(nr),1);
        }
        seed=pixel^0x39a44f13u;
        if(f.gi.x==0) {
            float ao=1;
            for(int i=0;i<int(f.medium.x);i++) {
                float a=rnd(seed), b=rnd(seed);
                Hit occ=trace(scene,atlas,p,direction(s.n,sqrt(a),2*pi*b),f.medium.y);
                if(occ.code) ao-=(1-occ.t/f.medium.y)/f.medium.x;
            }
            c+=ao*diffuse(s)*diffuseSky(s.n,f);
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
            else c+=s.color*(0.12f*f.sky.w);
        }
        c=volume.rgb+volume.a*finish(c,h,d,f,shadow);
    } else if(!audit) { c=haze(skyLight(d,f,true),uint(f.medium.z),18,f); }
    raw.write(float4(clamp(c,0.f,64.f),float(mask)),tid);
    gi.write(clamp(g,0.f,64.f),tid);
    spec.write(clamp(r,0.f,64.f),tid);
    modulation.write(float4(albedo,1),tid);
}
