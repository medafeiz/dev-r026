import Foundation
import simd

struct Save: Codable {
    static let currentVersion = 2
    var version = Save.currentVersion
    var id = UUID()
    var name: String
    var terrain: Terrain
    var player: Player
    var time: Float = 145
    var edits: [Cell: Block] = [:]
    var flow: [Cell] = []
    // Water without an entry is a permanent source (including Phase 1 cells).
    // Flowing cells store depth in eighths. A falling column has depth 8.
    var water: [Cell:UInt8]?
    var lamps: [Cell:LampSettings]?
    var angles: [Cell:Float]?
    var climate: Climate?
    var survival: Survival?
    var fauna: Fauna?
    init(_ title: String, _ config: Terrain,survival peaceful: Bool = false) {
        name = String(title.prefix(48)); terrain = config
        let top = config.column(0,6).0
        player = Player(position: V3(0.5,Float(top+1),6.5))
        if peaceful {
            survival = Survival()
            player.slots = [.bark,.planks,.earth,.basalt,.seedling,.furnace,.chest,.bed,.lamp]
        }
    }
    var valid: Bool {
        let p = player.position
        if climate?.valid == false { return false }
        if fauna?.valid == false { return false }
        if let survival, !survival.valid(edits) || player.flying { return false }
        if let water {
            guard water.count <= edits.count,
                  water.allSatisfy({ edits[$0.key] == .water && (1...8).contains($0.value) }) else { return false }
        }
        if let lamps {
            guard lamps.count <= edits.count,
                  lamps.allSatisfy({ edits[$0.key]?.adjustable == true && $0.value.valid }) else { return false }
        }
        if let angles {
            guard angles.count <= edits.count, angles.allSatisfy({
                edits[$0.key]?.shaped == true && (-180...180).contains($0.value)
            }) else { return false }
        }
        return (1...Self.currentVersion).contains(version) && name.count <= 48 && terrain.valid
            && player.slots.count == 9 && (0..<9).contains(player.slot)
            && player.yaw.isFinite && (-1.53...1.53).contains(player.pitch)
            && abs(p.x) < 2_000_000 && abs(p.z) < 2_000_000 && (0...285).contains(p.y)
            && abs(player.velocity) <= 32 && edits.count <= 200_000 && flow.count <= 4096
            && (0...900).contains(time) && edits.keys.allSatisfy(Self.validCell) && flow.allSatisfy(Self.validCell)
    }
    static func validCell(_ p: Cell) -> Bool {
        (-2000010...2000010).contains(p.x) && (-2000010...2000010).contains(p.z) && (0...255).contains(p.y)
    }
}

