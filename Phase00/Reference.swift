import Foundation

struct Probe {
    var origin, direction: V
    init(_ p: F, _ d: F, _ length: Float = 256) {
        origin = V(p,length)
        direction = V(d / (d*d).sum().squareRoot(),0)
    }
}

// Exhaustive exposed rectangle intersection, independent of DDA and the AS.
// A ray starting in solid sees the first exterior surface.
func reference(_ w: World, _ r: Probe) -> [V] {
    var hits = [V]()
    var best = r.origin.w
    for f in w.faces {
        let axis = Int(f.w & 7)/2
        if r.direction[axis] == 0 { continue }
        let t = (Float(f[axis])-r.origin[axis])/r.direction[axis]
        if t < 0.0001 || t > best+0.00001 || t > r.origin.w { continue }
        let p = r.origin + t*r.direction
        let u = (axis+1)%3, v = (axis+2)%3
        if p[u] < Float(f[u])-0.00001 || p[u] > Float(f[u]+1)+0.00001 ||
            p[v] < Float(f[v])-0.00001 || p[v] > Float(f[v]+1)+0.00001 { continue }
        if t < best-0.00001 { hits.removeAll() }
        best = t
        hits.append(V(t,Float(f.w & 7),Float(f.w >> 3),1))
    }
    return hits.isEmpty ? [.zero] : hits
}

// Same hit, distance and material remain mandatory. Only a pair of
// independently verified nearest exposed normals can resolve an edge.
func edgeAgreement(_ w: World,_ ray: Probe,_ a: V,_ b: V) -> Bool {
    guard a.w == 1 && b.w == 1 && a.z == b.z && a.y != b.y &&
          abs(a.x-b.x) <= 0.0005 else { return false }
    let candidates = reference(w,ray)
    return [a,b].allSatisfy { hit in
        candidates.contains { $0.w == 1 && $0.y == hit.y && $0.z == hit.z && abs($0.x-hit.x) <= 0.0005 }
    }
}

func probes(_ w: World) -> [Probe] {
    let n = Float(w.n), c = n/2
    var list = [Probe(F(c+0.5,c+2.5,c+0.5),F(0,-1,0)),
                Probe(F(-1,-1,-1),F(1,1,1)), Probe(F(n+1,n+1,n+1),F(-1,-1,-1)),
                Probe(F(-1,1.5,1.5),F(1,0,0),0.5),
                Probe(F(0,0.5,0.5),F(1,0,0)), Probe(F(n,0.5,0.5),F(-1,0,0)),
                Probe(F(-1,0.5,0.5),F(0,0,1))]
    for axis in 0..<3 {
        var d = F.zero
        d[axis] = 1
        for sign: Float in [-1,1] {
            list.append(Probe(F(repeating: 0.5),sign*d))
            list.append(Probe(F(repeating:c+0.25)+sign*n*d,-sign*d))
        }
    }
    for i in 0..<48 {
        list.append(Probe(F(c+0.31,c+0.21,c+0.17),F(Float(i%9)-4.1,Float(i%7)-3.2,Float(i%13)-5.6)))
    }
    return list
}
