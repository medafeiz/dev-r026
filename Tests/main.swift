import Foundation
import simd
import Darwin

// CI pipes stdout through tee. Flush each checkpoint even on an optimized trap.
setbuf(stdout,nil)

do {
    let lo = RadianceGrid.origin
    let hi = lo &+ RadianceGrid.size
    var addresses = Set<Int>()
    for z in lo.z..<hi.z {
        for y in lo.y..<hi.y {
            for x in lo.x..<hi.x {
                for face in 0..<6 {
                    let address = RadianceGrid.index(Cell(x,y,z),face)!
                    precondition(addresses.insert(address).inserted)
                    precondition(RadianceGrid.direction(face) == .zero &- RadianceGrid.direction(face^1))
                }
            }
        }
    }
    precondition(addresses.count == RadianceGrid.slots && addresses.min() == 0 &&
                 addresses.max() == RadianceGrid.slots-1)
    precondition(RadianceGrid.index(lo &- Cell(1,0,0),0) == nil)
    precondition(RadianceGrid.index(hi,0) == nil && RadianceGrid.index(lo,6) == nil)
    let mib = 1 << 20
    let reserve = 128*mib
    for tier in RadianceGrid.tiersMiB {
        precondition(RadianceGrid.allocationLimit(tier:tier,available:5*1024*mib,reserve:reserve,
                                                  metal:0,workingSet:0) == tier*mib)
    }
    precondition(RadianceGrid.allocationLimit(tier:512,available:200*mib,reserve:reserve,
                                              metal:0,workingSet:0) == 0)
    precondition(RadianceGrid.allocationLimit(tier:512,available:900*mib,reserve:reserve,
                                              metal:400*mib,workingSet:600*UInt64(mib)) == 72*mib)
    precondition(RadianceGrid.affected(V4(0,35,0,1),transportReach:64))
    precondition(!RadianceGrid.affected(V4(1000,35,0,1),transportReach:64))
    precondition(!RadianceGrid.affected(.zero,transportReach:64))
    for rate in RadianceGrid.rates {
        if rate != 0 { precondition(RadianceGrid.updateBudget(rate:rate,pressure:0).hz == rate) }
        for pressure in 1...3 {
            let request = RadianceGrid.updateBudget(rate:rate,pressure:pressure)
            let previous = RadianceGrid.updateBudget(rate:rate,pressure:pressure-1)
            precondition(request.hz <= previous.hz && request.paths < previous.paths)
        }
    }
    precondition(!RadianceGrid.auditConverged(valid:384,slots:5580,sweeps:0))
    precondition(!RadianceGrid.auditConverged(valid:4184,slots:5580,sweeps:2))
    precondition(!RadianceGrid.auditConverged(valid:5580,slots:5580,sweeps:1))
    precondition(RadianceGrid.auditConverged(valid:4185,slots:5580,sweeps:2))
    let initial = CameraProbe.radiancePose(turnElapsed:0)
    let duration = CameraProbe.radianceTurnDuration
    for step in 1..<360 {
        let pose = CameraProbe.radiancePose(turnElapsed:duration*Double(step)/360)
        precondition(pose.position == initial.position && pose.pitch == initial.pitch)
        precondition(abs(pose.yaw-initial.yaw-Float(step)*Float.pi/180)<0.00001)
    }
    let returned = CameraProbe.radiancePose(turnElapsed:duration)
    precondition(returned.position == initial.position && returned.yaw == initial.yaw && returned.pitch == initial.pitch)
    print("PASS radiance face addresses, transport influence bounds, all memory tiers and update rates")
    print("PASS radiance convergence threshold and exact-pose 360-degree audit route")
}

precondition(Block.obsidian.rawValue == 19 && Block.beamLamp.rawValue == 52)
for b in Block.allCases {
    precondition(!b.packKey.isEmpty && !b.name.isEmpty && b.rgb <= 0xffffff)
}
var layers = Chunk(.zero)
layers[Cell(1,5,1)] = .iceGlass
layers[Cell(1,5,2)] = .crystal
precondition(layers.mesh().contains {
    (Int($0.w)>>3)&255 == Int(Block.crystal.rawValue) && Int($0.w)>>11 == Int(Block.iceGlass.rawValue)
})
print("PASS legacy IDs and extended optical material interface packing")
precondition(Block.swivelMirror.rawValue == 65 && Block.sensor.rawValue == 71)
for block in Block.allCases where block.shaped {
    let point = Cell(4,1,4)
    let geometry = OpticalShape(block,at:point,degrees:37)
    var fixture = Chunk(.zero)
    fixture[point] = block
    let faces = fixture.mesh(angles:[point:37])
    precondition(!faces.isEmpty && faces.count == geometry.facets.count*3)
    for v in faces {
        precondition(cell(V3(v.x,v.y,v.z)) == point && (Int(v.w)>>3)&255 == Int(block.rawValue))
        precondition(Int(v.w)&524288 != 0 && v.w < 16777216)
    }
    for facet in geometry.facets {
        precondition(abs(simd_length(facet.n)-1)<0.0001)
    }
}
print("PASS rotated optical geometry, unit normals and Float material packing")
func verifyLab() throws {
    let lab = Save.laboratory()
    let restored = try JSONDecoder().decode(Save.self,from:JSONEncoder().encode(lab))
    precondition(restored.valid && restored.terrain.kind == .laboratory && restored.angles == lab.angles)
    var optics = OpticalBench(restored.angles ?? [:])
    func read(_ p: Cell) -> Block { restored.edits[p] ?? .air }
    let lamps = restored.lamps!.map { ($0.key,$0.value) }
    let result = optics.scan(lamps,read:read)
    precondition(result.samples.count == 90)
    let mirror = Cell(-7,34,0)
    precondition(result.reading(mirror).x>0)
    let filtered = result.reading(Cell(-5,34,-3))
    precondition(filtered.x>0 && filtered.x>filtered.y*3 && filtered.z<filtered.y)
    precondition(result.samples.contains { $0.internalReflections>0 && $0.surfaces.contains(Cell(9,34,0)) })
    var straight = OpticalBench()
    let off = straight.scan(lamps,read:read)
    precondition(off.reading(mirror) == .zero)
    func probe(_ block: Block,_ x: Float,_ channel: Int) -> OpticalBench.PathSample {
        var query = OpticalBench()
        return query.trace(V3(x,0.5,2),V3(0,0,-1),channel:channel,power:1) { $0 == .zero ? block : .air }
    }
    let red = probe(.prism,0.5,0), blue = probe(.prism,0.5,2)
    precondition(red.surfaces.count == 2 && blue.surfaces.count == 2)
    precondition(abs(red.points.last!.x-blue.points.last!.x)>0.1)
    let converge = probe(.convexLens,0.68,1), diverge = probe(.concaveLens,0.68,1)
    precondition(converge.points.last!.x < 0.68 && diverge.points.last!.x > 0.68)
    let blocked = optics.scan(lamps) { $0 == Cell(-5,34,1) ? .basalt : read($0) }
    precondition(blocked.reading(Cell(-5,34,-3)) == .zero)
    print("PASS Optical Lab rotation, RGB sensor, obstruction, dispersion, lenses and fibre TIR")
}
try verifyLab()

