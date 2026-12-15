import Foundation
import simd

/// The exact same triangles feed Metal, the raster fallback and the lab inspector.
struct OpticalShape {
    struct Facet {
        let a, b, c, n: V3
        func intersect(_ p: V3,_ d: V3) -> Float? {
            let x = b-a, y = c-a
            let h = simd_cross(d,y)
            let det = simd_dot(x,h)
            guard abs(det)>1e-8 else { return nil }
            let u = simd_dot(p-a,h)/det
            let k = simd_cross(p-a,x)
            let v = simd_dot(d,k)/det
            guard u >= -0.0001 && v >= -0.0001 && u+v <= 1.0001 else { return nil }
            let t = simd_dot(y,k)/det
            return t>0.0001 ? t : nil
        }
    }
    let facets: [Facet]
    init(_ b: Block,at p: Cell,degrees: Float) {
        let center = V3(p)+V3(repeating:0.5)
        let rotation = simd_quatf(angle:degrees*Float.pi/180,axis:V3(0,1,0))
        func placed(_ v: V3) -> V3 { center+rotation.act(v) }
        var triangles = [Facet]()
        func face(_ a: V3,_ b: V3,_ c: V3,_ outward: V3) {
            let cross = simd_cross(b-a,c-a)
            if simd_length_squared(cross)<1e-12 { return }
            let n = simd_normalize(simd_dot(cross,outward)<0 ? -cross : cross)
            triangles.append(Facet(a:placed(a),b:placed(b),c:placed(c),n:rotation.act(n)))
        }
        func quad(_ a: V3,_ b: V3,_ c: V3,_ d: V3,_ n: V3) {
            face(a,b,c,n); face(a,c,d,n)
        }
        if b == .convexLens || b == .concaveLens {
            // Rotationally symmetric parabolic surfaces with a closed rim.
            let slices = 24, rings = 6
            func ring(_ i: Int,_ j: Int,_ side: Float) -> V3 {
                let angle = Float(j%slices)*2*Float.pi/Float(slices)
                let r = Float(i)/Float(rings)
                let bulge = b == .convexLens ? 1-r*r : r*r
                return V3(0.427*r*cos(angle),0.427*r*sin(angle),side*(0.036+0.14*bulge))
            }
            for j in 0..<slices {
                for sign: Float in [-1,1] {
                    for i in 1...rings {
                        quad(ring(i-1,j,sign),ring(i,j,sign),ring(i,j+1,sign),ring(i-1,j+1,sign),V3(0,0,sign))
                    }
                }
                let a = ring(rings,j,-1), d = ring(rings,j,1)
                quad(a,ring(rings,j+1,-1),ring(rings,j+1,1),d,a+d)
            }
        } else {
            // Extrude a cross section in the horizontal plane. All rotations fit one cell.
            let polygon: [V3]
            let y: Float
            if b == .prism {
                polygon = [V3(-0.36,0,0.18),V3(0.36,0,0.18),V3(-0.36,0,-0.24)]
                y = 0.42
            } else {
                let x: Float = b == .fibre ? 0.10 : 0.47
                let z: Float = b == .fibre ? 0.48 : 0.055
                y = b == .fibre ? 0.10 : 0.47
                polygon = [V3(-x,0,z),V3(x,0,z),V3(x,0,-z),V3(-x,0,-z)]
            }
            let up = V3(0,y,0)
            let inside = polygon.reduce(V3.zero,+)/Float(polygon.count)
            for i in polygon.indices {
                let a = polygon[i], d = polygon[(i+1)%polygon.count]
                quad(a+up,a-up,d-up,d+up,(a+d)*0.5-inside)
                face(inside+up,a+up,d+up,up)
                face(inside-up,d-up,a-up,-up)
            }
        }
        facets = triangles
    }
    func append(to vertices: inout [V4],material: Block) {
        for f in facets {
            // Shaped materials have air outside. Encode azimuth and inclination
            // in the spare face, adjacent-medium and biome fields (Surface.h).
            let az = Int((atan2(f.n.z,f.n.x)*128/Float.pi).rounded()) & 255
            let el = 63+Int((asin(limited(f.n.y,-1,1))*126/Float.pi).rounded())
            let packed = (1<<19) | (az<<11) | ((el&15)<<20) | (el>>4)
            let code = Float(packed+Int(material.rawValue)*8)
            vertices.append(contentsOf:[V4(f.a,code),V4(f.b,code),V4(f.c,code)])
        }
    }
}
