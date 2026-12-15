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
    init(_ title: String, _ config: Terrain) {
        name = String(title.prefix(48)); terrain = config
        let top = config.column(0,6).0
        player = Player(position: V3(0.5,Float(top+1),6.5))
    }
    var valid: Bool {
        let p = player.position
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
    var ready: [(Tile,[V4])] = []
    var message = ""
    var stepped: ((Block)->Void)?
    private var walk: Float = 0
    private var liquid: Float = 0
    private var index: [Tile:[Cell:Block]] = [:]
    private var changedRegions = [Tile:(Cell,Cell)]()
    private(set) var invalidation = V4.zero
    func meshUploaded(_ key: Tile?) {
        invalidation = .zero
        guard let key, let (a,b) = changedRegions.removeValue(forKey:key) else { return }
        let radius = 5+simd_distance(V3(a),V3(b))*0.5
        invalidation = V4((V3(a)+V3(b)+V3(repeating:1))*0.5,radius)
    }
    init(_ state: Save) {
        save = state
        for (p,b) in state.edits { index[tile(p),default:[:]][p] = b }
    }
    func read(_ p: Cell) -> Block {
        if p.y < 0 { return .basalt }
        if p.y > 255 { return .air }
        return chunks[tile(p)]?[p] ?? .basalt
    }
    func stream(_ range: Int) {
        let here = tile(cell(save.player.position))
        if radius != range || center != here {
            center = here; radius = range
            nearby = []
            let r = Int32(range)
            for x in -r...r {
                for z in -r...r where x*x+z*z <= r*r {
                    nearby.append(here &+ Tile(x,z))
                }
            }
            func distance(_ p: Tile) -> Int32 { let d = p &- here; return d.x*d.x+d.y*d.y }
            nearby.sort { distance($0) < distance($1) }
            let keep = Set(nearby)
            chunks = chunks.filter { keep.contains($0.key) }
            revision = revision.filter { keep.contains($0.key) || busy.contains($0.key) }
            dirty.formIntersection(keep)
            changedRegions = changedRegions.filter { keep.contains($0.key) }
            ready.removeAll { !keep.contains($0.0) }
        }
        guard ready.count < 3 else { return }
        for key in nearby {
            if busy.count >= 2 { break }
            guard !busy.contains(key), dirty.contains(key) || chunks[key] == nil else { continue }
            let terrain = save.terrain, serial = revision[key,default:0]
            var edits: [Cell:Block] = [:]
            for dx: Int32 in -1...1 {
                for dz: Int32 in -1...1 {
                    if let changes = index[key &+ Tile(dx,dz)] { edits.merge(changes) { a,_ in a } }
                }
            }
            let snapshot = edits, existing = chunks[key]
            busy.insert(key)
            workers.addOperation { [weak self] in
                let c = existing ?? terrain.generate(key,edits:snapshot)
                let mesh = c.mesh()
                DispatchQueue.main.async { [weak self] in
                    guard let self else { return }
                    self.busy.remove(key)
                    guard self.nearby.contains(key), self.revision[key,default:0] == serial else { return }
                    self.chunks[key] = c
                    self.dirty.remove(key)
                    self.ready.append((key,mesh))
                }
            }
        }
    }
    func change(_ p: Cell, _ block: Block) {
        guard Save.validCell(p), chunks[tile(p)] != nil else { return }
        guard save.edits.count < 200_000 || save.edits[p] != nil else { message = "World edit limit reached"; return }
        save.edits[p] = block
        index[tile(p),default:[:]][p] = block
        for k in Set([p,p &+ Cell(1,0,0),p &- Cell(1,0,0),p &+ Cell(0,0,1),p &- Cell(0,0,1)].map(tile)) {
            if chunks[k] != nil || busy.contains(k) {
                chunks[k]?[p] = block
                revision[k,default:0] &+= 1
                let old = changedRegions[k] ?? (p,p)
                changedRegions[k] = (simd_min(old.0,p),simd_max(old.1,p))
                dirty.insert(k)
                ready.removeAll { $0.0 == k }
            }
        }
    }
    func interact(place: Bool) -> Block? {
        let player = save.player
        guard let t = player.target(read), chunks[tile(t.hit)] != nil else { return nil }
        let b = place ? player.slots[player.slot] : read(t.hit)
        let p = place ? t.before : t.hit
        guard p.y >= 0 && p.y < 256, !place || (!player.overlaps(p) && read(p) == .air) else { return nil }
        change(p,place ? b : .air)
        if place && b == .water && save.flow.count < 4096 { save.flow.append(p) }
        if !place {
            for d in Self.adjacent where read(p &- d) == .water && save.flow.count < 4096 { save.flow.append(p &- d) }
        }
        return b
    }
    static let adjacent = [Cell(0,-1,0),Cell(1,0,0),Cell(-1,0,0),Cell(0,0,1),Cell(0,0,-1)]
    private func flow() {
        // Finite volumes drop vertically or spill over a ledge. No infinite sources.
        for _ in 0..<min(12,save.flow.count) {
            let p = save.flow.removeFirst()
            if chunks[tile(p)] == nil { save.flow.append(p); continue }
            guard read(p) == .water, save.edits.count < 199_999 else { continue }
            for d in Self.adjacent {
                let q = p &+ d
                if read(q) == .air && (d.y < 0 || read(q &+ Self.adjacent[0]) == .air) {
                    change(p,.air); change(q,.water); save.flow.append(q)
                    break
                }
            }
        }
    }
    func update(_ dt: Float, _ input: Controls) {
        guard chunks[tile(cell(save.player.position))] != nil else { return }
        var player = save.player
        let old = player.position
        player.tick(dt,input,read)
        save.player = player
        save.time = (save.time + dt).truncatingRemainder(dividingBy:900)
        if player.grounded {
            walk += simd_distance(player.position,old)
            if walk > 1.8 { walk = 0; stepped?(read(cell(player.position-V3(0,0.1,0)))) }
        }
        liquid += dt
        if liquid >= 0.18 { liquid = 0; flow() }
    }
}
