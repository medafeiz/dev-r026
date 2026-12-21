#include <metal_stdlib>
#include <metal_raytracing>
using namespace metal;
using namespace raytracing;

struct Params {
    uint4 size; // width, height, side, scene
    uint4 run;  // workload, reach, bounces, spp
};
struct Probe { float4 origin, direction; };
struct Vertex { float4 clip [[position]]; float4 surface; };

inline float3 normalFor(uint side) {
    float3 n = 0;
    n[side/2] = (side&1) ? 1.f : -1.f;
    return n;
}
inline float3 eye(Params p) {
    float n = p.size.z;
    return p.size.w == 3 ? float3(5.3,n*0.48,5.3) : float3(n*0.5,n*0.78,-n*0.15);
}
inline float3 forwardDir(Params p) {
    return normalize(p.size.w == 3 ? float3(0.32,-0.22,1) : float3(0,-0.62,1));
}
vertex Vertex primary(uint id [[vertex_id]], device const uint4 *faces [[buffer(0)]],
                      constant Params &p [[buffer(1)]]) {
    uint4 f = faces[id/6];
    uint a = (f.w&7)/2;
    uint j = (id%6 < 3) ? id%6 : (id%6 == 3 ? 2 : (id%6 == 4 ? 1 : 3));
    float3 v = float3(f.xyz);
    v[(a+1)%3] += float(j&1);
    v[(a+2)%3] += float(j>>1);
    float3 d = v-eye(p), z = forwardDir(p), x = normalize(cross(float3(0,1,0),z));
    float w = dot(d,z);
    return {float4(dot(d,x)*1.65f*p.size.y/p.size.x,dot(d,cross(z,x))*1.65f,w-0.05f,w),
            float4(v,float(f.w))};
}
fragment float4 surfacePass(Vertex v [[stage_in]]) { return v.surface; }

inline uint hash32(uint x) {
    x ^= x>>16; x *= 0x7feb352du; x ^= x>>15; x *= 0x846ca68bu;
    return x^(x>>16);
}
inline float random01(thread uint &s) {
    s = hash32(s+0x9e3779b9u);
    return float(s>>8)*0x1p-24f;
}
inline float3 cosineDir(float3 n, thread uint &s) {
    float a = random01(s)*6.2831853f;
    float u = random01(s);
    float3 x = normalize(cross(abs(n.y)>0.5f ? float3(1,0,0) : float3(0,1,0),n));
    return sqrt(u)*(cos(a)*x+sin(a)*cross(n,x))+sqrt(1-u)*n;
}
kernel void batches(device Probe *rays [[buffer(0)]], constant Params &p [[buffer(1)]],
                    uint2 xy [[thread_position_in_grid]]) {
    uint i = xy.x+xy.y*p.size.x, s = i+731;
    float3 z = forwardDir(p), x = normalize(cross(float3(0,1,0),z));
    float2 uv = (float2(xy)+0.5f-float2(p.size.xy)*0.5f)*2.f/(1.65f*p.size.y);
    float3 o = eye(p), d = normalize(z+uv.x*x-uv.y*cross(z,x));
    if (p.run.x != 3) {
        float a = random01(s);
        float b = random01(s);
        o = float3(a,0.62f,b)*float(p.size.z);
        d = p.run.x == 4 ? cosineDir(float3(0,-1,0),s) :
            normalize(float3(random01(s)-0.5f,-0.6f,a-0.5f));
    }
    rays[i] = {float4(o,float(p.run.y)),float4(d,0)};
}

// Distance, oriented face, material, hit. Visibility queries only consume w.
inline float4 traceRay(primitive_acceleration_structure accel, device const uint4 *faces,
                      device const uchar *, device const ulong *, uint,
                      float3 o, float3 d, float reach, bool visibility) {
    ray r;
    r.origin=o; r.direction=d; r.min_distance=0.0001f; r.max_distance=reach;
    intersector<triangle_data> q;
    q.assume_geometry_type(geometry_type::triangle);
    q.accept_any_intersection(visibility);
    auto h = q.intersect(r,accel);
    if (h.type == intersection_type::none) return 0;
    if (visibility) return float4(0,0,0,1);
    uint f = faces[h.primitive_id/2].w;
    return float4(h.distance,float(f&7),float(f>>3),1);
}

