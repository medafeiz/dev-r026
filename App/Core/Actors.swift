import Foundation
import simd

struct ActorRanges {
    enum Key: Hashable { case explorer, animal(UUID) }
    private var ranges: [Key:Range<Int>] = [:]
    mutating func record(_ key: Key,_ range: Range<Int>) { ranges[key] = range }
    // A topology change (for example removing small features at distance)
    // must never pair unrelated vertices, even if the total mesh size matches.
    func matching(_ previous: ActorRanges) -> [(current:Range<Int>,old:Range<Int>)] {
        ranges.compactMap { key,now in
            guard let old = previous.ranges[key],old.count==now.count else { return nil }
            return (now,old)
        }
    }
}

/// Articulated cuboids are expanded once into the same triangle stream used
/// by the depth, material, shadow and ray passes.
struct ActorMesh {
    var vertices = [V4]()
    private(set) var ranges = ActorRanges()
    private var origin = V3.zero, yaw: Float = 0, scale: Float = 1

    private mutating func part(_ center: V3,_ span: V3,_ paint: Block,
                               pivot: V3? = nil,pitch: Float = 0,turn: Float = 0) {
        let joint = pivot ?? center
        let local = simd_quatf(angle:-turn,axis:V3(0,1,0))*simd_quatf(angle:pitch,axis:V3(1,0,0))
        let body = simd_quatf(angle:-yaw,axis:V3(0,1,0))
        let orientation = body*local
        let anchor = origin+body.act(joint+local.act(center-joint))*scale
        let base = anchor-orientation.act(span)*(scale*0.5)
        let x = orientation.act(V3(span.x*scale,0,0))
        let y = orientation.act(V3(0,span.y*scale,0))
        let z = orientation.act(V3(0,0,span.z*scale))
        for face in 0..<6 {
            let axis = face/2
            let along = axis==0 ? x : axis==1 ? y : z
            let u = axis==0 ? y : axis==1 ? z : x
            let v = axis==0 ? z : axis==1 ? x : y
            let start = face%2==0 ? base+along : base
            let normal = simd_normalize(face%2==0 ? along : -along)
            // Twelve normal bits in the unused adjacent-medium and biome fields.
            let heading = Int(((atan2(normal.z,normal.x)+Float.pi)*(32/Float.pi)).rounded()) & 63
            let elevation = Int(((asin(limited(normal.y,-1,1))/Float.pi+0.5)*63).rounded())
            let bits = heading+64*elevation
            let packed = (1<<19) | ((bits&255)<<11) | ((bits>>8)<<20)
            let code = Float(packed+Int(paint.rawValue)*8+face)
            let a = V4(start,code), b = V4(start+u,code), c = V4(start+u+v,code), d = V4(start+v,code)
            vertices.append(contentsOf:[a,b,c,c,d,a])
        }
    }

    mutating func explorer(_ player: Player,_ pose: AvatarPose,time: Float) {
        let first = vertices.count
        defer { ranges.record(.explorer,first..<vertices.count) }
        origin = player.position; yaw = pose.yaw; scale = 1
        let stride = sin(pose.phase)*pose.drive
        let crouch = pose.crouch
        let swim = pose.swim
        let flight = pose.flight
        let airborne = player.grounded ? Float(0) : limited(player.velocity/9,-1,1)
        let bob = (0.012*sin(time*2.4)+0.038*abs(stride))-0.38*crouch-0.45*swim
        let torso = V3(0,1.04+bob,0)
        let lean: Float = -0.24*crouch-0.78*swim-0.12*pose.drive
        part(torso,V3(0.54,0.64,0.34),.azure,pitch:lean)
        part(torso+V3(0,0.52,-0.16*swim),V3(0.44,0.44,0.44),.planks,
             pitch:player.pitch,turn:player.yaw-yaw)
        part(torso+V3(0,0.745,-0.16*swim),V3(0.48,0.08,0.5),.obsidian,
             pivot:torso+V3(0,0.52,-0.16*swim),pitch:player.pitch,turn:player.yaw-yaw)
        for side: Float in [-1,1] {
            let shoulder = torso+V3(0.353*side,0.24,0)
            let hip = torso+V3(0.136*side,-0.30,0)
            let kick = -0.64*stride*side+0.28*airborne*side-0.45*flight-0.88*swim
            let bend = 0.33*crouch+0.35*max(0,stride*side)
            let upper = kick+bend
            let knee = hip+V3(0,-cos(upper),-sin(upper))*(0.36-0.07*crouch)
            part((hip+knee)*0.5,V3(0.21,simd_distance(hip,knee),0.25),.obsidian,pitch:upper)
            let lower = upper-2*bend
            let shin = 0.36-0.12*crouch
            part(knee+V3(0,-shin/2,0),V3(0.21,shin,0.25),.coalOre,pivot:knee,pitch:lower)
            let swing = side>0 ? 1.6*sin(pose.interact*Float.pi) : 0
            let arm = 0.56*stride*side+0.65*flight+swim*(1.2+sin(time*5+side))+swing
            part(shoulder-V3(0,0.26,0),V3(0.16,0.6,0.2),.coral,pivot:shoulder,pitch:arm)
        }
    }