struct Archive {
    let folder: URL
    static let maxBytes = 24*1024*1024
    private var recovery: URL { folder.appendingPathComponent("Recovery",isDirectory:true) }
    func path(_ id: UUID) -> URL { folder.appendingPathComponent(id.uuidString+".world") }
    func read(_ url: URL) -> Save? {
        guard let size = try? url.resourceValues(forKeys:[.fileSizeKey]).fileSize, size <= Self.maxBytes,
              let bytes = try? Data(contentsOf:url), let save = try? JSONDecoder().decode(Save.self,from:bytes),
              save.valid else { return nil }
        return save
    }
    func load(_ id: UUID) -> Save? {
        for url in [path(id),path(id).appendingPathExtension("bak")] {
            if var s = read(url), s.id == id {
                s.version = Save.currentVersion
                return s
            }
        }
        return nil
    }
    func write(_ save: Save) throws {
        guard save.valid else { throw CocoaError(.fileWriteInvalidFileName) }
        try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
        let url = path(save.id)
        let bytes = try JSONEncoder().encode(save)
        guard bytes.count <= Self.maxBytes else { throw CocoaError(.fileWriteOutOfSpace) }
        let backup = url.appendingPathExtension("bak")
        let primary = read(url)
        let validPrimary = primary?.id == save.id
        let previous = validPrimary ? url : backup
        if let old = validPrimary ? primary : read(previous), old.id == save.id {
            let original = try Data(contentsOf:previous)
            if old.version < save.version {
                try FileManager.default.createDirectory(at:recovery,withIntermediateDirectories:true)
                let preserved = recovery.appendingPathComponent("\(save.id)-v\(old.version).world")
                if !FileManager.default.fileExists(atPath:preserved.path) {
                    try original.write(to:preserved,options:.atomic)
                }
            }
            if validPrimary { try original.write(to:backup,options:.atomic) }
        }
        try bytes.write(to:url,options:.atomic)
    }
    func rename(_ id: UUID,to newName: String) throws {
        let title = newName.trimmingCharacters(in:.whitespacesAndNewlines)
        guard !title.isEmpty, var save = load(id) else { throw CocoaError(.fileReadCorruptFile) }
        save.name = String(title.prefix(48))
        try write(save)
    }
    @discardableResult func copyWorld(_ original: Save) throws -> UUID {
        guard original.valid else { throw CocoaError(.fileReadCorruptFile) }
        var save = original
        save.id = UUID()
        save.version = Save.currentVersion
        save.name = String(save.name.prefix(41))+" • Copy"
        try write(save)
        return save.id
    }
    /// Move both generations to private recovery storage. The primary moves last,
    /// so an interrupted operation never leaves the backup as the new active save.
    @discardableResult func retire(_ id: UUID) throws -> URL {
        let fm = FileManager.default
        let destination = recovery.appendingPathComponent(UUID().uuidString,isDirectory:true)
        let url = path(id)
        let items = [url.appendingPathExtension("bak"),url].filter { fm.fileExists(atPath:$0.path) }
        guard !items.isEmpty else { throw CocoaError(.fileNoSuchFile) }
        try fm.createDirectory(at:destination,withIntermediateDirectories:true)
        for source in items {
            try fm.moveItem(at:source,to:destination.appendingPathComponent(source.lastPathComponent))
        }
        return destination
    }
}

