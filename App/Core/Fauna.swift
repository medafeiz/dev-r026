import Foundation
import simd

enum Species: String, CaseIterable, Codable {
    case tapir, cow, sheep, chicken, rabbit, fish
    var scale: Float {
        switch self {
        case .tapir: return 1.1
        case .cow: return 1.15
        case .sheep: return 0.88
        case .chicken: return 0.46
        case .rabbit: return 0.42
        case .fish: return 0.36
        }
    }
}

struct Animal: Codable {
    var trackingID: UUID? = UUID()
    var kind: Species
    var position: V3
    var yaw: Float
    var step: Float = 0
    var walking = false
    var eating: Float = 0
    var juvenile: Float = 0
    var cooldown: Float = 0
    var raised = false
    var valid: Bool {
        abs(position.x)<2000000 && abs(position.z)<2000000 && (0...256).contains(position.y) &&
        yaw.isFinite && step.isFinite && (0...10).contains(eating) &&
        (0...180).contains(juvenile) && (0...120).contains(cooldown)
    }
}

struct Fauna: Codable {
    static let capacity = 20
    var animals: [Animal] = []
    private var step: UInt32 = 0
    private var spawnAttempt: UInt32 = 0
    var valid: Bool { animals.count<=Self.capacity && animals.allSatisfy(\.valid) }
    mutating func restoreIdentities() {
        var ids = Set<UUID>()
        for i in animals.indices {
            if let id = animals[i].trackingID,ids.insert(id).inserted { continue }
            let id = UUID()
            animals[i].trackingID = id; ids.insert(id)
        }
    }

    mutating func tick(_ player: V3,terrain: Terrain,radius: Float = 48,read: (Cell)->Block) {
        step &+= 1
        for i in animals.indices {
            var a = animals[i]
            let range = simd_distance_squared(a.position,player)
            if range>radius*radius { continue }
            let stride: UInt32 = range<16*16 ? 1 : range<32*32 ? 2 : 4
            if (step &+ UInt32(i))%stride != 0 { continue }
            let dt = Float(stride)*0.1
            a.cooldown = max(0,a.cooldown-dt)
            a.juvenile = max(0,a.juvenile-dt)
            a.eating = max(0,a.eating-dt)
            let epoch = (step &+ UInt32(i*19))/32
            let roll = terrain.hash(Int32(i),Int32(bitPattern:epoch),117)
            let heading = Float(roll%628)*0.01
            a.yaw += atan2(sin(heading-a.yaw),cos(heading-a.yaw))*min(1,dt*2)
            let swimming = a.kind == .fish
            a.walking = swimming || (roll%5>1 && a.eating<=0)
            if !swimming && roll%5==1 && a.eating==0 { a.eating = 0.5 }
            if a.walking {
                let dir = V3(sin(a.yaw),0,-cos(a.yaw))
                let speed: Float = swimming ? 0.92 : a.kind == .rabbit ? 1.18 : 0.56
                var next = a.position+dir*(dt*speed)
                if swimming { next.y += sin(a.step)*dt*0.19 }
                var pass = abs(next.x)<1999999 && abs(next.z)<1999999
                if swimming { pass = pass && read(cell(next)) == .water }
                else {
                    let lead = cell(next+dir*0.28)
                    let foot = lead &- Cell(0,1,0)
                    pass = pass && read(foot).solid && !read(lead).solid && read(lead) != .water &&
                        !read(lead &+ Cell(0,1,0)).solid
                }
                if pass {
                    a.position = next
                    a.step = (a.step+dt*speed*6).truncatingRemainder(dividingBy:2*Float.pi)
                } else { a.walking = false; a.yaw += 0.75 }
            }
            animals[i] = a
        }
        guard step%14==1 && terrain.kind != .observatory && terrain.kind != .laboratory else { return }
        let retire = max(80,radius+16)
        animals.removeAll { !$0.raised && simd_distance_squared($0.position,player)>retire*retire }
        guard animals.count<=Self.capacity-2 else { return }
        spawnAttempt &+= 1
        let center = cell(player)
        let roll = terrain.hash(center.x,center.z,spawnAttempt)
        let x = center.x+Int32(roll%33)-16, z = center.z+Int32((roll>>8)%33)-16
        let y = Int32(terrain.column(x,z).0+1)
        guard abs(x)<1999999 && abs(z)<1999999 && y<254 else { return }
        let water = read(Cell(x,y,z)) == .water
        var species: Species
        if water { species = .fish }
        else {
            switch terrain.habitat(Cell(x,y,z)) {
            case .rainforest,.cedar: species = .tapir
            case .dunes,.snowfields: species = .rabbit
            case .highlands: species = .sheep
            default: species = [.cow,.sheep,.chicken,.rabbit,.tapir][Int(spawnAttempt%5)]
            }
        }
        for offset: Int32 in [0,2] {
            let p = Cell(x+offset,y,z)
            let spawn = V3(p)+V3(0.5,water ? 0.5 : 0,0.5)
            let clear = water ? read(p) == .water :
                read(p &- Cell(0,1,0)).solid && !read(p).solid && !read(p &+ Cell(0,1,0)).solid
            if clear && abs(spawn.x)<1999999 && simd_distance_squared(spawn,player)>16 &&
                !animals.contains(where:{ simd_distance_squared($0.position,spawn)<1 }) {
                animals.append(Animal(kind:species,position:spawn,yaw:Float(roll%628)*0.01))
            }
        }
    }