// T15 is a settings round trip and policy check only. No simulated FPS.
do {
    var locked = Options.profile(.custom)
    locked.output = 1080; locked.scaling = .temporal; locked.quality = .ultra
    locked.fps = 30; locked.interpolate = true; locked.hdr = true
    locked.distance = 4; locked.simulationChunks = 4; locked.rayChunks = 4; locked.horizonChunks = 8
    locked.rt = true; locked.path = false; locked.gi = true; locked.bounces = 2
    locked.giSPP = 1; locked.peripheralGI = true; locked.giDiv = 4; locked.giRange = 5
    locked.intensity = 3; locked.history = 0
    locked.reflections = true; locked.specBounces = 1; locked.specSPP = 0.25
    locked.specDiv = 1; locked.specRange = 12
    locked.transmission = true; locked.interfaces = 3; locked.caustics = 0
    locked.shadowStrength = 1; locked.shadows = true; locked.shadowSPP = 1
    locked.shadowRange = 64; locked.sunSize = 5; locked.colored = true
    let restored = Options.restore(try JSONEncoder().encode(locked))
    var scheduler = RenderPolicy()
    let plan = scheduler.plan(restored,hardware:true,interpolation:true,display:120,
                              heat:.nominal,pressure:false,now:0)
    precondition(plan.options == locked && plan.options.usesPeripheralGI)
    precondition(!locked.dynamic && !locked.adaptive && locked.clouds == 2)
    precondition(restored.giRefresh == nil && restored.giPeriod == 1)
    for period in [1,2,4] {
        var candidate = locked
        candidate.giRefresh = period
        let saved = Options.restore(try JSONEncoder().encode(candidate))
        precondition(saved == candidate && saved.giPeriod == period && saved.giSPP == 1)
        candidate.history = 1
        precondition(candidate.giPeriod == 1)
        candidate.history = 12
        candidate.path = true
        precondition(candidate.giPeriod == 1)
    }
    print("PASS T04 stable GI refresh rates, legacy options and history exclusions")
    precondition(plan.cap == 30 && plan.presentationRate == 60)
    precondition(restored.detail.simulation == 4 && restored.detail.full == 4)
    precondition(restored.detail.ray == 4 && restored.detail.horizon == 8)
    print("PASS T15 locked hybrid settings round trip and nominal scheduling")
}

var metrics = FrameMetrics()
for n in 1...400 { metrics.record(Double(n),bytes:1<<20,uploaded:n%2 == 0) }
precondition(metrics.summary.contains("n=300") && metrics.uploads == 200)
precondition(metrics.summary.contains("250.0/385.0/397.0"))
metrics.presented(10,generated:false)
metrics.presented(10.015,generated:true)
metrics.presented(0,generated:true)
metrics.presented(10.010,generated:false)
metrics.presented(10.050,generated:false)
metrics.unavailable()
precondition(metrics.displaySummary.contains("n=2 p50/95/99 15.0/35.0/35.0"))
precondition(metrics.displaySummary.contains("dropped 1 incl. 1 FG · late callbacks 1 · unavailable 1"))
precondition(metrics.summary.contains("250.0/385.0/397.0"))
print("PASS T07 independent presentation timestamps, dropped and late callbacks")
metrics.timing(2,3); metrics.timing(2,5); metrics.timing(2,.nan); metrics.timing(5,10)
metrics.heat(100,true); metrics.heat(100,false)
metrics.gpuWindow(start:1,end:2)
metrics.gpuWindow(start:1.5,end:1.9)
metrics.gpuWindow(start:2.004,end:3)
precondition(metrics.timings.contains("GPU gap incl zeros 2.00"))
precondition(metrics.timings.contains("FG 4.00") && metrics.timings.contains("scale n/a"))
precondition(abs(metrics.heatSeconds-0.1)<0.0001)
print("PASS bounded real-frame percentiles")
let initialProbe = CameraProbe.pose(0)
var keyboard = Controls(), touch = Controls()
keyboard.jump = true
touch.crouch = true
keyboard.walk = SIMD2(0,1); touch.walk = SIMD2(1,0)
let combo = touch.consume().combined(with:keyboard.consume())
precondition(combo.jumpPressed && combo.crouchPressed && abs(simd_length(combo.walk)-1)<0.001)
let heldCombo = touch.consume().combined(with:keyboard.consume())
precondition(heldCombo.jump && heldCombo.crouch && !heldCombo.jumpPressed && !heldCombo.crouchPressed)
keyboard.cancel(\.jump)
precondition(!keyboard.jump && touch.crouch)
keyboard.jump = true; keyboard.jump = false
precondition(touch.consume().combined(with:keyboard.consume()).jumpPressed && !keyboard.jumpPressed)
print("PASS T02 mixed input, latched tap and independent releases")
var route = ProbeClock()
route.advance(0,ready:false,view:0)
precondition(route.seconds == nil)
route.advance(4,ready:true,view:0)
precondition(route.projected(8,view:0)==4 && route.seconds==0)
route.advance(59,ready:true,view:0)
precondition(route.projected(90,view:1)==55)
route.advance(90,ready:true,view:1)
precondition(route.seconds==55 && route.phase.contains("Stationary"))
route.advance(95,ready:true,view:1)
precondition(route.seconds==60 && route.phase.contains("Moving"))
print("PASS T15 warmup, pause exclusion and motion boundary")
do {
    let coast = CameraProbe.field()
    precondition(coast.valid && coast.fauna?.animals.count == 5 && coast.terrain.seed==170450)
    for animal in coast.fauna?.animals ?? [] {
        let foot = cell(animal.position)
        precondition(coast.edits[foot] == .air && coast.edits[foot &- Cell(0,1,0)] == .turf)
    }
    var chunks = [Tile:Chunk]()
    var previous = coast.player
    var water = false, trees = false
    for frame in 0...900 {
        let p = CameraProbe.fieldPose(60+Double(frame)/30)
        let tileKey = tile(cell(p.eyes))
        if chunks[tileKey] == nil { chunks[tileKey] = coast.terrain.generate(tileKey,edits:coast.edits) }
        let chunk = chunks[tileKey]!
        let eye = cell(p.eyes)
        precondition(chunk[eye] == .air && simd_distance(previous.position,p.position)<0.51)
        if chunk[Cell(eye.x,58,eye.z)] == .water { water = true }
        if !trees {
            for y: Int32 in 60...80 where chunk[Cell(eye.x,y,eye.z)] == .leaves { trees = true }
        }
        previous = p
    }
    precondition(previous.position == coast.player.position && chunks.count>16 && water && trees)
    print("PASS T15 coastal route, clearing, fauna, forest and water across",chunks.count,"tiles")
}
precondition(initialProbe.position == CameraProbe.pose(60).position)
precondition(initialProbe.position != CameraProbe.pose(67).position)
let chamber = CameraProbe.diffuseRoom()
precondition(chamber.valid && chamber.edits.values.filter { $0.emits }.count==4)
let receiverCell = cell(CameraProbe.receiver-V3(0,0,0.01))
precondition(chamber.edits[receiverCell] == .chalk)
let axial = chamber.player.target { chamber.edits[$0] ?? .air }
precondition(axial?.hit == receiverCell)
for (point,material) in chamber.edits where material.emits {
    precondition(Float(point.z+1)<CameraProbe.receiver.z)
    let via = V3(1,34.5,3.99)
    let direction = V3(point)+V3(repeating:0.5)-via
    let atOpening = via+direction*((-4-via.z)/direction.z)
    precondition(chamber.edits[cell(atOpening-V3(0,0,0.02))] == .air)
}
var temporal = TemporalVariance()
for d: Double in [1,2,3,.nan,-1] { temporal.add(d) }
precondition(temporal.count==3 && temporal.rejected==2 && temporal.mean==2 && temporal.variance==1)
print("PASS T04 baffled receiver, return-wall visibility and temporal variance arithmetic")
precondition(CameraProbe.pose(67).position == CameraProbe.pose(97).position)

