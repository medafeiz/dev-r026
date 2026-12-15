import Foundation
import simd

typealias V3 = SIMD3<Float>
typealias V4 = SIMD4<Float>
typealias Cell = SIMD3<Int32>
typealias Tile = SIMD2<Int32>

func cell(_ p: V3) -> Cell { Cell(Int32(floor(p.x)), Int32(floor(p.y)), Int32(floor(p.z))) }
func tile(_ c: Cell) -> Tile { Tile(c.x >> 4, c.z >> 4) }
func limited<T: Comparable>(_ v: T, _ low: T, _ high: T) -> T { min(high, max(low, v)) }

enum Block: UInt8, CaseIterable, Codable {
    case air, turf, earth, basalt, sand, snow, bark, leaves, grass, flower
    case water, glass, amber, copper, mirror, lamp, coral, azure, tile, obsidian
    // 20...35 optical media. Keep IDs append-only and in sync with Surface.h.
    case roseGlass, redGlass, goldGlass, limeGlass, greenGlass, tealGlass, cyanGlass, skyGlass
    case blueGlass, violetGlass, purpleGlass, pinkGlass, smokeGlass, iceGlass, frostedGlass, crystal
    case polishedSteel, brushedSteel, chalk
    case whiteLamp, redLamp, orangeLamp, goldLamp, limeLamp, greenLamp, cyanLamp
    case skyLamp, blueLamp, purpleLamp, pinkLamp, rgbLamp, spotLamp, beamLamp
    case moonFern, glowcap, seaSpark, coalOre, ironOre
    case planks, furnace, chest, tilledSoil, seedling, wheat, bed
    case swivelMirror, redFilter, prism, convexLens, concaveLens, fibre, sensor
    var shaped: Bool { (65...70).contains(rawValue) }
    var name: String {
        if self == .lamp { return "Warm lamp" }
        if self == .rgbLamp { return "RGB lamp" }
        return String(describing:self).reduce(into:"") { text,c in
            if c.isUppercase { text += " " }
            text.append(c)
        }.capitalized
    }
    var emits: Bool { self == .lamp || (39...55).contains(rawValue) }
    var adjustable: Bool { self == .rgbLamp || self == .spotLamp || self == .beamLamp }
    var metal: Bool { self == .copper || self == .mirror || self == .swivelMirror || self == .polishedSteel || self == .brushedSteel }
    var roughness: UInt8 {
        switch self {
        case .mirror, .swivelMirror: return 12
        case .copper: return 73
        case .polishedSteel: return 24
        case .brushedSteel: return 127
        case .frostedGlass: return 110
        case .water: return 25
        case .chalk: return 246
        default: return medium ? 18 : 211
        }
    }
    var group: String {
        if emits || medium || metal || self == .chalk || self == .sensor { return "Workshop" }
        switch self {
        case .bark, .leaves, .grass, .flower, .seedling, .wheat: return "Plants"
        case .glass, .amber, .copper, .mirror, .lamp, .tile, .planks, .furnace, .chest, .bed: return "Workshop"
        default: return "Terrain"
        }
    }
    var medium: Bool { self == .water || self == .glass || self == .amber || (20...35).contains(rawValue) || (66...70).contains(rawValue) }
    var plant: Bool { self == .grass || self == .flower || (53...55).contains(rawValue) || self == .seedling || self == .wheat }
    var cutout: Bool { plant || self == .leaves }
    func coverage(_ u: Int,_ v: Int) -> UInt8 {
        switch self {
        case .leaves:
            return ((u*37+v*17+u*v*13) % 23 < 5) ? 0 : 255
        case .grass, .moonFern, .seaSpark, .wheat, .seedling:
            if self == .seedling && v<11 { return 0 }
            let rise = 15-v
            for blade in 0..<5 where rise < 7+(blade*7)%9 {
                let x = 2+blade*3+(blade-2)*rise/9
                if abs(u-x) <= (rise < 5 ? 1 : 0) { return 255 }
            }
            return 0
        case .glowcap:
            return (abs(u-8)<=5 && (9...11).contains(v)) || (abs(u-8)<=2 && v>=7) ? 255 : 0
        case .flower:
            let dx = abs(u-8), dy = abs(v-5)
            let petal = dx+dy <= 5 && (dx <= 1 || dy <= 1 || dx+dy <= 4)
            let stem = v>=6 && (u==8 || (v>9 && v<14 && abs(u-8)==v-9))
            return petal || stem ? 255 : 0
        default: return 255
        }
    }
    var solid: Bool { self != .air && self != .water && !plant }
    var rgb: UInt32 {
        [0,0x71ac54,0x926341,0x686477,0xe7c992,0xe6f6ff,0x855037,0x437938,
         0x95c946,0xffb749,0x358aad,0xccfaff,0xffae45,0xc87849,0xe2e6ef,0xffdb88,
         0xe75448,0x3372d4,0xe3e1d9,0x292838,
         0xff837d,0xf03932,0xffdf47,0xaff743,0x32ce69,0x27c7a5,0x4deefa,0x7fbaff,
         0x445af2,0xa173fa,0xcf54ed,0xff73c1,0x6c7382,0xd2efff,0xdedfe8,0x7fe1e8,
         0xe5e9ef,0xa7b3c0,0xeae4de,
         0xfffef9,0xff3825,0xff801f,0xffdf49,0xb1ff45,0x33fd65,0x36fcfc,
         0x77bfff,0x406bff,0xba55ff,0xff54bb,0xffffff,0xffffff,0xffffff,
         0x5bffc0,0xb586ff,0x59ecff,0x34313b,0xb58e76,
         0xc38d51,0x555567,0xad6536,0x643820,0x68bd44,0xf4ce56,0xb93f41,
         0xf5f8fc,0xff4337,0xe4f1ff,0xa8e7ff,0xc4f7ff,0x82fff7,0x365061][Int(rawValue)]
    }
    var base: V3 {
        let c = rgb
        return V3(Float(c >> 16), Float((c >> 8) & 255), Float(c & 255)) / 255
    }
    var packKey: String {
        if rawValue >= 20 { return "medalight_"+String(describing:self).lowercased() }
        return ["air","grass_top","dirt","stone","sand","snow","log_oak","leaves_oak","tallgrass",
         "flower_dandelion","water_still","glass","glass_orange","copper_block","iron_block",
         "glowstone","concrete_red","concrete_blue","quartz_block_side","obsidian"][Int(rawValue)]
    }
}

