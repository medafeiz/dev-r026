import Foundation
import simd

struct LampSettings: Codable, Equatable {
    var color = V3(repeating:1)
    var power: Float = 6
    var yaw: Float = 0
    var pitch: Float = -35
    var cone: Float = 48
    var valid: Bool {
        all(color .>= .zero) && all(color .<= V3(repeating:1)) &&
            (0...32).contains(power) && (-180...180).contains(yaw) &&
            (-90...90).contains(pitch) && (4...150).contains(cone)
    }
    var axis: V3 {
        let y = yaw*Float.pi/180, p = pitch*Float.pi/180
        return V3(sin(y)*cos(p),sin(p),-cos(y)*cos(p))
    }
    init(_ b: Block) {
        color = b.base
        if b.plant { power = 6*50/255 }
        if b == .beamLamp { cone = 10 }
    }
}

/// ABI shared with Surface.h. A negative cone cosine selects omnidirectional emission.
struct SceneEmitter {
    var center = V4.zero, color = V4.zero, direction = V4.zero
    // Pack material and exposed +/-X, +/-Y, +/-Z faces into an exact float integer.
    var faceMask: Int { Int(color.w) >> 8 }
    init() {}
    init(_ p: Cell,_ block: Block,_ lamp: LampSettings, faces: Int = 63) {
        center = V4(V3(p)+V3(repeating:0.5),lamp.power)
        color = V4(lamp.color,Float(Int(block.rawValue) | (faces << 8)))
        let oriented = block == .spotLamp || block == .beamLamp
        direction = V4(lamp.axis,oriented ? cos(lamp.cone*Float.pi/360) : -1)
    }
}

/// The shader has room for 32 material records and directly samples four
/// emitters. Keep temporary storage bounded even for lamp-filled chunks.
struct NearbyLights {
    private struct Candidate {
        let p: Cell
        let distance: Float
        func precedes(_ other: Candidate) -> Bool {
            if distance != other.distance { return distance<other.distance }
            if p.x != other.p.x { return p.x<other.p.x }
            return p.y == other.p.y ? p.z<other.p.z : p.y<other.p.y
        }
    }
    private var nearest = [Candidate]()
    let eye: Cell
    init(_ eye: Cell) {
        self.eye = eye
        nearest.reserveCapacity(32)
    }
    mutating func consider(_ position: Cell) {
        let item = Candidate(p:position,distance:simd_distance_squared(V3(position),V3(eye)))
        if nearest.count == 32 {
            guard item.precedes(nearest[31]) else { return }
            nearest.removeLast()
        }
        var i = nearest.count
        while i>0 && item.precedes(nearest[i-1]) { i -= 1 }
        nearest.insert(item,at:i)
    }
    func ordered(previous: [SceneEmitter],source: (Cell) -> SceneEmitter) -> [SceneEmitter] {
        let active = Set(previous.prefix(4).map { cell(V3($0.center.x,$0.center.y,$0.center.z)) })
        var ranked = [(item:Candidate,light:SceneEmitter,score:Float)]()
        ranked.reserveCapacity(nearest.count)
        for item in nearest {
            let light = source(item.p)
            let peak = max(light.color.x,light.color.y,light.color.z)
            // Prefer powerful local lights over dim foliage. Modest hysteresis
            // keeps nearly equal sources from swapping at every cell boundary.
            let power = light.faceMask == 0 ? 0 : light.center.w*peak*peak
            let score = power*(active.contains(item.p) ? 1.125 : 1)/(4+item.distance)
            ranked.append((item,light,score))
        }
        ranked.sort { a,b in
            a.score == b.score ? a.item.precedes(b.item) : a.score>b.score
        }
        return ranked.map { $0.light }
    }
}