var config = Terrain()
var climate = Climate()
climate.lunarDay = 0
let alignment = Celestial(225,climate)
precondition(alignment.solarCover>0.99 && alignment.sunlight<0.05)
climate.lunarDay = 12
let totality = Celestial(675,climate)
precondition(totality.lunarCover>0.99 && totality.illuminated>0.99)
climate.lunarDay = 4
precondition(Celestial(675,climate).moonlight > totality.moonlight)
climate.frozen = true; climate.weather = .storm; climate.local = false
for _ in 0..<600 { climate.tick(1/60,terrain:config,at:.zero) }
precondition(climate.lunarDay == 4 && climate.wetness>0.9 && climate.rain>0.9 && climate.elapsed>9)
climate.weather = .clear
for _ in 0..<900 { climate.tick(1/60,terrain:config,at:.zero) }
precondition(climate.rain<0.01 && climate.wetness<1)
print("PASS celestial alignment, eclipse light levels and independent wet weather clock")
config.seed = -1729
var originalTerrain = config
originalTerrain.generation = nil
let legacyTerrainData = try JSONEncoder().encode(originalTerrain)
let decodedTerrain = try JSONDecoder().decode(Terrain.self,from:legacyTerrainData)
precondition(decodedTerrain.generation == nil)
var foundRain = false, foundCrystal = false
for x: Int32 in -16...16 {
    for z: Int32 in -16...16 {
        let surface = Cell(x*23,80,z*23)
        let cave = Cell(x*23,25,z*23)
        if config.habitat(surface) == .rainforest { foundRain = true }
        if config.habitat(cave) == .crystalCaves { foundCrystal = true }
        precondition(decodedTerrain.habitat(surface) != .rainforest && decodedTerrain.habitat(cave) != .crystalCaves)
    }
}
precondition(foundRain && foundCrystal)
print("PASS new biome distribution and legacy terrain marker")
let key = Tile(-1,0)
let a = config.generate(key,edits:[:])
let b = config.generate(key,edits:[:])
let mesh = a.mesh()
precondition(!mesh.isEmpty && mesh == b.mesh() && mesh.count % 6 == 0)
func verifyQuads(_ v: [V4]) -> Float {
    var area: Float = 0
    for i in stride(from:0,to:v.count,by:6) {
        let q = v[i], r = v[i+1], s = v[i+2], t = v[i+5]
        precondition(q == v[i+3] && s == v[i+4])
        precondition(s-q == (r-q)+(t-q))
        precondition(simd_dot(r-q,t-q)==0 && simd_length(r-q)>0 && simd_length(t-q)>0)
        area += simd_length(r-q)*simd_length(t-q)
    }
    return area
}
precondition(verifyQuads(mesh)>0)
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
precondition(flat.mesh().count == 6)
precondition(verifyQuads(flat.mesh())==256)
var box = Chunk(.zero)
for x: Int32 in 1...4 {
    for z: Int32 in 1...5 {
        for y: Int32 in 8...10 { box[Cell(x,y,z)] = .basalt }
    }
}
precondition(box.mesh().count == 36)
precondition(verifyQuads(box.mesh())==94)
for v in box.mesh() {
    precondition((1...5).contains(v.x) && (8...11).contains(v.y) && (1...6).contains(v.z))
}
box[Cell(2,10,2)] = .turf
precondition(box.mesh().count > 36)
precondition(verifyQuads(box.mesh())==94)
print("PASS shared quad diagonals, perpendicular edges, bounds and surface area")
func verifyHorizon() {
    var options = Options()
    precondition(!options.usesPeripheralGI)
    options.peripheralGI = true
    precondition(options.usesPeripheralGI)
    options.giSPP = 0.25
    precondition(!options.usesPeripheralGI && options.bounces==2)
    options.giSPP = 1; options.gi = false
    precondition(!options.usesPeripheralGI)
    options.distance = 3
    options.simulationChunks = 2; options.rayChunks = 6; options.horizonChunks = 10
    let ranges = options.detail
    precondition(ranges.simulation==2 && ranges.ray==6 && ranges.horizon==10)
    let request = HorizonRequest(center:.zero,detail:ranges,epoch:1,detailed:[.zero])
    precondition(request.spacing(.zero,previous:nil)==nil)
    precondition(request.spacing(Tile(5,0),previous:2)==2 && request.spacing(Tile(5,0),previous:4)==4)
    precondition(request.spacing(Tile(10,0),previous:nil)==8)
    precondition(request.spacing(Tile(11,0),previous:nil)==nil)
    precondition(request.spacing(Tile(120000,-120000),previous:nil)==nil)
    var terrain = Terrain()
    terrain.kind = .flat; terrain.seed = 1
    let cache = HorizonCache()
    let far = cache.build(request,terrain:terrain,edits:[:])
    precondition(far.tiles==316 && far.traced.count==112*6 && far.distant.count==204*6)
    precondition(verifyQuads(far.traced)==112*256 && verifyQuads(far.distant)==204*256)
    let at = Cell(-63,80,2)
    let edited = cache.build(request,terrain:terrain,edits:[tile(at):[at:.bark]])
    precondition(edited.traced.contains { $0.y==81 && ((Int($0.w)>>3)&255)==Int(Block.bark.rawValue) })
    let again = cache.build(request,terrain:terrain,edits:[:])
    precondition(again.traced==far.traced && again.distant==far.distant)
    terrain.kind = .islands
    let coarse = HorizonCache.surface(Tile(-13,9),terrain:terrain,spacing:4,edits:[:])
    precondition(verifyQuads(coarse)>256 && coarse.contains { $0.y==0 })
    options.horizonChunks = 2; options.rayChunks = 2; options.simulationChunks = 12
    precondition(options.detail.horizon==3 && options.detail.ray==3 && options.detail.simulation==3)
    print("PASS separate LOD rings, hysteresis, area coverage, skirts and proxy edit invalidation")
}
verifyHorizon()
print("PASS two-axis meshing: flat 6 vertices, rectangular solid 36, material boundary preserved")
for plant in [Block.flower,.grass,.leaves] {
    var cut = Chunk(.zero)
    cut[Cell(1,20,1)] = plant
    precondition(cut.mesh().count == (plant.plant ? 12 : 36))
    let values = (0..<256).map { plant.coverage($0%16,$0/16) }
    precondition(values.contains(255) && values.contains(0))
    cut[Cell(1,19,1)] = .earth
    precondition(cut.mesh().contains { Int($0.w) == Int(Block.earth.rawValue)*8+2 })
}
print("PASS foliage geometry, surface behind cutouts and original alpha masks")
// Raster layer tags reserve the high bit of the adjacent-medium field.
precondition(Block.allCases.allSatisfy { !$0.medium || $0.rawValue<128 })
print("PASS T04 adjacent medium IDs fit seven raster bits")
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
do {
    let center = Reticle(Widget.crosshair.initial,width:852,height:393,fov:85)
    precondition(center.offset == .zero)
    let right = Reticle(Placement(x:0.75,y:0.5),width:800,height:400,fov:90)
    let above = Reticle(Placement(x:0.5,y:0.25),width:800,height:400,fov:90)
    precondition(abs(right.offset.x-0.5)<0.0001 && abs(above.offset.y-0.25)<0.0001)
    let corner = Reticle(Placement(x:1,y:0,scale:1.5),width:800,height:400,fov:90)
    precondition(corner.center == SIMD2<Float>(791,9))
    var viewer = Player(position:V3(0.5,57,0.5))
    viewer.pitch = 0
    func wall(_ p: Cell) -> Block { p.z == -4 ? .basalt : .air }
    precondition(viewer.target(wall)?.hit == Cell(0,58,-4))
    precondition(viewer.target(wall,offset:right.offset)?.hit == Cell(2,58,-4))
    precondition(viewer.target(wall,offset:above.offset)?.hit == Cell(0,59,-4))
    viewer.third = true
    precondition(viewer.target(wall,offset:right.offset)?.hit == Cell(4,58,-4))
    func blocked(_ p: Cell) -> Block { p == Cell(1,58,-1) ? .basalt : wall(p) }
    precondition(viewer.target(blocked,offset:right.offset) == nil)
    precondition(viewer.target({ $0.z == -8 ? .basalt : .air },offset:right.offset) == nil)
    print("PASS T02 T13 crosshair rays, third person visibility and reach")
}
pad.jump = true
player.tick(1/30,pad,floorBlock)
precondition(player.position.y > 57)
var taps = Controls()
taps.jump = true; taps.jump = false
taps.turn.x = 1; taps.walk.y = 1
let pulse = taps.consume()
precondition(pulse.jumpPressed && !pulse.jump && pulse.turn.x == 1 && pulse.walk.y == 1)
precondition(!taps.consume().jumpPressed && taps.turn == .zero && taps.walk.y == 1)
var quick = state.player
quick.grounded = true
quick.tick(1/60,pulse,floorBlock)
precondition(quick.position.y > 57)
for _ in 0..<90 { quick.tick(1/60,taps.consume(),floorBlock) }
precondition(quick.grounded)
taps.crouch = true; taps.jump = true; taps.cancel(\.jump)
let held = taps.consume()
precondition(!held.jumpPressed && !held.jump && held.crouch)
quick.flying = true
quick.position.y = 65
quick.tick(1/60,taps.consume(),floorBlock)
precondition(quick.position.y < 65)
taps.cancel(\.crouch)
precondition(!taps.consume().crouch)
for hz in [20,30,40,60,90,120] {
    var clock = TickClock(), steps = 0
    for i in 0...hz { steps += clock.count(at:Double(i)/Double(hz)) }
    precondition(steps == 60 && clock.count(at:50) == 6)
}
print("PASS quick jump, independent holds, flight, cancellation and fixed ticks")
let archive = Archive(folder:FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
try archive.write(state)
try archive.write(state)
try Data([0]).write(to:archive.path(state.id))
precondition(archive.load(state.id)?.edits[p] == .lamp)
var legacyWorld = Save("Old world",config)
legacyWorld.version = 1
legacyWorld.edits[Cell(0,12,0)] = .mirror
try archive.write(legacyWorld)
let upgraded = archive.load(legacyWorld.id)!
precondition(upgraded.version == Save.currentVersion && upgraded.edits == legacyWorld.edits)
try archive.write(upgraded)
let preserved = archive.folder.appendingPathComponent("Recovery/\(legacyWorld.id)-v1.world")
precondition(archive.read(preserved)?.version == 1)
let clone = try archive.copyWorld(upgraded)
precondition(clone != upgraded.id)
let preservedClone = try Data(contentsOf:archive.path(clone))
let unwritable = Archive(folder:archive.path(clone))
do {
    try unwritable.write(upgraded)
    preconditionFailure("A regular file cannot be used as an archive directory")
} catch {
    let after = try Data(contentsOf:archive.path(clone))
    precondition(after==preservedClone && archive.load(clone)?.id == clone)
}
print("PASS T10 unwritable destination preserves existing world")
try archive.rename(clone,to:"  Second  ")
precondition(archive.load(clone)?.name == "Second")
let retired = try archive.retire(clone)
precondition(archive.load(clone) == nil && archive.load(upgraded.id)?.name == legacyWorld.name)
precondition(archive.read(retired.appendingPathComponent(clone.uuidString+".world"))?.name == "Second")
precondition(archive.read(retired.appendingPathComponent(clone.uuidString+".world.bak"))?.id == clone)
print("PASS save migration, recovery, duplicate, rename and isolated soft delete")
var peaceful = Save("Peaceful",config,survival:true)
var life = peaceful.survival!
precondition(life.mine(.basalt,at:p) != nil)
precondition(life.make(.boards,at:false) && life.make(.pick,at:false))
for _ in 0..<6 { precondition(life.mine(.basalt,at:p) == nil) }
precondition(life.durability[.pick] == 54 && life.make(.furnace,at:false))
life.add(.coalOre); life.add(.ironOre)
precondition(!life.make(.metal,at:false) && life.make(.metal,at:true))
life.add(.wheat,2)
precondition(life.make(.boards,at:false) && life.make(.bread,at:true))
peaceful.edits[p] = .chest
life.transfer(.polishedSteel,at:p,deposit:true)
precondition(life.mine(.chest,at:p) != nil && life.chests[p]?[.polishedSteel] == 1)
life.transfer(.polishedSteel,at:p,deposit:false)
precondition(life.bag[.polishedSteel] == 1)
life.tick(1,underwater:false,running:true,impact:19)
precondition(life.health<16)
for _ in 0..<15 { life.tick(1,underwater:true,running:false,impact:0) }
precondition(life.air==0 && life.health<10)
life.hunger = 5
life.eat()
precondition(life.hunger==12)
peaceful.survival = life
try archive.write(peaceful)
precondition(archive.load(peaceful.id)?.survival?.tool == .pick)
print("PASS gathering, durability, crafting, furnace, hunger, fall, drowning and chest persistence")
var herd = Fauna()
let mother = Animal(kind:.tapir,position:V3(2,57,3),yaw:1)
let mate = Animal(kind:.tapir,position:V3(3,57,3),yaw:2)
herd.animals = [mother,mate]
life.add(.wheat,2)
precondition(herd.breed(near:V3(1,57,4),life:&life))
precondition(herd.animals.count==3 && herd.animals[2].raised && !herd.breed(near:mother.position,life:&life))
precondition(herd.animals[2].trackingID != mother.trackingID)
var oldPose = ActorMesh(), newPose = ActorMesh()
oldPose.animal(mother,time:1,detailed:true)
oldPose.animal(mate,time:1,detailed:true)
newPose.animal(mate,time:2,detailed:false)
newPose.animal(mother,time:2,detailed:true)
let matchedPose = newPose.ranges.matching(oldPose.ranges)
precondition(matchedPose.count==1 && matchedPose[0].current.lowerBound>0 && matchedPose[0].old.lowerBound==0)
var priorHerd = herd
priorHerd.animals[1].trackingID = mother.trackingID
priorHerd.animals[2].trackingID = nil
priorHerd.restoreIdentities()
precondition(Set(priorHerd.animals.compactMap(\.trackingID)).count==3)
print("PASS moving actor identity migration, reordered ranges and topology rejection")
peaceful.fauna = herd
try archive.write(peaceful)
precondition(archive.load(peaceful.id)?.fauna?.animals.last?.juvenile == 120)
for _ in 0..<500 { herd.tick(V3(1,57,4),terrain:config,read:floorBlock) }
precondition(herd.valid && herd.animals.count<=Fauna.capacity)
for species in Species.allCases {
    var model = ActorMesh()
    model.animal(Animal(kind:species,position:V3(0,57,0),yaw:0),time:1,detailed:true)
    precondition(!model.vertices.isEmpty && model.vertices.count%6==0)
    precondition(model.vertices.allSatisfy { (Int($0.w)&524288) != 0 && $0.y.isFinite })
}
var pose = AvatarPose(), idle = ActorMesh(), activeModel = ActorMesh()
idle.explorer(player,pose,time:0)
pose.tick(1/30,player,from:player.position-V3(0.2,0,0),wet:false)
activeModel.explorer(player,pose,time:0)
precondition(idle.vertices != activeModel.vertices)
print("PASS fauna bounds, breeding, model geometry, persistence and joint motion")
precondition(!Options.restore(Data([0])).rt)
var o = Options.restore(try JSONEncoder().encode(Options()))
precondition(o.bounces == 2 && o.giSPP == 1 && o.rt)
o.constrain(hardware:false)
precondition(!o.rt && !o.gi && !o.shadows)
config.kind = .observatory
let scene = config.generate(.zero,edits:[:])
precondition(scene[Cell(2,32,1)] == .water && scene[Cell(1,36,9)] == .lamp)
for count in [0,1,21,22,200,65536] {
    let bad = try? Pack(data:Data(repeating:255,count:count))
    precondition(bad == nil)
}
if CommandLine.arguments.count == 3 {
    func verifyPack(_ ok: Bool,_ name: String = "",line: Int = #line) {
        if !ok {
            print("FAIL T09 Tests/main.swift line \(line)",name)
            exit(1)
        }
    }
    let pack = try Pack(data:Data(contentsOf:URL(fileURLWithPath:CommandLine.arguments[1])))
    verifyPack(pack.images.count == 2 && pack.extent == 16)
    let bad = try? Pack(data:Data(contentsOf:URL(fileURLWithPath:CommandLine.arguments[2])))
    verifyPack(bad == nil)
    let folder = URL(fileURLWithPath:CommandLine.arguments[1]).deletingLastPathComponent()
    func fixture(_ name: String) throws -> Data { try Data(contentsOf:folder.appendingPathComponent(name+".mcpack")) }
    let large = try fixture("layered")
    let normals = try Pack(data:large)
    let stone = Int(Block.basalt.rawValue)*4
    verifyPack(normals.selected=="normalmaps" && normals.layers==["heightmaps","normalmaps"])
    verifyPack(normals.images[stone]?.frames==2 && normals.images[stone]?.at(0,0,2)==[220,30,10,255])
    verifyPack(normals.images[stone]?.at(0,0,2,frame:1)==[5,210,60,255])
    verifyPack(normals.images[stone+1]?.pixels==[32,48,64,255] && normals.report.contains("subsurface"))
    let atlas = AtlasPlan(normals)
    let first = atlas.slices(0), second = atlas.slices(2)
    let grass = Int(Block.turf.rawValue)*6, log = Int(Block.bark.rawValue)*6
    verifyPack(atlas.animated && first.count == Block.allCases.count*6)
    verifyPack(first[grass] != first[grass+2] && first[grass+3] == first[Int(Block.earth.rawValue)*6])
    verifyPack(first[log] != first[log+2] && first[log+2] == first[log+3])
    verifyPack(first[Int(Block.basalt.rawValue)*6]+3 == second[Int(Block.basalt.rawValue)*6])
    verifyPack(first == atlas.slices(1) && first == atlas.slices(4))
    print("PASS T09 strip frame wrap and face remapping")
    let scheduled = try Pack(data:fixture("flipbook"))
    let timed = AtlasPlan(scheduled)
    let stoneFace = Int(Block.basalt.rawValue)*6
    let waterFace = Int(Block.water.rawValue)*6
    print("T09 synthetic flipbook",scheduled.report,"RGB",scheduled.images[stone]?.at(0,0,16) ?? [],
          "MER",scheduled.images[stone+1]?.at(0,0,16) ?? [],"slices",[0,2,3,6,9].map { timed.slices($0)[waterFace] })
    verifyPack(scheduled.images[stone]?.at(0,0,16) == [123,34,91,255])
    verifyPack(scheduled.images[stone+1]?.at(0,0,16) == [7,89,176,0])
    verifyPack(scheduled.images[stone+1]?.at(15,13,16) == [7,89,176,0])
    verifyPack(scheduled.images[stone+1]?.at(0,9,16) == [7,89,176,0])
    verifyPack(timed.slices(0)[waterFace] == timed.slices(2)[waterFace])
    verifyPack(timed.slices(0)[waterFace] == timed.slices(3)[waterFace]+3)
    verifyPack(timed.slices(6)[waterFace] == timed.slices(3)[waterFace])
    verifyPack(timed.slices(9) == timed.slices(0) && timed.slices(9)[stoneFace] == timed.slices(2)[stoneFace])
    verifyPack(scheduled.report.contains("blending unsupported"))
    verifyPack(scheduled.report.contains("Missing flipbook for stone"))
    print("PASS object path, extension mapping, ordered flipbook and explicit duration")
    let heights = try Pack(data:large,layer:"heightmaps")
    verifyPack(heights.images[stone]?.width==16 && heights.images[stone+3]?.pixels.first==177)
    let stored = try Pack(data:fixture("stored"))
    verifyPack(stored.images.count==1)
    for name in ["ratio","crc","link","duplicate","escape"] {
        let bytes = try fixture(name)
        verifyPack((try? Pack(data:bytes)) == nil,name)
    }
    print("PASS ZIP 8790 entries, comments, overlays, TGA RLE strip, constants, stored/Deflate and archive rejection")
}
var flatConfig = Terrain()
flatConfig.kind = .flat
func verifyUploadBoundary() {
    let map = World(Save("Handoff",flatConfig))
    func drain(except held: Tile) {
        let limit = Date().addingTimeInterval(20)
        while map.chunks.count<13 && Date()<limit {
            map.stream(2)
            RunLoop.main.run(until:Date().addingTimeInterval(0.01))
            for (key,_) in map.ready where key != held { map.meshUploaded(key) }
            map.ready.removeAll { $0.0 != held }
        }
        precondition(map.chunks.count==13 && map.ready.count==1 && map.ready.first?.0==held)
        map.meshUploaded(nil)
        map.meshUploaded(Tile(80,80))
        precondition(!map.detailResident)
        map.meshUploaded(map.ready.removeFirst().0)
        precondition(map.detailResident)
    }
    precondition(!map.detailResident)
    drain(except:Tile(2,0))
    map.save.player.position.x += 16
    map.stream(2)
    precondition(!map.detailResident)
    drain(except:Tile(3,0))
    map.change(Cell(17,60,4),.lamp)
    precondition(map.detailResident)
    print("PASS T11/T15 terrain residency waits for last upload across a tile boundary and retains edited meshes")
}
verifyUploadBoundary()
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
let farm = Cell(7,57,7)
live.save.survival = Survival()
live.change(farm &- Cell(0,1,0),.tilledSoil)
live.change(farm,.seedling)
live.save.survival?.crops[farm] = 0
live.tend(60)
precondition(live.read(farm) == .wheat && live.save.survival?.crops[farm] == nil)
let bedPos = Cell(0,58,4)
live.change(bedPos,.bed)
live.save.time = 675
live.sleep()
precondition(live.save.time == 8 && live.save.survival?.health == 20)
live.change(bedPos,.air)
live.save.survival = nil
live.meshUploaded(.zero)
live.lightingSubmitted()
print("PASS wheat growth and bed interaction")
let fixturePos = Cell(5,61,6)
live.change(fixturePos,.spotLamp)
var spot = LampSettings(.spotLamp)
spot.pitch = -90; spot.color = V3(1,0,0); spot.cone = 30
precondition(spot.valid && simd_distance(spot.axis,V3(0,-1,0)) < 0.0001)
live.tune(fixturePos,spot)
precondition(live.invalidation == V4(5.5,61.5,6.5,5))
precondition(live.diffuseInvalidation(range:5).w == 63)
live.meshUploaded(.zero)
live.refreshLights()
precondition(MemoryLayout<SceneEmitter>.stride == 48 && live.lights.count == 1)
precondition(live.lights[0].color.y == 0 && live.lights[0].direction.w > 0.96)
let neighbor = fixturePos &+ Cell(1,0,0)
let priorBlock = live.read(neighbor)
live.lightingSubmitted()
live.change(neighbor,.basalt)
live.meshUploaded(.zero)
live.refreshLights()
precondition(live.lights[0].faceMask & 1 == 0)
precondition(live.diffuseInvalidation(range:5).w >= 63)
live.change(neighbor,.glass)
live.meshUploaded(.zero)
live.refreshLights()
precondition(live.lights[0].faceMask & 1 == 1)
live.change(neighbor,priorBlock)
print("PASS T04 emitter exposure refresh under opaque and transmitting neighbors")
live.lightingSubmitted()
try archive.write(live.save)
precondition(archive.load(live.save.id)?.lamps?[fixturePos] == spot)
live.change(fixturePos,.air)
live.meshUploaded(.zero)
live.refreshLights()
precondition(live.lights.isEmpty && live.save.lamps?[fixturePos] == nil)
precondition(live.diffuseInvalidation(range:5).w >= 63)
print("PASS adjustable spotlight direction, color, packing, save and removal")
do {
    var nearest = NearbyLights(.zero)
    for x in (-200...200).reversed() { nearest.consider(Cell(Int32(x),0,0)) }
    func source(_ p: Cell) -> SceneEmitter {
        let block: Block = p.x == 0 ? .rgbLamp : .whiteLamp
        var lamp = LampSettings(block)
        if p.x == 0 { lamp.power = 0 }
        return SceneEmitter(p,block,lamp)
    }
    let lights = nearest.ordered(previous:[],source:source)
    let xs = lights.map { Int(floor($0.center.x)) }
    precondition(xs.count == 32 && Set(xs) == Set(-16...15))
    precondition(Array(xs.prefix(4)) == [-1,1,-2,2] && xs.last == 0)
    let stable = nearest.ordered(previous:[source(Cell(1,0,0))],source:source)
    precondition(stable.first?.center.x == 1.5)
    var photo = NearbyLights(Cell(24,0,0))
    for x: Int32 in 0...60 { photo.consider(Cell(x,0,0)) }
    precondition(photo.ordered(previous:lights,source:source).first?.center.x == 24.5)
    print("PASS T04 bounded lamp selection, camera movement, dark sources and stable ties")
}
let bench = Cell(9,59,10)
live.change(bench,.swivelMirror)
live.rotate(bench,45)
live.rotate(bench,.nan)
try archive.write(live.save)
precondition(archive.load(live.save.id)?.angles?[bench] == 45)
live.change(bench,.air)
live.meshUploaded(.zero)
precondition(live.save.angles?[bench] == nil)
print("PASS mirror rotation save, invalid angle rejection and edit cleanup")
live.lightingSubmitted()
live.change(Cell(0,57,4),.lamp)
live.meshUploaded(.zero)
precondition(live.invalidation == V4(0.5,57.5,4.5,5))
precondition(live.diffuseInvalidation(range:5).w == 63)
live.meshUploaded(nil)
live.meshUploaded(.zero)
precondition(live.invalidation == V4(0.5,57.5,4.5,5))
live.change(Cell(2,57,4),.lamp)
live.meshUploaded(.zero)
precondition(live.invalidation == V4(1.5,57.5,4.5,6))
live.lightingSubmitted()
precondition(live.invalidation == .zero)
precondition(live.diffuseInvalidation(range:5) == .zero)
live.change(Cell(2,57,4),.air)
print("PASS T04 lighting edits survive acceleration-only frames until scene submission")
live.change(Cell(1,61,4),.water)
for _ in 0..<12 { live.update(0.1,Controls()) }
precondition(live.read(Cell(1,57,4)) == .water)
precondition(live.read(Cell(1,61,4)) == .water && live.save.water?[Cell(1,61,4)] == nil)
loadAroundPlayer(Tile(1,0))
let source = Cell(15,57,8), across = Cell(16,57,8)
live.change(source,.water)
for _ in 0..<20 { live.update(0.1,Controls()) }
precondition(live.read(across) == .water && live.save.water?[across] == 7)
precondition(live.medium(at:V3(16.5,57.9,8.5)) == .air)
precondition(live.medium(at:V3(16.5,57.4,8.5)) == .water)
precondition(live.chunks[Tile(1,0)]!.mesh().contains { $0.y == 57.875 })
try archive.write(live.save)
precondition(archive.load(live.save.id)?.water?[across] == 7)
live.change(source,.air)
for _ in 0..<60 { live.update(0.1,Controls()) }
precondition(live.read(across) == .air && live.save.flow.count <= 4096)
print("PASS persistent sources, level mesh, cross-chunk flow and drainage")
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
var legacy = Options()
do {
    var look = Options()
    let oldData = try JSONEncoder().encode(look)
    precondition(Options.restore(oldData).contrast == 1 && Options.restore(oldData).sharpening == 0.22)
    precondition(Options.restore(oldData).environmentScale(day:0) == 1)
    precondition(Options.restore(oldData).shadowStrength == 0.8)
    look.shadowStrength = -1
    precondition(look.shadowStrength == 0)
    look.shadowStrength = 2
    precondition(look.shadowStrength == 1)
    look.shadowStrength = 0.67
    look.nightBrightness = 1
    precondition(look.environmentScale(day:0) == 4 && look.environmentScale(day:1) == 1)
    look.nightBrightness = 0
    precondition(look.environmentScale(day:0) == 0 && look.environmentScale(day:0.5) == 0.5)
    look.sharpening = 0.65
    look.contrast = 1.17
    let saved = try JSONEncoder().encode(look)
    precondition(Options.restore(saved) == look)
    var library = Looks()
    precondition(library.save("Output",look))
    let data = try JSONEncoder().encode(library)
    precondition(Looks.restore(data).items.first?.options == look)
    look.intensity = 4
    look.bounces = 8
    precondition(library.save("Legacy GI",look))
    let oldLooks = try JSONEncoder().encode(library)
    let upgraded = Looks.restore(oldLooks).items.last?.options
    precondition(upgraded?.intensity == 3 && upgraded?.bounces == 2 && upgraded?.nightBrightness == 0)
    look.intensity = 0
    let zeroGI = try JSONEncoder().encode(look)
    precondition(Options.restore(zeroGI).intensity == 0 && Options.restore(zeroGI).bounces == 2)
    look.constrain(hardware:true)
    precondition(look.bounces == 2)
    print("PASS T03 output settings migration, round trip, preset and fixed GI depth")
}
legacy.bounces = 1
legacy.interpolate = false
let migrated = Options.restore(try JSONEncoder().encode(legacy))
precondition(migrated.bounces == 2 && !migrated.interpolate)
for automatic in [false,true] {
    var requested = Options.profile(.ultra)
    requested.automatic = automatic
    requested.fps = 120
    precondition(requested.interpolate)
    var policy = RenderPolicy()
    func at(_ time: Double,_ heat: Heat,_ pressure: Bool = false) -> RenderPlan {
        policy.plan(requested,hardware:true,interpolation:true,display:120,heat:heat,pressure:pressure,now:time)
    }
    precondition(at(0,.nominal).cap == 60)
    let warm = at(1,.fair)
    precondition(warm.cap == (automatic ? 30 : 60))
    let hot = at(2,.serious)
    precondition(hot.cap == 20 && hot.presentationRate == 40 && !hot.pause && !hot.trim)
    precondition(hot.options.rt && hot.options.gi && hot.options.bounces == 2 && hot.options.interpolate)
    precondition(hot.options.output == requested.output && hot.options.quality == requested.quality)
    precondition(at(3,.nominal).cap == 20)
    precondition(at(4,.critical).pause && at(5,.fair).pause)
    precondition(!at(10,.nominal).pause && at(10,.nominal).cap == 20)
    let pressure = at(20,.nominal,true)
    precondition(pressure.trim && !pressure.pause && pressure.options.distance == 2 && pressure.cap == 60)
    precondition(pressure.options.detail.ray==2 && pressure.options.detail.horizon==2)
    precondition(pressure.options.rt && pressure.options.interpolate && pressure.options.bounces == 2)
    precondition(at(21,.nominal).options.distance == 6)
    let raster = policy.plan(requested,hardware:false,interpolation:true,display:60,heat:.nominal,pressure:false,now:30)
    precondition(!raster.options.rt && raster.options.interpolate && raster.cap == 30)
    let native = policy.plan(requested,hardware:true,interpolation:false,display:60,heat:.nominal,pressure:false,now:31)
    precondition(native.options.rt && !native.options.interpolate && native.cap == 60)
    requested.interpolate = false
    precondition(at(32,.nominal).presentationRate == 120)
}
let smallScratch = BuildScratch(required:2048,resident:8192,trim:false)
let largeScratch = BuildScratch(required:BuildScratch.cacheLimit+1,resident:8192,trim:false)
let trimmedScratch = BuildScratch(required:2048,resident:8192,trim:true)
precondition(smallScratch.additional==0 && smallScratch.retain)
precondition(largeScratch.additional==BuildScratch.cacheLimit+1 && !largeScratch.retain)
precondition(trimmedScratch.additional==2048 && !trimmedScratch.retain)
precondition(BuildScratch(required:0,resident:0,trim:false).additional==256)
print("PASS T08 acceleration scratch reuse, one-off limits and pressure release policy")
do {
    var capacity = 0, tables = 0
    for count in 1...1024 {
        let plan = InstanceTable(count:count,capacity:capacity,trim:false)
        if plan.entriesToAllocate>0 { capacity = plan.entriesToAllocate; tables += 1 }
        precondition(plan.retain && capacity>=count && capacity-count<64)
    }
    precondition(tables==16 && capacity==1024)
    precondition(InstanceTable(count:49,capacity:capacity,trim:false).entriesToAllocate==0)
    let trimmed = InstanceTable(count:49,capacity:capacity,trim:true)
    let huge = InstanceTable(count:1025,capacity:capacity,trim:false)
    precondition(!trimmed.retain && trimmed.entriesToAllocate==49)
    precondition(!huge.retain && huge.entriesToAllocate==1025)
    print("PASS T08 bounded immutable instance table growth, reuse and trimming")
}
var realClock = RenderClock()
precondition(realClock.interval(1,reset:false)==0)
realClock.submitted(1)
for step in 1...4 { _ = realClock.interval(1+Double(step)/120,reset:false) }
precondition(abs(realClock.interval(1.05,reset:false)-0.05)<0.00001)
realClock.submitted(1.05)
precondition(realClock.interval(9,reset:true)==0 && realClock.interval(9,reset:false)>0.25)
print("PASS T07 skipped ticks and acceleration-only work retain real-frame interval")
var displayWait = DrawableWait()
precondition(!displayWait.missed(9))
precondition(!displayWait.missed(9.1))
precondition(!displayWait.missed(9.49))
precondition(displayWait.missed(9.5))
displayWait = DrawableWait()
precondition(!displayWait.missed(12) && !displayWait.missed(15))
precondition(displayWait.missed(15.1))
print("PASS T03 bounded display unavailability and recovery grace")
var retry = RetryWindow()
for i in 0..<3 { precondition(!retry.exhausted); retry.failed(Double(i)) }
precondition(retry.exhausted && retry.next == 17)
print("PASS independent thermal, pressure, display and feature policies")
var looks = Looks()
precondition(looks.save("Quartz",.profile(.ultra)) && !looks.save("quartz",.profile(.low)))
let firstLook = looks.items[0]
looks.duplicate(firstLook)
precondition(looks.save("Water",.profile(.medium),overwriting:firstLook.id))
let restoredLooks = Looks.restore(try JSONEncoder().encode(looks))
precondition(restoredLooks.items.count == 2 && restoredLooks.items[0].name == "Water")
looks.remove(firstLook.id)
precondition(looks.items.count == 1 && looks.items[0].options.preset == .custom)
var layout = HUDLayout()
layout[.jump].x = 0.28
layout[.move].visible = false
layout.outlineOpacity = 0.23
let savedLayout = HUDLayout.restore(try JSONEncoder().encode(layout))
precondition(savedLayout[.jump].x == 0.28 && !savedLayout[.move].visible)
precondition(savedLayout.outlineOpacity == 0.23)
print("PASS named look lifecycle and independent HUD persistence")
var rig = CameraRig()
rig.reset(5)
precondition(!rig.shouldOrbit(34.999,enabled:true,playing:true,safe:true))
precondition(rig.shouldOrbit(35,enabled:true,playing:true,safe:true))
precondition(!rig.shouldOrbit(35,enabled:true,playing:true,safe:false))
precondition(!rig.shouldOrbit(35,enabled:true,playing:false,safe:true))
precondition(!rig.shouldOrbit(35,enabled:false,playing:true,safe:true))
let still = Player(position:V3(0.5,1,0.5))
let orbit = rig.orbit(still,at:0) { $0.z >= 2 ? .basalt : .air }
precondition(orbit.1.z < 1.71 && orbit.1.z > 1 && orbit.0.position == still.position)
var pan = Controls()
pan.walk.y = 1; pan.turn.x = 0.1
rig.photo = still; rig.photo?.flying = true
rig.fly(pan,creative:false) { _ in .air }
precondition(rig.photo?.position == still.position && rig.photo?.yaw == 0.1)
rig.fly(pan,creative:true) { _ in .air }
precondition(rig.photo?.position != still.position)
rig.reset(70)
precondition(rig.photo == nil && !rig.shouldOrbit(71,enabled:true,playing:true,safe:true))
print("PASS idle threshold, orbit collision and isolated photo movement")
let prior = Options()
var proposal = prior
proposal.linear = true
let swap = GraphicsChange(before:prior,after:proposal)
precondition(swap.samplerChanged && !swap.before.linear && swap.after.linear)
precondition(Quality.performance.scale*1080==540)
print("PASS streaming, boundary edit persistence, water, thermal limits and bad settings")
print("PASS pack parsing and rejection")
print("PASS terrain, apron, meshing, movement, collision, editing, recovery, options and scene")

// CI host timings are for regression investigation only. No FPS extrapolation.
func profileHost() {
    func stamp() -> UInt64 { DispatchTime.now().uptimeNanoseconds }
    func ms(_ start: UInt64) -> Double { Double(stamp()-start)*1e-6 }
    func describe(_ title: String,_ times: [Double]) {
        let ordered = times.sorted()
        let p50 = ordered[(ordered.count-1)/2], p95 = ordered[(ordered.count*95+99)/100-1]
        print(String(format:"PROFILE macOS CPU %@ n=%d median=%.3fms p95=%.3fms",title,times.count,p50,p95))
    }
    var terrain = Terrain()
    terrain.seed = 170166
    var keys = [Tile]()
    for x: Int32 in -4...4 {
        for z: Int32 in -4...4 where x*x+z*z<=16 { keys.append(Tile(x,z)) }
    }
    var generated = [Double](), meshed = [Double]()
    var vertexCount = 0
    for k in keys {
        let from = stamp()
        let chunk = terrain.generate(k,edits:[:])
        generated.append(ms(from))
        let start = stamp()
        let vertices = chunk.mesh()
        meshed.append(ms(start))
        vertexCount += vertices.count
    }
    describe("generation",generated); describe("merged mesh",meshed)
    let cache = HorizonCache()
    var hops = [Double](), total = 0
    for step in 0...10 {
        let center = Tile(Int32(step),0)
        let ring = HorizonRequest(center:center,detail:Options().detail,epoch:step,
                                  detailed:Set(keys.map { $0 &+ center }))
        let start = stamp()
        let mesh = cache.build(ring,terrain:terrain,edits:[:])
        let time = ms(start)
        if step==0 {
            print(String(format:"PROFILE seed 170166 · 49 detailed tiles %d vertices %d bytes · %d proxy tiles %d bytes · cold %.3fms",
                vertexCount,vertexCount*16,mesh.tiles,mesh.bytes,time))
        } else { hops.append(time) }
        total += mesh.bytes
    }
    precondition(total>0 && vertexCount>0)
    describe("one tile horizon shift",hops)
    var animated = [Double](), count = 0
    let animals = (0..<Fauna.capacity).map { n in
        Animal(kind:Species.allCases[n%Species.allCases.count],position:V3(Float(n),60,0),yaw:Float(n))
    }
    for i in 0..<120 {
        let start = stamp()
        var model = ActorMesh()
        for animal in animals { model.animal(animal,time:Float(i)*0.08,detailed:true) }
        animated.append(ms(start))
        count += model.vertices.count
    }
    precondition(count>0)
    describe("20 articulated animals",animated)
}
if ProcessInfo.processInfo.environment["MEDALIGHT_PROFILE"] == "1" { profileHost() }
