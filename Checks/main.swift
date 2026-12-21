import Foundation

for n in [32,64,96] {
    for scene in 1...5 {
        let w = World(n,scene)
        precondition(!w.faces.isEmpty && w.occupied == w.cells.filter { $0 != 0 }.count)
        let m = w.masks(), b = n/4, k = n/16
        precondition(m.prefix(b*b*b).reduce(0) { $0+$1.nonzeroBitCount } == w.occupied)
        for i in w.cells.indices {
            let x = i%n, y = i/n%n, z = i/(n*n)
            let mask = m[x/4+b*(y/4+b*(z/4))]
            let macro = m[b*b*b+x/16+k*(y/16+k*(z/16))]
            let bit = x%4 + 4*(y%4 + 4*(z%4))
            let brick = x/4%4 + 4*(y/4%4 + 4*(z/4%4))
            precondition((mask & (1 << bit) != 0) == (w.cells[i] != 0))
            precondition((macro & (1 << brick) != 0) == (mask != 0))
        }
        for f in w.faces {
            var p = I(Int(f.x),Int(f.y),Int(f.z))
            let a = Int(f.w & 7)/2
            if f.w & 1 == 1 { p[a] -= 1 }
            precondition(UInt32(w.material(p)) == f.w >> 3)
            p[a] += f.w & 1 == 1 ? 1 : -1
            precondition(w.material(p) == 0)
        }
        print("PASS",n,scene,w.occupied,w.faces.count*2)
    }
}
let w = World(32,5), added = World(32,5,changed:true)
let p = probes(w)
precondition(reference(w,p[0])[0].x == 10.5)
precondition(reference(added,p[0])[0] == V(1.5,3,4,1))
precondition(reference(w,p[3])[0] == .zero)
precondition(reference(w,p[4])[0].x == 32)
precondition(reference(w,p[5])[0].x == 32)
precondition(reference(w,p[1])[0].x > 1.73)
precondition(w.vertices().count == w.faces.count*6)
print("PASS boundary, inside, corner, reach, edit and triangle expansion")

// Probe 2 moves from (n+1)^3 along the negative lattice diagonal.
// Compare the incident-cell rule against exhaustive exposed rectangles.
func diagonal(_ w: World, _ skip: Bool) -> V {
    let n = w.n
    var k = n
    let masks = w.masks(), b = n/4, a = n/16
    while k >= 0 {
        for subset in 1...7 {
            let p = I(k-(subset&1), k-((subset>>1)&1), k-((subset>>2)&1))
            let m = w.material(p)
            if m != 0 {
                let axis = subset.trailingZeroBitCount
                return V(Float(n+1-k)*Float(3).squareRoot(),Float(2*axis+1),Float(m),1)
            }
        }
        if k == 0 { break }
        let i = (k-1)/4, j = i/4
        if skip && masks[b*b*b+j+a*(j+a*j)] == 0 { k = 16*j }
        else if skip && masks[i+b*(i+b*i)] == 0 { k = 4*i }
        else { k -= 1 }
    }
    return .zero
}
for n in [32,64,96] {
    for scene in 1...5 {
        let grid = World(n,scene)
        let truth = reference(grid,probes(grid)[2])
        for skip in [false,true] {
            let h = diagonal(grid,skip)
            precondition(truth.contains { abs($0.x-h.x)<0.0005 && $0.y==h.y && $0.z==h.z && $0.w==h.w })
        }
        if scene == 4 && n == 64 {
            precondition(truth.contains { abs($0.x-76.210236)<0.0005 && $0.z==3 })
            precondition(!truth.contains { abs($0.x-79.67434)<0.0005 })
        }
        print("PASS probe2",n,scene,truth[0].x)
    }
}

let dense = World(64,1)
let x = 121614%782, y = 121614/782
let u = Float(2*x+1-782)/594, v = Float(2*y+1-360)/594
let inv: Float = 1 / (1+Float(0.62)*0.62).squareRoot()
let cameraRay = Probe(F(32,49.92,-9.6),F(u,-0.62*inv-v*inv,inv-v*0.62*inv),64)
let top = V(61.387325,3,1,1), front = V(61.387325,4,1,1)
precondition(edgeAgreement(dense,cameraRay,top,front))
for bad in [V(61.387325,0,1,1),V(61.388325,4,1,1),V(61.387325,4,3,1),V.zero] {
    precondition(!edgeAgreement(dense,cameraRay,top,bad))
}
print("PASS S1 T03 pixel 121614, reject wrong face, distance, material and miss")
