import Foundation
import simd

enum CameraMode { case player, cinema, photo }

struct CameraRig {
    var lastInput = 0.0
    var start = 0.0
    var mode = CameraMode.player
    var photo: Player?
    func shouldOrbit(_ now: Double,enabled: Bool,playing: Bool,safe: Bool) -> Bool {
        mode == .player && enabled && playing && safe && now-lastInput>=30
    }
    mutating func reset(_ now: Double) {
        mode = .player; lastInput = now; photo = nil
    }
    mutating func fly(_ input: Controls,creative: Bool,read: (Cell)->Block) {
        guard var p = photo else { return }
        if creative {
            p.tick(Float(TickClock.step),input,read)
        } else {
            p.yaw += input.turn.x
            p.pitch = limited(p.pitch+input.turn.y,-1.52,1.52)
        }
        photo = p
    }
    // Keep the authoritative avatar separate from any viewing transform.
    func orbit(_ player: Player,at time: Double,read: (Cell)->Block) -> (Player,V3) {
        let t = Float(time-start)
        let yaw = player.yaw+t*0.145
        let rise = 0.25+0.1*sin(t*0.42)
        let focus = player.eyes-V3(0,0.33,0)
        let dir = V3(-sin(yaw)*cos(rise),sin(rise),cos(yaw)*cos(rise))
        var origin = focus
        for i in 1...84 {
            let candidate = focus+dir*(Float(i)*0.05)
            if player.blocked(candidate-V3(0,0.19,0),0.38,read) { break }
            origin = candidate
        }
        var camera = player
        camera.yaw = yaw; camera.pitch = -rise
        return (camera,origin)
    }
}

extension World {
    var safeForCinema: Bool {
        let p = save.player
        guard chunks[tile(cell(p.position))] != nil, p.grounded || p.flying,
              medium(at:p.eyes) != .water else { return false }
        if let life = save.survival {
            return life.safe && p.grounded && read(cell(p.position-V3(0,0.08,0))).solid
        }
        return true
    }
}
