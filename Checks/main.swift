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