enum Landscape: String, Codable, CaseIterable { case islands, flat, observatory, laboratory }
enum Habitat { case dunes, meadow, cedar, highlands, snowfields, rainforest, crystalCaves }
struct Terrain: Codable, Equatable {
    // A missing marker decodes as nil, preserving Phase 1 terrain in old saves.
    var generation: Int? = 2
    var kind: Landscape = .islands
    var seed = Int32.random(in: 0...Int32.max)
    var height = 56
    var sea = 58
    var scale = 88
    var valid: Bool { (generation == nil || generation == 2) && (8...128).contains(height) && (8...108).contains(sea) && (24...240).contains(scale) }

    func habitat(_ p: Cell) -> Habitat {
        guard kind == .islands else { return .meadow }
        let x = p.x, z = p.z
        if generation == 2 && p.y<43 && noise(x,z,45,29)>0.63 { return .crystalCaves }
        let climate = noise(x,z,scale,1)
        if climate<0.24 { return .dunes }
        if climate>0.79 { return .snowfields }
        if climate>0.65 { return .highlands }
        if rainforest(x,z,climate) { return .rainforest }
        return climate>0.5 ? .cedar : .meadow
    }
    private func rainforest(_ x: Int32,_ z: Int32,_ climate: Float) -> Bool {
        generation==2 && (0.24...0.65).contains(climate) && noise(x,z,68,27)>0.62
    }

    func hash(_ x: Int32, _ z: Int32, _ salt: UInt32 = 0) -> UInt32 {
        var h = UInt32(bitPattern: x) &* 0x8da6b343 ^ UInt32(bitPattern: z) &* 0xd8163841
        h ^= UInt32(bitPattern: seed) &+ salt &* 0xcb1ab31f
        h = (h ^ (h >> 16)) &* 0x7feb352d
        h = (h ^ (h >> 15)) &* 0x846ca68b
        return h ^ (h >> 16)
    }
    func noise(_ x: Int32, _ z: Int32, _ size: Int, _ layer: UInt32) -> Float {
        let u = Float(x) / Float(size), v = Float(z) / Float(size)
        let a = Int32(floor(u)), b = Int32(floor(v))
        func smooth(_ f: Float) -> Float { f * f * (3 - 2 * f) }
        let t = smooth(u - Float(a)), s = smooth(v - Float(b))
        func row(_ j: Int32) -> Float {
            let p = Float(hash(a,j,layer)) / Float(UInt32.max)
            return p + t * (Float(hash(a+1,j,layer)) / Float(UInt32.max) - p)
        }
        return row(b) * (1-s) + row(b+1) * s
    }

