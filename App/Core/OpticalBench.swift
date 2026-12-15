import Foundation
import simd

/// A geometric optics query for instruments. Power is relative linear RGB.
struct OpticalBench {
    struct PathSample {
        var points: [V3]
        var power: Float
        var channel: Int
        var surfaces: [Cell] = []
        var sensor: Cell?
        var bounces = 0
        var internalReflections = 0
    }
    struct Report {
        var samples: [PathSample] = []
        func reading(_ p: Cell) -> V3 {
            var power = V3.zero
            for s in samples where s.sensor == p { power[s.channel] += s.power }
            return power
        }
    }
    var angles: [Cell:Float]
    private var shapes: [Cell:OpticalShape] = [:]
    init(_ angles: [Cell:Float] = [:]) { self.angles = angles }
    private func index(_ b: Block,_ channel: Int) -> Float {
        switch b {
        case .prism: return 1.6+0.024*Float(channel-1)
        case .fibre: return 1.47
        case .water: return 1.333
        case .crystal: return 1.74
        case .amber: return 1.62
        default: return b.medium ? 1.51 : 1
        }
    }
    private func loss(_ b: Block,_ channel: Int) -> Float {
        switch b {
        case .redFilter: return V3(0.18,19,24)[channel]
        case .water: return V3(0.14,0.046,0.021)[channel]
        case .amber: return V3(0.04,0.45,1.42)[channel]
        case .glass: return V3(0.055,0.018,0.012)[channel]
        case .prism,.convexLens,.concaveLens,.fibre: return V3(0.04,0.018,0.012)[channel]
        default: return b.medium ? -log(max(0.01,b.base[channel])) : 0
        }
    }
    // DDA between cells, exact two-sided triangle intersections inside instruments.
    mutating func trace(_ origin: V3,_ direction: V3,channel: Int,power: Float,
                        read: (Cell)->Block) -> PathSample {
        var path = PathSample(points:[origin],power:power,channel:channel)
        var p = origin, d = simd_normalize(direction)
        var inside = Block.air
        var budget: Float = 32
        let epsilon: Float = 0.0005
        for _ in 0..<84 {
            let key = cell(p), block = read(key)
            if block == .sensor { path.sensor = key; break }
            if block.solid && !block.shaped && !block.medium && block != .mirror { break }
            var distance = budget
            var axis = -1
            for k in 0..<3 where abs(d[k])>1e-6 {
                let edge = Float(key[k])+(d[k]>0 ? 1 : 0)
                let t = (edge-p[k])/d[k]
                if t<distance { axis = k; distance = max(t,0) }
            }
            var normal = V3.zero
            var next = Block.air
            var surface = key
            if block.shaped {
                if shapes[key] == nil { shapes[key] = OpticalShape(block,at:key,degrees:angles[key] ?? 0) }
                if let shape = shapes[key] {
                    for f in shape.facets {
                        if let t = f.intersect(p,d), t < distance {
                            distance = t; normal = f.n
                        }
                    }
                }
                if simd_dot(d,normal)<0 { next = block }
            }
            p += d*distance
            budget -= distance
            path.power *= exp(-loss(inside,channel)*distance)
            if budget<epsilon || path.power<0.00001 { break }
            if normal == .zero {
                guard axis >= 0 else { break }
                let other = cell(p+d*epsilon)
                let adjacent = read(other)
                if !adjacent.shaped && (adjacent.medium || adjacent == .mirror) {
                    next = adjacent; surface = other
                }
                if next == inside {
                    p += d*epsilon
                    continue
                }
                normal[axis] = d[axis]>0 ? -1 : 1
            }
            if simd_dot(normal,d)>0 { normal = -normal }
            path.points.append(p); path.surfaces.append(surface)
            let material = read(surface)
            let cosine = limited(-simd_dot(normal,d),0,1)
            let n1 = index(inside,channel), n2 = index(next,channel)
            let ratio = n1/n2
            let discriminant = 1-ratio*ratio*(1-cosine*cosine)
            if material == .swivelMirror || material == .mirror || discriminant<0 {
                path.bounces += 1
                if discriminant<0 { path.internalReflections += 1 }
                else { path.power *= 0.92 }
                d += normal*(2*cosine)
            } else {
                let r = (n1-n2)/(n1+n2)
                let fresnel = r*r+(1-r*r)*pow(1-cosine,5)
                path.power *= (1-fresnel)*(1-6.0/255.0)
                d = d*ratio+normal*(ratio*cosine-sqrt(discriminant))
                inside = next
            }
            if path.points.count>=17 { break }
            d = simd_normalize(d)
            p += d*epsilon
        }
        path.points.append(p)
        return path
    }
    mutating func scan(_ lamps: [(Cell,LampSettings)],read: (Cell)->Block) -> Report {
        var result = Report()
        for (key,settings) in lamps.prefix(12) where settings.power>0 {
            let right = V3(cos(settings.yaw*Float.pi/180),0,sin(settings.yaw*Float.pi/180))
            for k in -2...2 {
                let axis = settings.axis
                let offset = right*(Float(k)*0.12)
                let spot = read(key) == .spotLamp
                let spread = tan(settings.cone*Float.pi/360)*Float(k)*0.32
                let d = spot ? simd_normalize(axis+right*spread) : axis
                var start = V3(key)+V3(repeating:0.5)+(spot ? .zero : offset)
                var exit: Float = 2
                for a in 0..<3 where abs(d[a])>1e-6 {
                    let edge = Float(key[a])+(d[a]>0 ? 1 : 0)
                    exit = min(exit,(edge-start[a])/d[a])
                }
                start += d*(exit+0.001)
                for channel in 0..<3 {
                    let color = settings.color[channel]
                    let linear = color<=0.04045 ? color/12.92 : pow((color+0.055)/1.055,2.4)
                    result.samples.append(trace(start,d,channel:channel,power:linear*settings.power/5,read:read))
                }
            }
        }
        return result
    }
}