inline uint offset3(uint3 v,uint n) { return v.x+n*(v.y+n*v.z); }
inline bool bitSet(ulong mask,uint3 v) { return (mask & (1ul<<offset3(v&3u,4))) != 0; }
inline uint firstAxis(float3 v) { return v.x<=v.y && v.x<=v.z ? 0 : (v.y<=v.z ? 1 : 2); }

inline float4 traceRay(uint mode, device const uint4 *, device const uchar *cells,
                      device const ulong *bits, uint n, float3 o, float3 d, float reach, bool visibility) {
    int3 stepDir = select(int3(-1),int3(1),d>0);
    float3 inv = 0, nearT = -INFINITY, farT = INFINITY;
    for (uint k=0;k<3;k++) {
        if (d[k]==0) {
            if (o[k]<0 || o[k]>=float(n)) return 0;
        } else {
            inv[k] = 1.f/d[k];
            nearT[k] = ((d[k]>0 ? 0.f : float(n))-o[k])*inv[k];
            farT[k] = ((d[k]>0 ? float(n) : 0.f)-o[k])*inv[k];
        }
    }
    uint axis = firstAxis(-nearT);
    float t = max(nearT[axis],0.0001f);
    if (t>=farT[firstAxis(farT)] || t>reach) return 0;
    float3 start = o+t*d;
    int3 cell = clamp(int3(select(floor(start),ceil(start)-1.f,d<0)),0,int(n)-1);
    uint previous = 0;
    bool initial = nearT[axis]<0.0001f;
    uint b=n/4;
    for (uint iteration=0;iteration<3*n+4;iteration++) {
        bool outside = any(cell<0) || any(cell>=int(n));
        uint m=0, span=1;
        if (!outside) {
            uint3 v=uint3(cell);
            if (mode==2) {
                ulong coarse = bits[b*b*b+offset3(v>>4,n/16)];
                if (!coarse) span=16;
                else if (!bitSet(coarse,v>>2)) span=4;
                else if (bitSet(bits[offset3(v>>2,b)],v)) m=cells[offset3(v,n)];
            } else m=cells[offset3(v,n)];
        }
        if (!initial && ((previous==0)!=(m==0))) {
            if (visibility) return float4(0,0,0,1);
            bool positive = (d[axis]<0) != (previous!=0);
            return float4(t,float(2*axis+uint(positive)),float(m ? m : previous),1);
        }
        if (outside) return 0;
        initial=false;
        previous=m;
        int3 low = cell & -int(span);
        int3 edge = select(low,low+int(span),d>0);
        float3 times = select((float3(edge)-o)*inv,float3(INFINITY),d==0);
        axis=firstAxis(times);
        t=times[axis];
        if (t>reach) return 0;
        if (span==1) cell += select(int3(0),stepDir,times==t);
        else {
            float3 point=o+t*d;
            cell=clamp(int3(select(floor(point),ceil(point)-1.f,d<0)),low,low+int(span)-1);
            cell=select(cell,edge+min(stepDir,int3(0)),times==t);
            // A brick exit can coincide with a unit plane on another axis.
            float3 plane=round(point);
            bool3 tied=(plane-o)*inv==t; // parallel inv is zero and t is positive
            cell=select(cell,int3(plane)+min(stepDir,int3(0)),tied);
            times=select(times,float3(t),tied);
        }
        // A closed surface can be touched without entering the diagonal
        // cell. Enumerate incident cells only at simultaneous plane events.
        uint mask=uint(times.x==t) | (uint(times.y==t)<<1) | (uint(times.z==t)<<2);
        if ((mask & (mask-1u))!=0u) {
            int3 prior=cell-select(int3(0),stepDir,times==t);
            for (uint subset=1;subset<=mask;subset++) {
                if ((subset & mask)!=subset) continue;
                int3 q=prior+select(int3(0),stepDir,(uint3(1,2,4)&subset)!=0u);
                uint value=0;
                if (all(q>=0) && all(q<int(n))) value=cells[offset3(uint3(q),n)];
                if ((value==0)==(previous==0)) continue;
                if (visibility) return float4(0,0,0,1);
                // Removing one bit gives an earlier, opposite-occupancy
                // neighbor, so the returned face is necessarily exposed.
                uint k=(subset&1u) ? 0u : ((subset&2u) ? 1u : 2u);
                if (previous) {
                    q[k]-=stepDir[k];
                    value=cells[offset3(uint3(q),n)];
                }
                bool positive=(d[k]<0)!=(previous!=0);
                return float4(t,float(2*k+uint(positive)),float(value),1);
            }
        }
    }
    return 0;
}

