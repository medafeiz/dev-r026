import Foundation
import simd

struct Controls {
    var walk = SIMD2<Float>.zero
    private(set) var jumpPressed = false, crouchPressed = false
    var jump = false { didSet { if jump && !oldValue { jumpPressed = true } } }
    var crouch = false { didSet { if crouch && !oldValue { crouchPressed = true } } }
    var sprint = false
    var turn = SIMD2<Float>.zero
    // A held key and a held touch have independent release and cancel events.
    // Preserve only their original rising edges after combining the holds.
    func combined(with other: Controls) -> Controls {
        var result = self
        result.walk += other.walk
        result.walk /= max(1,simd_length(result.walk))
        result.turn += other.turn
        result.sprint = sprint || other.sprint
        result.jump = jump || other.jump
        result.crouch = crouch || other.crouch
        result.jumpPressed = jumpPressed || other.jumpPressed
        result.crouchPressed = crouchPressed || other.crouchPressed
        return result
    }
    mutating func consume() -> Controls {
        let sample = self
        jumpPressed = false; crouchPressed = false; turn = .zero
        return sample
    }
    mutating func cancel(_ key: WritableKeyPath<Controls,Bool>) {
        self[keyPath:key] = false
        if key == \.jump { jumpPressed = false }
        if key == \.crouch { crouchPressed = false }
    }
}

struct TickClock {
    private var last: Double?
    private var remainder = 0.0
    static let step = 1.0/60.0
    mutating func count(at time: Double) -> Int {
        defer { last = time }
        guard let last else { return 0 }
        remainder = min(6*Self.step,remainder+max(0,time-last))
        let n = Int((remainder+1e-9)/Self.step)
        remainder = max(0,remainder-Double(n)*Self.step)
        return n
    }
}

struct Player: Codable {
    var position: V3
    var yaw: Float = 0, pitch: Float = -0.16, velocity: Float = 0
    var grounded = false, flying = false, low = false, third = false
    var slots: [Block] = [.turf,.basalt,.bark,.tile,.glass,.mirror,.lamp,.water,.coral]
    var slot = 0
    var height: Float { low ? 1.35 : 1.8 }
    var eyes: V3 { position + V3(0,height-0.16,0) }
    var forward: V3 { V3(sin(yaw)*cos(pitch),sin(pitch),-cos(yaw)*cos(pitch)) }
    var right: V3 { V3(cos(yaw),0,sin(yaw)) }

    func cells(at p: V3, height h: Float) -> (Cell,Cell) {
        (cell(p - V3(0.295,0,0.295)), cell(p + V3(0.295,h-0.001,0.295)))
    }
    func overlaps(_ p: Cell) -> Bool {
        let (a,b) = cells(at: position,height: height)
        return all(p .>= a) && all(p .<= b)
    }
    func blocked(_ p: V3, _ h: Float, _ read: (Cell)->Block) -> Bool {
        let (a,b) = cells(at:p,height:h)
        for x in a.x...b.x {
            for y in a.y...b.y {
                for z in a.z...b.z where read(Cell(x,y,z)).solid { return true }
            }
        }
        return false
    }
    mutating func tick(_ dt: Float, _ input: Controls, _ read: (Cell)->Block) {
        yaw += input.turn.x
        pitch = limited(pitch + input.turn.y,-1.52,1.52)
        let wet = read(cell(position+V3(0,0.6,0))) == .water
        let down = input.crouch || input.crouchPressed
        low = !flying && !wet && down || blocked(position,1.8,read)
        var v = right * input.walk.x + V3(sin(yaw),0,-cos(yaw)) * input.walk.y
        v /= max(1,simd_length(v))
        v *= flying ? (input.sprint ? 15 : 8) : wet ? 3 : low ? 1.65 : input.sprint ? 7 : 4.2
        if flying || wet {
            let up = input.jump || input.jumpPressed
            velocity = up ? (flying ? 7 : 4) : down ? (flying ? -7 : -4) : wet ? -0.7 : 0
        } else {
            if grounded && input.jumpPressed { velocity = 7.8 }
            velocity = max(-28,velocity - 21*dt)
        }
        v.y = velocity
        let n = max(1,Int(ceil(simd_length(v)*dt/0.16)))
        let delta = v * (dt/Float(n))
        for _ in 0..<n {
            for axis in [0,2,1] where delta[axis] != 0 {
                var next = position
                next[axis] += delta[axis]
                guard abs(next.x) < 2_000_000, abs(next.z) < 2_000_000, next.y <= 284 else { continue }
                if !blocked(next,height,read) {
                    if axis == 1 { grounded = false }
                    if low && grounded && axis != 1 && !blocked(next-V3(0,0.15,0),height,read) { continue }
                    position = next
                } else if axis == 1 {
                    grounded = velocity < 0
                    if grounded { position.y = floor(position.y+0.001) }
                    velocity = 0
                } else if grounded && !low && !flying &&
                            !blocked(position+V3(0,1,0),height,read) && !blocked(next+V3(0,1,0),height,read) {
                    position = next + V3(0,1,0)
                }
            }
        }
    }
    func camera(_ read: (Cell)->Block) -> V3 {
        guard third else { return eyes }
        var p = eyes
        for i in 1...80 {
            let q = eyes - forward * (Float(i)*0.05)
            if blocked(q-V3(0,0.22,0),0.44,read) { break }
            p = q
        }
        return p
    }

    func target(_ read: (Cell)->Block,offset: SIMD2<Float> = .zero) -> (hit: Cell, before: Cell)? {
        let d = offset == .zero ? forward :
            simd_normalize(forward+right*offset.x+simd_cross(right,forward)*offset.y)
        let offAxis = third && offset != .zero
        let origin = offAxis ? camera(read) : eyes
        guard let hit = traceBlock(origin,d,offAxis ? 11 : 7,read) else { return nil }
        if offAxis {
            // Converge on the visible face from the player's eyes. The camera
            // cannot extend reach or allow interactions through an obstacle.
            let delta = origin+d*(hit.t+0.0001)-eyes
            guard simd_length_squared(delta)>0.000001,
                  let reachable = traceBlock(eyes,simd_normalize(delta),7,read),
                  reachable.hit==hit.hit else { return nil }
            return (reachable.hit,reachable.before)
        }
        return (hit.hit,hit.before)
    }

    // Grid DDA walks exact cell boundaries, including rays parallel to grid axes.
    private func traceBlock(_ p: V3,_ d: V3,_ limit: Float,_ read: (Cell)->Block)
        -> (hit: Cell,before: Cell,t: Float)? {
        var c = cell(p), step = Cell.zero, next = V3(repeating:.infinity)
        for i in 0..<3 where d[i] != 0 {
            step[i] = d[i] > 0 ? 1 : -1
            next[i] = (Float(c[i]) + (d[i] > 0 ? 1 : 0) - p[i]) / d[i]
        }
        for _ in 0..<32 {
            let axis = next.x <= next.y && next.x <= next.z ? 0 : next.y <= next.z ? 1 : 2
            let t = next[axis]
            guard t <= limit else { break }
            let before = c
            c[axis] += step[axis]
            next[axis] += abs(1/d[axis])
            let block = read(c)
            if block != .air && !(block == .water && read(cell(p)) == .water) { return (c,before,t) }
        }
        return nil
    }
}
