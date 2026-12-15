import Foundation

/// Development-only repeatable Observatory camera. Does not write a player transform.
struct CameraProbe {
    static func pose(_ seconds: Double) -> Player {
        let t = Float(max(0,seconds-60).truncatingRemainder(dividingBy:30))
        let angle = t*(2*Float.pi/30)
        var p = Player(position:V3(0.5+sin(angle)*2.2,33,6.5+sin(2*angle)*0.9))
        p.yaw = 0.72*sin(angle*2)
        p.pitch = -0.16-0.22*sin(angle)
        return p
    }
}