    // Biomes are dunes, meadow, cedar, highlands and snowfields.
    func column(_ x: Int32, _ z: Int32) -> (Int, Block, UInt32) {
        guard kind == .islands else { return (kind == .flat ? height : 32, .turf, 1) }
        let climate = noise(x,z,scale,1), land = noise(x,z,104,2)
        let rise = noise(x,z,36,3), detail = noise(x,z,9,4)
        let river = abs(noise(x,z,74,5) - 0.5)
        let lake = noise(x,z,32,6)
        let ridge = max(0, climate - 0.52) * 2.4
        let hills = (land - 0.51) * 0.92 + (rise - 0.4) * 0.29 + (detail - 0.5) * 0.08
        var surface = Float(sea) + (hills + ridge * rise) * Float(height)
        let cut = min(limited((river - 0.021) * 28,0,1), limited((lake - 0.11) * 9,0,1))
        surface = min(surface, Float(sea - 4) + cut * Float(height + 32))
        if abs(x) < 9 && abs(z-6) < 9 {
            surface = max(surface, Float(sea+3) - Float(max(abs(x),abs(z-6))) * 0.5)
        }
        let y = limited(Int(surface), 4, 245)
        let top: Block = y <= sea + 1 || climate < 0.24 ? .sand :
            climate > 0.79 || y > sea + 46 ? .snow : climate > 0.65 ? .basalt : .turf
        let roll = hash(x,z,7) % (rainforest(x,z,climate) ? 23 : climate > 0.5 ? 41 : 151)
        return (y,top,roll)
    }

    func generate(_ key: Tile, edits: [Cell: Block], water: [Cell:UInt8] = [:]) -> Chunk {
        var result = Chunk(key)
        let ox = key.x * 16, oz = key.y * 16
        var trees: [(Cell,Bool)] = []
        for x in (ox-3)...(ox+18) {
            for z in (oz-3)...(oz+18) {
                let (top, surface, roll) = column(x,z)
                let tropical = kind == .islands && rainforest(x,z,noise(x,z,scale,1))
                if surface == .turf && roll == 0 && (abs(x)>2 || abs(z-6)>2) {
                    trees.append((Cell(x,Int32(top),z),tropical))
                }
                guard result.covers(x,z) else { continue }
                if kind == .islands {
                    let climate = noise(x,z,scale,1)
                    result.setBiome(x,z,climate<0.24 ? 1 : climate>0.65 ? 2 : tropical ? 3 : 0)
                }
                let cave = noise(x,z,17,8), chamber = noise(x,z,11,9)
                let center = Int(cave * 34) + 9
                let radius = Int(chamber * 10) - 4
                let minerals = generation==2 && kind == .islands
                let vein = minerals ? hash(x,z,31) : 0
                let crystal = minerals && radius>=1 && noise(x,z,45,29)>0.63
                for y in 0...top {
                    if kind == .islands && y > 2 && y < top-3 && abs(y-center) <= radius {
                        if crystal && y==center-radius {
                            if vein%7==0 { result[Cell(x,Int32(y),z)] = .glowcap }
                            else if vein%4==0 { result[Cell(x,Int32(y),z)] = .crystal }
                        }
                        continue
                    }
                    var material: Block = y == top ? surface : y >= top-3 ? .earth : .basalt
                    if minerals && material == .basalt && y>1 && y<top-4 {
                        if y == Int(vein%43)+4 { material = .ironOre }
                        else if y == top-Int((vein>>8)%25)-5 { material = .coalOre }
                    }
                    result[Cell(x,Int32(y),z)] = material
                }
                if kind == .islands {
                    if top < sea {
                        for y in (top+1)...sea { result[Cell(x,Int32(y),z)] = .water }
                        if minerals && top+2<sea && vein%79==0 { result[Cell(x,Int32(top+1),z)] = .seaSpark }
                    } else if tropical && surface == .turf && roll==6 {
                        result[Cell(x,Int32(top+1),z)] = .moonFern
                    } else if surface == .turf && roll > 0 && roll < 6 {
                        result[Cell(x,Int32(top+1),z)] = roll == 2 ? .flower : .grass
                    }
                }
            }
        }
        for (p,tropical) in trees {
            let trunk = tropical ? 9 : 6
            for y in 1...trunk { result[p &+ Cell(0,Int32(y),0)] = .bark }
            for x in -2...2 {
                for z in -2...2 {
                    for y in 4...7 where abs(x)+abs(z)+abs(y-5) <= 3 {
                        let c = p &+ Cell(Int32(x),Int32(y+trunk-6),Int32(z))
                        if result[c] == .air { result[c] = .leaves }
                    }
                }
            }
        }
        if kind == .observatory { result.observatory() }
        for (position, value) in edits { result[position] = value }
        for (p,level) in water { result.setWater(p,level) }
        return result
    }
}