    func pair(near p: V3) -> (Int,Int)? {
        guard animals.count<Self.capacity else { return nil }
        for i in animals.indices {
            let a = animals[i]
            guard a.juvenile==0 && a.cooldown==0 && simd_distance_squared(p,a.position)<36 else { continue }
            for j in animals.indices where j>i {
                let b = animals[j]
                if a.kind == b.kind && b.juvenile==0 && b.cooldown==0 && simd_distance_squared(a.position,b.position)<25 {
                    return (i,j)
                }
            }
        }
        return nil
    }
    mutating func breed(near p: V3,life: inout Survival) -> Bool {
        guard let (i,j) = pair(near:p),life.bag[.wheat,default:0]>=2 else { return false }
        life.bag[.wheat,default:0] -= 2
        animals[i].cooldown = 90; animals[j].cooldown = 90
        animals[i].eating = 2; animals[j].eating = 2
        var baby = animals[i]
        baby.trackingID = UUID()
        baby.raised = true; baby.juvenile = 120
        baby.yaw += 1.8
        animals.append(baby)
        return true
    }
}

struct AvatarPose {
    var phase: Float = 0, drive: Float = 0, yaw: Float = 0
    var interact: Float = 0, swim: Float = 0, crouch: Float = 0, flight: Float = 0
    mutating func tick(_ dt: Float,_ p: Player,from old: V3,wet: Bool) {
        let delta = p.position-old
        let travel = simd_length(SIMD2(delta.x,delta.z))
        phase = (phase+travel*2.7).truncatingRemainder(dividingBy:2*Float.pi)
        let blend = min(1,dt*10)
        drive += (min(1.5,travel/max(0.01,dt*4))-drive)*blend
        let heading = travel>0.001 ? atan2(delta.x,-delta.z) : p.yaw
        let relative = limited(atan2(sin(heading-p.yaw),cos(heading-p.yaw)),-0.7,0.7)
        let desired = p.yaw+relative-yaw
        yaw += atan2(sin(desired),cos(desired))*blend
        swim += ((wet ? 1 : 0)-swim)*blend
        crouch += ((p.low ? 1 : 0)-crouch)*blend
        flight += ((p.flying ? 1 : 0)-flight)*blend
        interact = max(0,interact-dt*4.2)
    }
}
