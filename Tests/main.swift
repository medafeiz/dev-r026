import Foundation
import simd

var metrics = FrameMetrics()
for n in 1...400 { metrics.record(Double(n),bytes:1<<20,uploaded:n%2 == 0) }
precondition(metrics.summary.contains("n=300") && metrics.uploads == 200)
precondition(metrics.summary.contains("250.0/385.0/397.0"))
print("PASS bounded real-frame percentiles")

var config = Terrain()
config.seed = -1729
let key = Tile(-1,0)
let a = config.generate(key,edits:[:])
let b = config.generate(key,edits:[:])
let mesh = a.mesh()
precondition(!mesh.isEmpty && mesh == b.mesh() && mesh.count % 6 == 0)
let adjacent = config.generate(.zero,edits:[:])
for z: Int32 in 0...15 {
    for y: Int32 in 0...255 {
        let p = Cell(0,y,z)
        precondition(a[p] == adjacent[p])
    }
}
precondition(tile(Cell(-1,0,-17)) == Tile(-1,-2))
config.kind = .flat
let flat = config.generate(.zero,edits:[:])
precondition(flat.mesh().count == 16*6)
var state = Save("Check",config)
let p = Cell(0,57,5)
state.edits[p] = .lamp
let changed = config.generate(.zero,edits:state.edits)
precondition(changed[p] == .lamp && changed.mesh().count > flat.mesh().count)
var player = state.player
var pad = Controls()
pad.walk.y = 1
func floorBlock(_ c: Cell) -> Block { c.y <= 56 || c.z == 2 ? .basalt : .air }
for _ in 0..<90 { player.tick(1/60,pad,floorBlock) }
precondition(player.grounded && player.position.y == 57 && player.position.z > 3 && player.position.z < 3.6)
precondition(player.target(floorBlock)?.hit.z == 2)
pad.jump = true
player.tick(1/30,pad,floorBlock)
precondition(player.position.y > 57)
let archive = Archive(folder:FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
try archive.write(state)
try archive.write(state)
try Data([0]).write(to:archive.path(state.id))
precondition(archive.load(state.id)?.edits[p] == .lamp)
precondition(!Options.restore(Data([0])).rt)
var o = Options.restore(try JSONEncoder().encode(Options()))
precondition(o.bounces == 2 && o.giSPP == 1 && o.rt)
o.constrain(hardware:false,hot:false,memory:false)
precondition(!o.rt && !o.gi && !o.shadows)
config.kind = .observatory
let scene = config.generate(.zero,edits:[:])
precondition(scene[Cell(2,32,1)] == .water && scene[Cell(1,36,9)] == .lamp)
for count in [0,1,21,22,200,65536] {
    let bad = try? Pack(data:Data(repeating:255,count:count))
    precondition(bad == nil)
}
if CommandLine.arguments.count == 3 {
    let pack = try Pack(data:Data(contentsOf:URL(fileURLWithPath:CommandLine.arguments[1])))
    precondition(pack.images.count == 2 && pack.extent == 16)
    let bad = try? Pack(data:Data(contentsOf:URL(fileURLWithPath:CommandLine.arguments[2])))
    precondition(bad == nil)
}
var flatConfig = Terrain()
flatConfig.kind = .flat
let live = World(Save("Streaming",flatConfig))
func loadAroundPlayer(_ key: Tile) {
    let limit = Date().addingTimeInterval(20)
    while live.chunks[key] == nil && Date()<limit {
        live.stream(2)
        live.ready.removeAll()
        RunLoop.main.run(until:Date().addingTimeInterval(0.01))
    }
    precondition(live.chunks[key] != nil)
}
loadAroundPlayer(.zero)
live.change(Cell(0,57,4),.lamp)
live.change(Cell(1,61,4),.water)
live.save.flow = [Cell(1,61,4)]
for _ in 0..<12 { live.update(0.1,Controls()) }
precondition(live.read(Cell(1,57,4)) == .water)
live.save.player.position.x = 81
loadAroundPlayer(Tile(5,0))
precondition(live.chunks[.zero] == nil)
live.save.player.position.x = 0.5
loadAroundPlayer(.zero)
precondition(live.read(Cell(0,57,4)) == .lamp)
try archive.write(live.save)
let loaded = archive.load(live.save.id)!
precondition(loaded.edits[Cell(0,57,4)] == .lamp)
var malformed = Options()
malformed.specDiv = 0
let encoded = try JSONEncoder().encode(malformed)
precondition(!Options.restore(encoded).rt)
var hot = Options.profile(.ultra)
hot.constrain(hardware:true,hot:true,memory:false)
precondition(!hot.rt && hot.distance == 3 && hot.output == 720)
precondition(Quality.performance.scale*1080==540)
print("PASS streaming, boundary edit persistence, finite water, thermal limits and bad settings")
print("PASS pack parsing and rejection")
print("PASS terrain, apron, meshing, movement, collision, editing, recovery, options and scene")