    mutating func animal(_ a: Animal,time: Float,detailed: Bool) {
        let first = vertices.count
        defer {
            if let id = a.trackingID { ranges.record(.animal(id),first..<vertices.count) }
        }
        origin = a.position; yaw = a.yaw; scale = a.kind.scale*(a.juvenile>0 ? 0.6 : 1)
        let swing = a.walking ? sin(a.step) : 0
        if a.kind == .rabbit { origin.y += max(0,swing)*0.12 }
        let breathing = 0.012*sin(time*2+a.yaw)
        let dark = Block.obsidian
        let paint: Block
        switch a.kind {
        case .tapir: paint = dark
        case .cow: paint = .earth
        case .chicken,.sheep: paint = .snow
        case .rabbit: paint = .sand
        case .fish:
            part(.zero,V3(0.45,0.68,1.36),.coral,turn:0.14*swing)
            part(V3(0,0,0.81),V3(0.13,0.87,0.46),.azure,turn:-0.52*swing)
            return
        }
        let height: Float = a.kind == .chicken ? 0.64 : 0.53
        let dip: Float = a.eating>0 ? 0.31+0.06*sin(time*7) : 0
        let head = V3(0,height+0.21-dip,-0.54)
        part(V3(0,height+breathing,0),V3(0.57,0.51,0.95),paint)
        part(head,V3(0.40,0.40,0.42),paint,pitch:-dip)
        if a.kind == .tapir {
            part(V3(0,height+breathing,0.13),V3(0.59,0.53,0.46),.snow)
            part(head+V3(0,-0.13,-0.25),V3(0.17,0.25,0.19),.coalOre,pitch:-0.38)
        } else if a.kind == .cow {
            part(V3(0,height,0.16),V3(0.59,0.52,0.29),.tile)
            part(head+V3(0,-0.1,-0.23),V3(0.34,0.15,0.10),.coral)
        } else if a.kind == .chicken {
            part(head+V3(0,0,-0.25),V3(0.24,0.12,0.2),.planks)
            part(head+V3(0,0.24,0),V3(0.1,0.12,0.29),.coral)
        } else if a.kind == .sheep {
            part(head-V3(0,0,0.16),V3(0.38,0.32,0.19),.coalOre)
        }
        for side: Float in [-1,1] {
            if a.kind == .rabbit { part(head+V3(side*0.12,0.39,0),V3(0.11,0.42,0.14),paint,pitch:-0.21) }
            if detailed {
                part(head+V3(side*0.128,0.038,-0.218),V3(0.06,0.065,0.035),a.kind == .tapir ? .snow : dark)
                if a.kind == .cow || a.kind == .tapir {
                    part(head+V3(0.16*side,0.22,0),V3(0.09,0.12,0.12),a.kind == .cow ? .sand : dark)
                }
            }
            for end: Float in [-1,1] {
                if a.kind == .chicken && end>0 { continue }
                let foot = V3(0.18*side,(height-0.15)*0.5,a.kind == .chicken ? 0 : 0.31*end)
                let joint = V3(foot.x,height-0.15,foot.z)
                part(foot,V3(0.12,height-0.15,0.145),a.kind == .chicken ? .planks : dark,
                     pivot:joint,pitch:0.45*swing*side*end)
            }
        }
    }
}
