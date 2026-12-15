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
    init() {}
    init(_ p: Cell,_ block: Block,_ lamp: LampSettings) {
        center = V4(V3(p)+V3(repeating:0.5),lamp.power)
        color = V4(lamp.color,Float(block.rawValue))
        let oriented = block == .spotLamp || block == .beamLamp
        direction = V4(lamp.axis,oriented ? cos(lamp.cone*Float.pi/360) : -1)
    }
}