struct Chunk {
    let key: Tile
    private let minX: Int32, minZ: Int32
    // One-cell apron keeps surface decisions independent of streaming order.
    private var cells = [UInt8](repeating: 0, count: 18*18*256)
    private var ceiling: Int32 = 0
    private var biomes = [UInt8](repeating:0,count:18*18)
    mutating func setBiome(_ x: Int32,_ z: Int32,_ value: UInt8) {
        biomes[Int((x-minX)*18+z-minZ)] = value
    }
    private func tint(_ p: Cell,_ b: Block) -> Int {
        guard b == .turf || b == .grass || b == .leaves else { return 0 }
        return Int(biomes[Int((p.x-minX)*18+p.z-minZ)]) << 20
    }
    private var water: [Cell:UInt8] = [:]
    private(set) var emitters = Set<Cell>()
    mutating func setWater(_ p: Cell,_ level: UInt8?) {
        if covers(p.x,p.z) { water[p] = level }
    }
    init(_ id: Tile) { key = id; minX = id.x*16-1; minZ = id.y*16-1 }
    func covers(_ x: Int32, _ z: Int32) -> Bool {
        x >= minX && x < minX+18 && z >= minZ && z < minZ+18
    }
    func openSky(_ p: Cell) -> Bool {
        guard covers(p.x,p.z) else { return false }
        if p.y+1>=ceiling { return true }
        for y in max(0,p.y+1)..<ceiling where self[Cell(p.x,y,p.z)].solid { return false }
        return true
    }
    private func offset(_ p: Cell) -> Int { Int(((p.x-minX)*18 + p.z-minZ)*256 + p.y) }
    subscript(p: Cell) -> Block {
        get {
            guard covers(p.x,p.z), p.y >= 0, p.y < 256 else { return .air }
            return Block(rawValue: cells[offset(p)]) ?? .air
        }
        set {
            guard covers(p.x,p.z), p.y >= 0, p.y < 256 else { return }
            let i = offset(p)
            if newValue.emits && tile(p) == key { emitters.insert(p) }
            else if cells[i] != 0 && !emitters.isEmpty { emitters.remove(p) }
            cells[i] = newValue.rawValue
            if newValue != .air { ceiling = max(ceiling,p.y+1) }
        }
    }
    mutating func observatory() {
        for x: Int32 in -8...8 {
            for z: Int32 in -10...10 {
                self[Cell(x,32,z)] = .tile
                for y: Int32 in 33...40 {
                    var b: Block = .air
                    if z == -9 || (y == 40 && z < -2) { b = .tile }
                    if abs(x) == 7 && z < 4 { b = x < 0 ? .coral : .azure }
                    if z == -8 && abs(x) < 4 && y <= 38 { b = .mirror }
                    if abs(x) == 4 && z == -3 && y < 37 { b = x < 0 ? .glass : .amber }
                    if abs(x) <= 1 && z == -4 && y < 35 { b = .copper }
                    if (abs(x) < 2 && z == -5 && y == 39) || (z == 9 && x == 1 && y < 39) { b = .lamp }
                    if z == 8 && x == -2 && y < 37 { b = .coral }
                    if b != .air { self[Cell(x,y,z)] = b }
                }
                if x >= 2 && x <= 5 && z >= 0 && z <= 4 {
                    for y: Int32 in 30...32 { self[Cell(x,y,z)] = .water }
                }
            }
        }
    }

