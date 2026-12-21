import Foundation

typealias I = SIMD3<Int>
typealias F = SIMD3<Float>
typealias U = SIMD4<UInt32>
typealias V = SIMD4<Float>

struct World {
    let n: Int
    var cells: [UInt8]
    var faces = [U]()
    var occupied = 0
    var edit: I { I(n/2, n/2, n/2) }

    func index(_ p: I) -> Int { p.x + n * (p.y + n * p.z) }
    func material(_ p: I) -> UInt8 {
        guard p.min() >= 0 && p.max() < n else { return 0 }
        return cells[index(p)]
    }

    init(_ n: Int, _ scene: Int, changed: Bool = false) {
        precondition(n >= 32 && n % 16 == 0)
        self.n = n
        cells = .init(repeating: 0, count: n*n*n)
        for z in 0..<n {
            for x in 0..<n {
                var seed = UInt32(731 + x + n*z)
                seed = (seed ^ (seed >> 7)) &* 2654435761
                let h = n/4 + Int(3*sin(Double(x)*0.31) + 2*cos(Double(z)*0.4))
                for y in 0..<n {
                    var m: UInt8 = 0
                    switch scene {
                    case 1:
                        if y < h+n/8 || (x%9 < 5 && z%9 < 5 && y < n/2) { m = 1 }
                    case 2:
                        if x%21 < 3 && z%21 < 3 && y < h+6 { m = 2 }
                    case 3:
                        if y < 3 || y >= n-2 || x == 0 || z == 0 || x == n-1 || z == n-1 ||
                            (x%12 == 0 && z%12 > 3) || (z%12 == 0 && x%12 > 3) { m = 2 }
                        if y == n-3 && x%8 == 3 && z%8 == 3 { m = 4 }
                        if y < n/3 && seed%13 < 3 && x%12 > 5 && z%12 > 5 { m = 1 }
                    case 4:
                        if y < h { m = 1 }
                        if seed%23 == 0 && y >= h && y < h+6 { m = 3 }
                        if x%11 == 4 && z%9 == 2 && y == h+2 { m = 4 }
                    default:
                        if y < n/4 || (x%13 == 0 && y < n/2 && z%7 < 4) { m = 1 }
                    }
                    if m != 0 { cells[index(I(x,y,z))] = m }
                }
            }
        }
        if scene == 5 { cells[index(edit)] = changed ? 4 : 0 }
        extract()
    }

    mutating func extract() {
        occupied = 0
        faces.removeAll(keepingCapacity: true)
        for i in cells.indices where cells[i] != 0 {
            occupied += 1
            let p = I(i%n, i/n%n, i/(n*n))
            for side in 0..<6 {
                var q = p
                q[side/2] += side%2 == 1 ? 1 : -1
                if material(q) != 0 { continue }
                let a = side%2 == 1 ? q : p
                faces.append(U(UInt32(a.x),UInt32(a.y),UInt32(a.z),UInt32(side) | UInt32(cells[i]) << 3))
            }
        }
    }

    func masks() -> [UInt64] {
        let b = n/4, k = n/16
        var bits = [UInt64](repeating: 0, count: b*b*b+k*k*k)
        for i in cells.indices where cells[i] != 0 {
            let x = i%n, y = i/n%n, z = i/(n*n)
            let a = x/4, c = y/4, d = z/4
            bits[a+b*(c+b*d)] |= 1 << (x%4 + 4*(y%4 + 4*(z%4)))
            bits[b*b*b + a/4+k*(c/4+k*(d/4))] |= 1 << (a%4 + 4*(c%4 + 4*(d%4)))
        }
        return bits
    }

    func vertices() -> [V] {
        var out = [V]()
        out.reserveCapacity(faces.count*6)
        for f in faces {
            let axis = Int(f.w & 7)/2
            for j in [0,1,2,2,1,3] {
                var v = V(Float(f.x),Float(f.y),Float(f.z),1)
                v[(axis+1)%3] += Float(j&1)
                v[(axis+2)%3] += Float(j>>1)
                out.append(v)
            }
        }
        return out
    }
}