final class World {
    var save: Save
    var aimOffset = SIMD2<Float>.zero
    var selection: (hit: Cell,before: Cell)? { save.player.target(read,offset:aimOffset) }
    private(set) var chunks: [Tile:Chunk] = [:]
    private var revision: [Tile:UInt64] = [:]
    private var dirty = Set<Tile>()
    private var busy = Set<Tile>()
    private let workers: OperationQueue = {
        let q = OperationQueue()
        q.maxConcurrentOperationCount = 2; q.qualityOfService = .userInitiated
        return q
    }()
    private var nearby = [Tile]()
    private var center: Tile?
    private var radius = 0
    var simulationChunks = 3
    func simulated(_ p: Cell) -> Bool {
        let delta = tile(p) &- tile(cell(save.player.position))
        return abs(delta.x)<=simulationChunks && abs(delta.y)<=simulationChunks && chunks[tile(p)] != nil
    }
    private(set) var streamEpoch = 0
    // A completed CPU chunk can still be waiting for its first GPU upload.
    // Edits keep the previous mesh visible, so they do not reopen this gate.
    private var uploaded = Set<Tile>()
    var detailResident: Bool { !nearby.isEmpty && uploaded.count == nearby.count }
    private var meshJobs = 0, meshSeconds = 0.0
    var meshReport: String {
        meshJobs == 0 ? "Mesh worker n/a" :
            String(format:"Mesh worker wall %.2f ms across %d world jobs",1000*meshSeconds/Double(meshJobs),meshJobs)
    }
    var ready: [(Tile,[V4])] = []
    var message = ""
    var stepped: ((Block)->Void)?
    var thunder: (()->Void)?
    private var walk: Float = 0
    private var liquid: Float = 0
    private var cropTime: Float = 0
    private var animalTime: Float = 0
    private(set) var pose = AvatarPose()
    private(set) var index: [Tile:[Cell:Block]] = [:]
    func horizonRequest(_ detail: DetailRanges) -> HorizonRequest {
        HorizonRequest(center:center ?? tile(cell(save.player.position)),detail:detail,
                       epoch:streamEpoch,detailed:Set(nearby))
    }
    private var changedRegions = [Tile:(Cell,Cell)]()
    private var lightCells = [Tile:Set<Cell>]()
    private var lightOrigin: Cell?
    private(set) var lights: [SceneEmitter] = []
    func inspectOptics(at focus: Cell,angle: Float) -> OpticalBench.Report {
        var rotations = save.angles ?? [:]
        if read(focus).shaped { rotations[focus] = angle }
        var bench = OpticalBench(rotations)
        let lamps: [(Cell,LampSettings)] = lights.compactMap { source in
            let p = cell(V3(source.center.x,source.center.y,source.center.z))
            let lamp = read(p)
            guard lamp == .beamLamp || lamp == .spotLamp else { return nil }
            return (p,save.lamps?[p] ?? LampSettings(lamp))
        }
        return bench.scan(lamps,read:read)
    }
    func rotate(_ p: Cell,_ degrees: Float) {
        guard read(p).shaped, (-180...180).contains(degrees) else { return }
        if save.angles == nil { save.angles = [:] }
        save.angles?[p] = degrees
        let key = tile(p)
        revision[key,default:0] &+= 1
        let old = changedRegions[key] ?? (p,p)
        changedRegions[key] = (simd_min(old.0,p),simd_max(old.1,p))
        dirty.insert(key)
        ready.removeAll { $0.0 == key }
    }
    func tune(_ p: Cell,_ settings: LampSettings) {
        guard read(p).adjustable, settings.valid else { return }
        if save.lamps == nil { save.lamps = [:] }
        save.lamps?[p] = settings
        pendingEmission = true
        invalidateLighting(p,p)
        lightOrigin = nil
    }
    func refreshLights(at camera: V3? = nil) {
        let eye = cell(camera ?? save.player.eyes)
        guard eye != lightOrigin else { return }
        lightOrigin = eye
        var sources = NearbyLights(eye)
        for positions in lightCells.values {
            for p in positions { sources.consider(p) }
        }
        let updated = sources.ordered(previous:lights) { p in
            let block = read(p)
            var mask = 0
            if block.plant {
                mask = 0x11 // crossed, two-sided cards
            } else {
                for face in 0..<6 {
                    var q = p
                    q[face/2] += face.isMultiple(of:2) ? 1 : -1
                    let adjacent = read(q)
                    if adjacent == .air || adjacent.cutout || adjacent.medium || adjacent.shaped {
                        mask |= 1 << face
                    }
                }
            }
            return SceneEmitter(p,block,save.lamps?[p] ?? LampSettings(block),faces:mask)
        }
        // An edit may change an emitter in place or expose a previously
        // blocked face without changing the set of emitting cells.
        if pendingLighting != nil && !pendingEmission {
            pendingEmission = updated.prefix(4).contains { source in
                !lights.prefix(4).contains { old in
                    old.center == source.center && old.color == source.color && old.direction == source.direction
                }
            }
        }
        lights = updated
    }
    private var pendingLighting: (Cell,Cell)?
    private var pendingEmission = false
    private func invalidateLighting(_ a: Cell,_ b: Cell) {
        if let (low,high) = pendingLighting {
            pendingLighting = (simd_min(low,a),simd_max(high,b))
        } else { pendingLighting = (a,b) }
    }
    var invalidation: V4 {
        guard let (a,b) = pendingLighting else { return .zero }
        let radius = 5+simd_distance(V3(a),V3(b))*0.5
        return V4((V3(a)+V3(b)+V3(repeating:1))*0.5,radius)
    }
    func diffuseInvalidation(range: Float) -> V4 {
        var region = invalidation
        // An explicit emitter can illuminate a vertex 48 blocks away.
        // Either diffuse segment can then carry that change to the receiver.
        if pendingEmission && region.w>0 { region.w += 48 + 2*range }
        return region
    }
    // An acceleration-only submission does not run the history resolve.
    // Keep changes until a scene command actually consumes them.
    func lightingSubmitted() { pendingLighting = nil; pendingEmission = false }
    func meshUploaded(_ key: Tile?) {
        guard let key, let chunk = chunks[key] else { return }
        uploaded.insert(key)
        // A neighboring mesh upload can uncover a lamp across a chunk boundary.
        if lights.contains(where: { emitter in
            let center = emitter.center
            let origin = tile(cell(V3(center.x,center.y,center.z)))
            return abs(origin.x-key.x)+abs(origin.y-key.y)<=1
        }) { lightOrigin = nil }
        if chunk.emitters != (lightCells[key] ?? []) {
            if changedRegions[key] != nil { pendingEmission = true }
            lightCells[key] = chunk.emitters.isEmpty ? nil : chunk.emitters
            lightOrigin = nil
        }
        guard let (a,b) = changedRegions.removeValue(forKey:key) else { return }
        invalidateLighting(a,b)
    }
    init(_ state: Save) {
        save = state
        save.fauna?.restoreIdentities()
        if save.climate == nil { save.climate = Climate() }
        pose.yaw = state.player.yaw
        queued = Set(state.flow)
        for (p,b) in state.edits { index[tile(p),default:[:]][p] = b }
    }
    func read(_ p: Cell) -> Block {
        if p.y < 0 { return .basalt }
        if p.y > 255 { return .air }
        return chunks[tile(p)]?[p] ?? .basalt
    }
    func medium(at location: V3) -> Block {
        let p = cell(location), block = read(p)
        if block == .water, let level = save.water?[p],
           location.y-Float(p.y) > Float(level)/8 { return .air }
        return block
    }
    func stream(_ range: Int) {
        let here = tile(cell(save.player.position))
        if radius != range || center != here {
            streamEpoch &+= 1
            let retain = radius == range && range>2
            center = here; radius = range
            nearby = []
            let r = Int32(range)
            for x in -r...r {
                for z in -r...r where x*x+z*z <= r*r {
                    nearby.append(here &+ Tile(x,z))
                }
            }
            func distance(_ p: Tile) -> Int32 {
                let d = p &- here
                if abs(d.x)>r+1 || abs(d.y)>r+1 { return .max }
                return d.x*d.x+d.y*d.y
            }
            // Keep already resident tiles for one extra ring. Do not preload that ring.
            if retain {
                for key in chunks.keys {
                    let d = distance(key)
                    if d>r*r && d<=(r+1)*(r+1) { nearby.append(key) }
                }
            }
            nearby.sort { distance($0) < distance($1) }
            let keep = Set(nearby)
            uploaded.formIntersection(keep)
            chunks = chunks.filter { keep.contains($0.key) }
            revision = revision.filter { keep.contains($0.key) || busy.contains($0.key) }
            dirty.formIntersection(keep)
            changedRegions = changedRegions.filter { keep.contains($0.key) }
            lightCells = lightCells.filter { keep.contains($0.key) }
            lightOrigin = nil
            ready.removeAll { !keep.contains($0.0) }
        }
        guard ready.count < 3, busy.count < 2, !dirty.isEmpty || chunks.count < nearby.count else { return }
        for key in nearby {
            if busy.count >= 2 { break }
            guard !busy.contains(key), dirty.contains(key) || chunks[key] == nil else { continue }
            let terrain = save.terrain, serial = revision[key,default:0]
            let existing = chunks[key]
            var edits: [Cell:Block] = [:]
            if existing == nil {
                for dx: Int32 in -1...1 {
                    for dz: Int32 in -1...1 {
                        if let changes = index[key &+ Tile(dx,dz)] {
                            for (p,b) in changes where (-1...16).contains(p.x-key.x*16) && (-1...16).contains(p.z-key.y*16) {
                                edits[p] = b
                            }
                        }
                    }
                }
            }
            let snapshot = edits
            var depths: [Cell:UInt8] = [:]
            if existing == nil, let water = save.water {
                for (p,b) in edits where b == .water { depths[p] = water[p] }
            }
            let levels = depths
            let angles = save.angles ?? [:]
            busy.insert(key)
            workers.addOperation { [weak self] in
                let c = existing ?? terrain.generate(key,edits:snapshot,water:levels)
                let begin = ProcessInfo.processInfo.systemUptime
                let mesh = c.mesh(angles:angles)
                let duration = ProcessInfo.processInfo.systemUptime-begin
                DispatchQueue.main.async { [weak self] in
                    guard let self else { return }
                    self.meshJobs += 1
                    self.meshSeconds += duration
                    self.busy.remove(key)
                    guard self.nearby.contains(key), self.revision[key,default:0] == serial else { return }
                    self.chunks[key] = c
                    self.dirty.remove(key)
                    self.ready.append((key,mesh))
                }
            }
        }
    }
    func change(_ p: Cell, _ block: Block, depth: UInt8? = nil) {
        guard Save.validCell(p), chunks[tile(p)] != nil else { return }
        guard save.edits.count < 200_000 || save.edits[p] != nil else { message = "World edit limit reached"; return }
        let wasWater = read(p) == .water
        if read(p) != block { save.lamps?[p] = nil; save.angles?[p] = nil }
        let level = block == .water ? depth : nil
        if let level {
            if save.water == nil { save.water = [:] }
            save.water?[p] = level
        } else { save.water?[p] = nil }
        save.edits[p] = block
        index[tile(p),default:[:]][p] = block
        for k in Set([p,p &+ Cell(1,0,0),p &- Cell(1,0,0),p &+ Cell(0,0,1),p &- Cell(0,0,1)].map(tile)) {
            if chunks[k] != nil || busy.contains(k) {
                chunks[k]?[p] = block
                chunks[k]?.setWater(p,level)
                revision[k,default:0] &+= 1
                let old = changedRegions[k] ?? (p,p)
                changedRegions[k] = (simd_min(old.0,p),simd_max(old.1,p))
                dirty.insert(k)
                ready.removeAll { $0.0 == k }
            }
        }
        if block == .water || wasWater || Self.neighbors.contains(where:{ read(p &+ $0) == .water }) {
            if block == .water || block == .air { enqueue(p) }
            for offset in Self.neighbors {
                let q = p &+ offset
                if save.water?[q] != nil || (block == .water && read(q) == .air) { enqueue(q) }
            }
        }
    }
    func interact(place: Bool) -> Block? {
        let player = save.player
        guard let t = selection, chunks[tile(t.hit)] != nil else { return nil }
        let b = place ? player.slots[player.slot] : read(t.hit)
        let p = place ? t.before : t.hit
        message = ""
        pose.interact = 1
        guard Save.validCell(p), chunks[tile(p)] != nil, save.edits.count<200000 || save.edits[p] != nil else { return nil }
        if var life = save.survival {
            if place && life.tool == .hoe && [.turf,.earth].contains(read(t.hit)) && t.before.y>t.hit.y {
                guard save.edits.count<200000 || save.edits[t.hit] != nil else { return nil }
                life.wear(); save.survival = life
                change(t.hit,.tilledSoil)
                return .tilledSoil
            }
            if place {
                guard (!player.overlaps(p) || !b.solid) && read(p) == .air else { return nil }
                if b == .seedling {
                    guard read(p &- Cell(0,1,0)) == .tilledSoil,life.crops.count<256 else {
                        message = "Till soil with a hoe before planting"; return nil
                    }
                    life.crops[p] = 0
                }
                guard life.use(b) else { message = "Gather or craft "+b.name; return nil }
            } else if let reason = life.mine(b,at:p) {
                message = reason; return nil
            }
            save.survival = life
        } else if place && (player.overlaps(p) || read(p) != .air) { return nil }
        change(p,place ? b : .air)
        return b
    }
    private static let down = Cell(0,-1,0)
    private static let sides = [Cell(1,0,0),Cell(-1,0,0),Cell(0,0,1),Cell(0,0,-1)]
    private static let neighbors = [down,Cell(0,1,0)]+sides
    private var queued: Set<Cell>
    private func enqueue(_ p: Cell) {
        guard Save.validCell(p), !queued.contains(p) else { return }
        guard save.flow.count < 4096 else { message = "Water update queue full"; return }
        queued.insert(p)
        save.flow.append(p)
    }
    private func flow() {
        let batch = Array(save.flow.prefix(64))
        save.flow.removeFirst(batch.count)
        queued.subtract(batch)
        for p in batch {
            guard simulated(p) else { enqueue(p); continue }
            let b = read(p)
            guard b == .air || b == .water else { continue }
            if b == .water && save.water?[p] == nil {
                // Sources never move. Wake the cells they could fill.
                for offset in Self.neighbors where offset.y <= 0 {
                    let q = p &+ offset
                    if chunks[tile(q)] == nil || read(q) == .air { enqueue(q) }
                }
                continue
            }
            var level: UInt8 = 0
            var missing = false
            if read(p &- Self.down) == .water { level = 8 }
            else {
                for offset in Self.sides {
                    let q = p &+ offset
                    if chunks[tile(q)] == nil { missing = true; continue }
                    guard read(q) == .water, read(q &+ Self.down).solid else { continue }
                    level = max(level,(save.water?[q] ?? 8)-1)
                }
            }
            if missing { enqueue(p) }
            let old = save.water?[p] ?? 0
            if level != old && (!missing || level>old) {
                change(p,level>0 ? .water : .air,depth:level>0 ? level : nil)
            }
        }
    }
    func update(_ dt: Float, _ input: Controls,lockPlayer: Bool = false) {
        guard chunks[tile(cell(save.player.position))] != nil else { return }
        var player = save.player
        let old = player.position
        let downward = -player.velocity
        if !lockPlayer { player.tick(dt,input,read) }
        save.player = player
        let wet = medium(at:player.position+V3(0,0.6,0)) == .water
        pose.tick(dt,player,from:old,wet:wet)
        animalTime += dt
        if animalTime >= 0.1 {
            animalTime -= 0.1
            var herd = save.fauna ?? Fauna()
            herd.tick(player.position,terrain:save.terrain,radius:Float(simulationChunks*16),read:read)
            save.fauna = herd
        }
        if save.survival != nil {
            let underwater = medium(at:player.eyes) == .water
            let impact: Float = player.grounded && medium(at:player.position) != .water ? downward : 0
            save.survival?.tick(dt,underwater:underwater,running:input.sprint && input.walk != .zero,impact:impact)
            if save.survival?.health == 0 { respawn() }
            cropTime += dt
            if cropTime>=1 { tend(cropTime); cropTime = 0 }
        }
        var climate = save.climate ?? Climate()
        let before = Int(climate.elapsed+12)
        climate.tick(dt,terrain:save.terrain,at:player.position)
        if climate.weather == .storm && climate.rain>0.1 && Int(climate.elapsed+12) != before && Int(climate.elapsed+12)%17 == 0 {
            thunder?()
        }
        if !climate.frozen { save.time = (save.time + dt).truncatingRemainder(dividingBy:900) }
        save.climate = climate
        if player.grounded {
            walk += simd_distance(player.position,old)
            if walk > 1.8 { walk = 0; stepped?(read(cell(player.position-V3(0,0.1,0)))) }
        }
        liquid += dt
        if liquid >= 0.16 { liquid -= 0.16; flow() }
    }
}