inline float3 diffuse(uint m) {
    return m==1 ? float3(0.46,0.34,0.21) : (m==3 ? float3(0.18,0.46,0.12) : float3(0.68));
}

template<typename Accel>
inline float4 evaluate(Accel accel,device const uint4 *faces,device const uchar *cells,
                       device const ulong *bits,device const Probe *rays, Params p,
                       texture2d<float,access::read> g,uint2 xy) {
    uint i = xy.x+p.size.x*xy.y;
    if (p.run.x<=4) {
        Probe r=rays[i];
        return traceRay(accel,faces,cells,bits,p.size.z,r.origin.xyz,r.direction.xyz,r.origin.w,p.run.x==2);
    }
    float4 base=g.read(xy);
    float3 sky=float3(0.24,0.36,0.54);
    if (base.w<0.5f) return float4(sky,0);
    uint seed=i+731, count=0;
    float3 result=0;
    float3 sun=normalize(float3(0.41,1,-0.27));
    for (uint sampleID=0;sampleID<p.run.w;sampleID++) {
        float3 point=base.xyz, n=normalFor(uint(round(base.w))&7), throughput=1;
        uint material=uint(round(base.w))>>3;
        for (uint depth=0;depth<=p.run.z;depth++) {
            if (material==4) { result+=throughput*float3(6,4,2); break; }
            float3 o=point+n*0.001f;
            throughput*=diffuse(material);
            float cosine=max(dot(n,sun),0.f);
            if (cosine>0) {
                count++;
                if (!traceRay(accel,faces,cells,bits,p.size.z,o,sun,float(p.run.y),true).w)
                    result+=throughput*(3.f/3.14159265f)*cosine;
            }
            if (depth==p.run.z) break;
            float3 d=cosineDir(n,seed);
            count++;
            float4 h=traceRay(accel,faces,cells,bits,p.size.z,o,d,float(p.run.y),false);
            if (!h.w) { result+=throughput*sky; break; }
            point=o+d*h.x;
            n=normalFor(uint(h.y));
            material=uint(h.z);
        }
    }
    return float4(result/float(p.run.w),float(count));
}

#define ARGUMENTS device const uint4 *faces [[buffer(0)]], device const uchar *cells [[buffer(1)]], \
    device const ulong *bits [[buffer(2)]], device const Probe *rays [[buffer(3)]], \
    constant Params &p [[buffer(4)]], device float4 *out [[buffer(5)]], \
    texture2d<float,access::read> g [[texture(0)]], uint2 xy [[thread_position_in_grid]]
kernel void hardware(primitive_acceleration_structure accel [[buffer(6)]], ARGUMENTS) {
    out[xy.x+p.size.x*xy.y]=evaluate(accel,faces,cells,bits,rays,p,g,xy);
}
kernel void denseGrid(ARGUMENTS) {
    out[xy.x+p.size.x*xy.y]=evaluate(1u,faces,cells,bits,rays,p,g,xy);
}
kernel void hierarchy(ARGUMENTS) {
    out[xy.x+p.size.x*xy.y]=evaluate(2u,faces,cells,bits,rays,p,g,xy);
}
