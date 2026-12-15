#include "Surface.h"

kernel void denoiseGuides(constant Frame &f [[buffer(0)]],constant Emitter *lights [[buffer(3)]],texture2d_array<float> tex [[texture(0)]],
                          constant uint *faces [[buffer(4)]],
                          depth2d<float> depth [[texture(1)]],texture2d<float,access::read> codes [[texture(2)]],
                          texture2d<float,access::write> albedo [[texture(3)]],
                          texture2d<float,access::write> metal [[texture(4)]],
                          texture2d<float,access::write> normal [[texture(5)]],
                          texture2d<float,access::write> rough [[texture(6)]],
                          sampler smp [[sampler(0)]],uint2 tid [[thread_position_in_grid]]) {
    float2 uv=(float2(tid)+0.5)/float2(depth.get_width(),depth.get_height());
    float3 p=reconstruct(uv,depth.read(tid),f);
    float3 toEye=f.eye.xyz-p;
    Hit h={p,uint(codes.read(tid).r),length(toEye)};
    Atlas atlas={tex,smp,lights,faces,windField(f)};
    Surface s=material(h,normalize(toEye),atlas,f);
    albedo.write(float4(diffuse(s),1),tid);
    metal.write(float4(f0(s),1),tid);
    normal.write(float4(s.n,1),tid);
    rough.write(float4(s.rough),tid);
}
