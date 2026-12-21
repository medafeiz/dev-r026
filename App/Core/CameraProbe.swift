import Foundation
import simd

/// Calibration starts only with the reference terrain resident. Exclude
/// time spent paused or in the background from the repeatable route.
struct ProbeClock {
    private var previous: Double?
    private var cut = -1
    private(set) var seconds: Double?
    func projected(_ now: Double,view: Int) -> Double {
        guard let seconds,cut == view,let previous else { return seconds ?? 0 }
        return seconds+max(0,now-previous)
    }
    mutating func advance(_ now: Double,ready: Bool,view: Int) {
        guard seconds != nil || ready else { return }
        seconds = projected(now,view:view)
        previous = now
        cut = view
    }
    var phase: String {
        guard let seconds else { return "Loading reference scene" }
        return (seconds<60 ? "Stationary" : "Moving")+" · \(Int(seconds)) s"
    }
}

/// Development-only repeatable Observatory camera. Does not write a player transform.
struct CameraProbe {
    // Used only by the two matched T15 modes, never by saved looks.
    enum Transport: String {
        case timing, counts

        var options: Options {
            var o = Options.profile(.custom)
            o.output = 1080; o.scaling = .temporal; o.quality = .ultra
            o.fps = 30; o.interpolate = true; o.hdr = true; o.debug = true
            o.distance = 4; o.simulationChunks = 4; o.rayChunks = 4; o.horizonChunks = 8
            o.rt = true; o.path = false; o.gi = true; o.bounces = 2
            o.giSPP = 1; o.peripheralGI = true; o.giDiv = 4; o.giRange = 5
            o.intensity = 3; o.history = 0
            o.reflections = true; o.specBounces = 1; o.specSPP = 0.25
            o.specDiv = 1; o.specRange = 12
            o.transmission = true; o.interfaces = 3; o.caustics = 0
            o.shadowStrength = 1; o.shadows = true; o.shadowSPP = 1
            o.shadowRange = 64; o.sunSize = 5; o.colored = true
            return o
        }

        // Transport.metal stores eight UInt32 values per origin in a 256-byte slot.
        static let origins = ["camera","primaryGI","glossy","glossyGI","through","throughGI"]
        static let stride = 256
        static func report(_ values: UnsafeBufferPointer<UInt32>) -> String {
            precondition(values.count >= origins.count*8+2)
            let rows = origins.enumerated().map { i,name in
                let row = values[(i*8)..<(i*8+8)]
                return name+"="+row.map { String($0) }.joined(separator:",")
            }.joined(separator:" ")
            return rows+" repairPixelsGI,glossy=\(values[48]),\(values[49])"
        }
    }

    // Disposable seed and clearing. Use normal world generation and streaming
    // along the route so motion tests include tile uploads and AS rebuilds.
    static func field() -> Save {
        var terrain = Terrain()
        terrain.seed = 170450
        var state = Save("Coastal flight",terrain)
        state.player = fieldPose(0)
        for x: Int32 in -6...6 {
            for z: Int32 in -5...8 {
                for y: Int32 in 62...79 {
                    state.edits[Cell(x,y,z)] = y>66 ? .air : y==66 ? .turf : .earth
                }
            }
        }
        var herd = Fauna()
        for (index,kind) in [Species.tapir,.cow,.sheep,.chicken,.rabbit].enumerated() {
            let position = V3(Float(index*2)-3.5,67,Float(index%2)*2-1)
            herd.animals.append(Animal(kind:kind,position:position,yaw:2.5-Float(index)*0.4))
        }
        state.fauna = herd
        return state
    }
    static func fieldPose(_ seconds: Double) -> Player {
        let t = Float(max(0,seconds-60).truncatingRemainder(dividingBy:30))
        let rise = min(1,min(t,30-t)/3)
        let height = rise*rise*(3-2*rise)
        let angle = limited((t-3)/24,0,1)*2*Float.pi
        var p = Player(position:V3(0.5+54*sin(angle),67+17*height,6.5-54*(1-cos(angle))))
        p.yaw = angle; p.pitch = -0.16-0.42*height
        p.flying = true
        return p
    }
    static let receiver = V3(2.5,34.5,-4)
    static func diffusePose(_ seconds: Double) -> Player {
        let angle = Float(max(0,seconds-60).truncatingRemainder(dividingBy:30))*Float.pi/15
        var p = Player(position:V3(2.5-1.3*abs(sin(angle)),33,1.5+sin(2*angle)))
        let toward = simd_normalize(receiver-p.eyes)
        p.yaw = atan2(toward.x,-toward.z)+0.33*sin(2*angle)
        p.pitch = asin(toward.y)+0.16*sin(angle)
        return p
    }
    static func diffuseRoom() -> Save {
        var terrain = Terrain()
        terrain.kind = .laboratory; terrain.seed = 404
        var room = Save("Baffled light study",terrain)
        room.player = diffusePose(0)
        // No direct light can reach the chalk receiver from behind its
        // supporting wall. The opposite red wall can see the four emitters.
        for x: Int32 in -5...5 {
            for y: Int32 in 32...38 {
                for z: Int32 in -6...4 {
                    let p = Cell(x,y,z)
                    let window = (-2...(-1)).contains(x) && (34...35).contains(y)
                    if z == -6 { room.edits[p] = window ? .whiteLamp : .obsidian }
                    else if z == -5 { room.edits[p] = window ? .air : .chalk }
                    else if z == 4 { room.edits[p] = .coral }
                    else if abs(x)==5 || y==32 || y==38 { room.edits[p] = .chalk }
                }
            }
        }
        return room
    }
    static func pose(_ seconds: Double) -> Player {
        let t = Float(max(0,seconds-60).truncatingRemainder(dividingBy:30))
        let angle = t*(2*Float.pi/30)
        var p = Player(position:V3(0.5+sin(angle)*2.2,33,6.5+sin(2*angle)*0.9))
        p.yaw = 0.72*sin(angle*2)
        p.pitch = -0.16-0.22*sin(angle)
        return p
    }
}

struct TemporalVariance {
    private(set) var count = 0
    private(set) var rejected = 0
    private(set) var mean = 0.0
    private var m2 = 0.0
    mutating func add(_ value: Double) {
        guard value.isFinite, value>=0 else { rejected += 1; return }
        count += 1
        let delta = value-mean
        mean += delta/Double(count)
        m2 += delta*(value-mean)
    }
    var variance: Double { count>1 ? m2/Double(count-1) : 0 }
    var summary: String {
        String(format:"n %d rejected %d mean %.7f variance %.9f",count,rejected,mean,variance)
    }
}