    // Each surface stores its material, face direction and the adjacent medium.
    // Merge identical runs across consecutive rows, never across a material,
    // medium, face or level boundary. World-space UVs repeat on large quads.
    func mesh(angles: [Cell:Float] = [:]) -> [V4] {
        var vertices: [V4] = []
        vertices.reserveCapacity(4096)
        for face in 0..<6 {
            let axis = face / 2, sign: Int32 = face % 2 == 0 ? 1 : -1
            let u = axis == 0 ? 2 : 0, v = 3-axis-u
            var normal = Cell.zero
            normal[axis] = sign
            let origin = Cell(key.x*16,0,key.y*16)
            let size = Cell(16,ceiling,16)
            var spans = [Int](repeating:-1,count:16)
            for layer: Int32 in 0..<size[axis] {
                for i in spans.indices { spans[i] = -1 }
                for row: Int32 in 0..<size[v] {
                    var p = origin
                    p[axis] += layer; p[v] += row
                    while p[u] < origin[u]+16 {
                        let b = self[p]
                        if b.shaped {
                            if face == 0 {
                                let shape = OpticalShape(b,at:p,degrees:angles[p] ?? 0)
                                shape.append(to:&vertices,material:b)
                            }
                            p[u] += 1
                            continue
                        }
                        let adjacent = self[p &+ normal]
                        let other: Block = adjacent.shaped ? .air : adjacent
                        if b == .water && !water.isEmpty {
                            let height = Float(water[p] ?? 8)/8
                            let bottom = other == .water ? Float(water[p &+ normal] ?? 8)/8 : 0
                            if other == .air || other.cutout || (axis != 1 && other == .water && height>bottom) {
                                var a = V3(p)
                                if sign > 0 { a[axis] += axis == 1 ? height : 1 }
                                if axis != 1 { a.y += bottom }
                                var du = V3.zero, dv = V3.zero
                                du[u] = 1; dv[v] = axis == 1 ? 1 : height-bottom
                                let code = Float(Int(b.rawValue)*8+face)
                                let q = V4(a,code), r = V4(a+du,code), s = V4(a+du+dv,code), t = V4(a+dv,code)
                                vertices.append(contentsOf:[q,r,s,q,s,t])
                            }
                            p[u] += 1
                            continue
                        }
                        if b.plant {
                            // Two perpendicular, double-sided cutout cards share their
                            // world-space texture coordinates across raster and RT.
                            if face == 0 || face == 4 {
                                var a = V3(p)
                                a[axis] += 0.5
                                var du = V3.zero
                                du[u] = 1
                                let dv = V3(0,1,0)
                                let code = Float(Int(b.rawValue)*8+face+tint(p,b))
                                let q = V4(a,code), r = V4(a+du,code), s = V4(a+du+dv,code), t = V4(a+dv,code)
                                vertices.append(contentsOf:[q,r,s,q,s,t])
                            }
                            p[u] += 1
                            continue
                        }
                        if b == .air || b == other || (p.y == 0 && face == 3) ||
                            (other != .air && !other.cutout && (!other.medium || (b.medium && b.rawValue < other.rawValue))) {
                            p[u] += 1
                            continue
                        }
                        var a = V3(p)
                        if sign > 0 { a[axis] += 1 }
                        let start = p[u]
                        let biome = tint(p,b)
                        p[u] += 1
                        while p[u] < origin[u]+16 && self[p] == b && self[p &+ normal] == other && tint(p,b)==biome {
                            p[u] += 1
                        }
                        var du = V3.zero, dv = V3.zero
                        du[u] = Float(p[u]-start); dv[v] = 1
                        let code = Float(Int(b.rawValue)*8 + face + (other.medium ? Int(other.rawValue)*2048 : 0) + biome)
                        let column = Int(start-origin[u]), last = spans[column]
                        if last >= 0 && vertices[last].w == code &&
                            vertices[last+2][v] == a[v] && vertices[last+2][u] == Float(p[u]) {
                            // q r s, q s t. Move both copies of s and the outer t.
                            vertices[last+2][v] += 1
                            vertices[last+4][v] += 1
                            vertices[last+5][v] += 1
                            continue
                        }
                        spans[column] = vertices.count
                        let q = V4(a,code), r = V4(a+du,code), s = V4(a+du+dv,code), t = V4(a+dv,code)
                        vertices.append(contentsOf: [q,r,s,q,s,t])
                    }
                }
            }
        }
        return vertices
    }
}