extension Save {
    static func laboratory() -> Save {
        var land = Terrain()
        land.kind = .laboratory; land.seed = 106
        var save = Save("Optical Lab",land)
        save.player.slots = [.beamLamp,.swivelMirror,.redFilter,.prism,.convexLens,.concaveLens,.fibre,.sensor,.spotLamp]
        save.player.pitch = -0.09
        save.lamps = [:]; save.angles = [:]
        for x: Int32 in -12...12 {
            for z: Int32 in -9...9 {
                save.edits[Cell(x,32,z)] = abs(z)%4==0 ? .tile : .chalk
                if z == -9 || abs(x)==12 {
                    for y: Int32 in 33...38 { save.edits[Cell(x,y,z)] = .tile }
                }
            }
        }
        let stations: [(Int32,Block)] = [(-9,.swivelMirror),(-5,.redFilter),(-2,.prism),
                                         (2,.convexLens),(5,.concaveLens),(9,.fibre)]
        for (x,b) in stations {
            let at = Cell(x,34,0)
            save.edits[at] = b
            save.edits[Cell(x,33,0)] = .brushedSteel
            let lamp = Cell(x,34,b == .fibre ? 1 : 3)
            var settings = LampSettings(.beamLamp)
            settings.pitch = 0; settings.cone = 4; settings.yaw = b == .fibre ? 8 : 0
            save.edits[lamp] = .beamLamp; save.lamps?[lamp] = settings
            save.edits[lamp &- Cell(0,1,0)] = .polishedSteel
            if b == .swivelMirror { save.angles?[at] = 45 }
            let sensor = b == .swivelMirror ? Cell(-7,34,0) : Cell(b == .prism ? x-1 : x,34,-3)
            save.edits[sensor] = .sensor
            save.edits[sensor &- Cell(0,1,0)] = .basalt
        }
        return save
    }
}
