import SwiftUI
import MetalKit
import UniformTypeIdentifiers

enum Panel { case worlds, create, packs, pause, settings, inventory, play, fixture, sky }
struct WorldInfo: Identifiable {
    let id: UUID
    let name: String
    let detail: String
}

final class Game: ObservableObject {
    let device = MTLCreateSystemDefaultDevice()
    let features: Features
    let files = DispatchQueue(label:"medalight.files",qos:.utility)
    let folder = URL.documentsDirectory
    let archive: Archive
    let audio = Soundscape()
    @Published var options: Options
    @Published var looks = Looks.restore(UserDefaults.standard.data(forKey:"looks.v1")) {
        didSet { prefs.set(try? JSONEncoder().encode(looks),forKey:"looks.v1") }
    }
    @Published var hud = HUDLayout.restore(UserDefaults.standard.data(forKey:"hud.v1")) {
        didSet { prefs.set(try? JSONEncoder().encode(hud),forKey:"hud.v1") }
    }
    private(set) var change: GraphicsChange?
    private var originalOptions: Options?
    @Published var world: World?
    @Published var panel = Panel.worlds
    @Published var worlds: [WorldInfo] = []
    @Published var loading = false
    @Published var status = ""
    @Published private(set) var canRestoreGraphics = false
    @Published var warning = ""
    @Published var stats = ""
    @Published var pack = Pack()
    @Published var session = UUID()
    @Published var active = true
    var pad = Controls()
    var keys = Controls()
    var keyLook = SIMD2<Float>.zero
    func clearKeys() { keys = Controls(); keyLook = .zero }
    func consumeInput() -> Controls {
        var input = pad.consume().combined(with:keys.consume())
        input.turn += keyLook*(1.65*Float(TickClock.step)*options.sensitivity)
        return input
    }
    func editBlock(_ place: Bool) {
        guard !paused, cameraMode == .player,!measuring else { return }
        activity()
        if let b = world?.interact(place:place) { audio.play(b); objectWillChange.send() }
    }
    var camera = CameraRig()
    @Published var cameraMode = CameraMode.player
    @Published var autoCinema = UserDefaults.standard.object(forKey:"autoCinema") as? Bool ?? true {
        didSet { prefs.set(autoCinema,forKey:"autoCinema") }
    }
    @Published var photoExposure: Float = 1
    @Published var photoFOV: Float = 85
    @Published var photoURL: URL?
    @Published var photoNotice = ""
    @Published var savingPhoto = false
    var capture = false
    var touching = false
    func activity() {
        camera.lastInput = CACurrentMediaTime()
        if cameraMode == .cinema { exitCamera() }
    }
    func exitCamera() {
        camera.reset(CACurrentMediaTime())
        cameraMode = .player
        capture = false; pad = Controls(); cut += 1
    }
    func viewScene(_ mode: CameraMode) {
        guard let world, !measuring else { return }
        if mode == .cinema && !world.safeForCinema { note("Stand on safe ground to enter cinematic mode."); return }
        if panel != .play { resume() }
        pad = Controls(); cut += 1
        camera.start = CACurrentMediaTime()
        camera.mode = mode
        if mode == .photo {
            photoFOV = options.fov; photoExposure = options.exposure
            photoNotice = ""; photoURL = nil
            var p = world.save.player
            p.third = false; p.flying = true; p.grounded = false; p.velocity = 0
            camera.photo = p
        }
        cameraMode = mode
    }
    func updateCamera(_ now: Double) {
        guard let world,!paused,!measuring else { return }
        if cameraMode == .cinema {
            if !world.safeForCinema { exitCamera() }
            return
        }
        if touching || pad.walk != .zero || pad.jump || pad.crouch ||
            keys.walk != .zero || keys.jump || keys.crouch || keyLook != .zero { camera.lastInput = now }
        if camera.shouldOrbit(now,enabled:autoCinema,playing:true,safe:world.safeForCinema) { viewScene(.cinema) }
    }
    private(set) var measuring = false
    private(set) var measuringDiffuse = false
    private(set) var measuringField = false
    private(set) var measuringRadiance = false
    @Published private(set) var radianceReport: URL?
    private var radianceRows = [[String: Any]]()
    private(set) var radianceEdited = false
    private(set) var radiancePhase = 0
    private var radianceTurnStart = 0.0
    private var radianceReturnTime = 0.0
    private var radianceBefore: [String: Any]?
    private var radianceAfter: [String: Any]?
    private var radianceSignature: [UInt32]?
    private var radiancePassed: Bool?
    var radianceFrozen: Bool { measuringRadiance && (1...3).contains(radiancePhase) }
    private var preProbeOptions: Options?
    private var probeFile: URL?
    func beginProbe(diffuse: Bool = false,field: Bool = false,interpolate: Bool? = nil,radiance: Bool = false) {
        guard world == nil else { return }
        if radiance && !features.hardware {
            note("Radiance validation requires hardware ray tracing.")
            return
        }
        measuring = true
        measuringDiffuse = diffuse
        measuringField = field && !diffuse
        measuringRadiance = radiance
        if radiance {
            radianceRows.removeAll(keepingCapacity: true)
            radianceEdited = false
            radianceReport = nil
            radiancePhase = 0
            radianceBefore = nil
            radianceAfter = nil
            radianceSignature = nil
            radiancePassed = nil
        } else {
            probeFile = folder.appendingPathComponent("Medalight-Validation-"+UUID().uuidString+".log")
        }
        preProbeOptions = options
        options = Options()
        options.debug = true; options.adaptive = false
        options.interpolate = interpolate ?? !CommandLine.arguments.contains("--probe-no-fg")
        if radiance {
            // A disposable, isolated correctness test. Gameplay retains its
            // presentation, resolution and reflection preferences.
            options.interpolate = false
            options.output = 720
            options.reflections = false
            options.transmission = false
            options.bloom = false
            options.vignette = false
        }
        record("Validation · original materials · \(device?.name ?? "No Metal device") · OS \(UIDevice.current.systemVersion)")
        record("RT available \(features.hardware) · interpolation available \(features.interpolation) · interpolation requested \(options.interpolate)")
        if let data = try? JSONEncoder().encode(options) { record(String(decoding:data,as:UTF8.self)) }
        if diffuse {
            start(CameraProbe.diffuseRoom())
            record("T04 baffled room seed 404 · 60s static and 30s motion loop · 2 diffuse bounces")
            if !features.hardware { record("T04 blocked · hardware ray tracing unavailable") }
            return
        }
        if measuringField {
            start(CameraProbe.field())
            record("T15 coastal seed 170450 · 60s stationary herd then 30s loops with streaming and water · FG requested \(options.interpolate)")
            return
        }
        var terrain = Terrain()
        terrain.kind = .observatory; terrain.seed = 1
        var fixture = Save(radiance ? "Radiance validation" : "Camera validation",terrain)
        if radiance { fixture.player = CameraProbe.pose(0) }
        start(fixture)
        record(radiance ? "Radiance audit · static convergence, exact-pose 360° return and controlled lamp removal" :
               "T15 Observatory seed 1 · 60s static then 30s motion loop · FG requested \(options.interpolate)")
    }
    func radiancePose(_ seconds: Double) -> Player {
        CameraProbe.radiancePose(turnElapsed:radiancePhase == 2 ? seconds-radianceTurnStart : 0)
    }
    func radianceStep(_ seconds: Double, converged: Bool, sample: [UInt32]?, snapshot: () -> [String: Any]?) {
        guard measuringRadiance else { return }
        switch radiancePhase {
        case 0:
            if converged { radiancePhase = 1 }
        case 1:
            guard let sample, let snapshot = snapshot() else { return }
            var before = snapshot
            before["screenOutsideHitColdRGBSum"] = sample
            radianceBefore = before
            radianceSignature = sample
            radianceTurnStart = seconds
            radiancePhase = 2
        case 2:
            if seconds-radianceTurnStart >= CameraProbe.radianceTurnDuration { radiancePhase = 3 }
        case 3:
            guard let sample, let snapshot = snapshot(), let before = radianceBefore else { return }
            var after = snapshot
            after["screenOutsideHitColdRGBSum"] = sample
            radianceAfter = after
            radiancePassed = sample[1]>0 && sample == radianceSignature &&
                snapshot["checksum"] as? String == before["checksum"] as? String &&
                snapshot["epoch"] as? UInt32 == before["epoch"] as? UInt32 &&
                snapshot["valid"] as? Int == before["valid"] as? Int &&
                snapshot["evictions"] as? Int == before["evictions"] as? Int
            radianceReturnTime = seconds
            radiancePhase = 4
        default:
            break
        }
        guard radiancePhase == 4, !radianceEdited, seconds-radianceReturnTime >= 2, let world else { return }
        let emitter = Cell(0,39,-5)
        guard world.read(emitter) == .lamp else { return }
        world.change(emitter,.air)
        radianceEdited = world.read(emitter) == .air
    }
    func recordRadiance(_ row: [String: Any], seconds: Double, thermal: ProcessInfo.ThermalState) {
        guard measuringRadiance else { return }
        radianceRows.append(row)
        if thermal == .critical || thermal == .serious {
            finishRadiance("thermal_limit")
        } else if radiancePhase == 4 && seconds-radianceReturnTime >= 12 {
            finishRadiance("completed")
        } else if seconds >= 180 {
            finishRadiance("audit_timeout")
        }
    }
    private func finishRadiance(_ reason: String) {
        guard measuringRadiance, radianceReport == nil else { return }
        let file = folder.appendingPathComponent("medaLightRT-Radiance-"+UUID().uuidString+".json")
        do {
            var report: [String: Any] = [
                "schema": 2, "device": device?.name ?? "Unavailable", "os": UIDevice.current.systemVersion,
                "build": Bundle.main.object(forInfoDictionaryKey:"CFBundleVersion") as? String ?? "Unavailable",
                "version": Bundle.main.object(forInfoDictionaryKey:"CFBundleShortVersionString") as? String ?? "Unavailable",
                "scene": "Observatory seed 1", "completion": reason,
                "minimumSweeps": RadianceGrid.auditMinimumSweeps, "minimumValidFraction": 0.75,
                "turnSeconds": CameraProbe.radianceTurnDuration, "editDelayAfterReturnSeconds": 2,
                "emitterRemoved": radianceEdited,
                "samples": radianceRows
            ]
            report["beforeTurn"] = radianceBefore
            report["afterTurn"] = radianceAfter
            report["cacheSurvivedExactPoseReturn"] = radiancePassed
            try JSONSerialization.data(withJSONObject:report, options:[.prettyPrinted,.sortedKeys]).write(to:file,options:.atomic)
            radianceReport = file
            note("Radiance validation report saved.")
        } catch {
            note("Could not save radiance validation report. "+error.localizedDescription)
        }
        pause()
    }
    var cut = 0
    private var pressureUntil = 0.0
    private var resumeAfter = 0.0
    @Published private(set) var suspension: String?
    var pressure: Bool { CACurrentMediaTime() < pressureUntil }
    var paused: Bool { panel != .play || !active || suspension != nil }
    var logs: URL { probeFile ?? folder.appendingPathComponent("Medalight.log") }
    private var packURL: URL { URL.applicationSupportDirectory.appendingPathComponent("User.mcpack") }
    private let prefs = UserDefaults.standard
    @Published private(set) var saving = false
    @Published private(set) var saveWarning = ""
    private var closingSession: UUID?
    private var pendingSave: Save?
    private var saveTask: UIBackgroundTaskIdentifier = .invalid

    init() {
        features = Features(device)
        archive = Archive(folder:URL.applicationSupportDirectory.appendingPathComponent("Worlds"))
        let recovery = UserDefaults.standard.bool(forKey:"playing")
        let bytes = UserDefaults.standard.data(forKey:"options")
        options = recovery ? .profile(.low) : bytes == nil ? .profile(.medium) : Options.restore(bytes)
        if recovery {
            if let bytes, prefs.data(forKey:"recoveryOptions") == nil {
                prefs.set(bytes,forKey:"recoveryOptions")
            }
            prefs.set(false,forKey:"usePack")
            prefs.set(false,forKey:"playing")
            storeOptions()
            note("Previous game ended unexpectedly. Low graphics and original materials restored.")
        }
        canRestoreGraphics = prefs.data(forKey:"recoveryOptions") != nil
        refresh()
        if prefs.bool(forKey:"usePack") {
            importPack(packURL,install:false,layer:prefs.string(forKey:"subpack"))
        }
    }
    func storeOptions() { prefs.set(try? JSONEncoder().encode(options),forKey:"options") }
    func restoreGraphics() {
        guard world == nil, let bytes = prefs.data(forKey:"recoveryOptions") else { return }
        options = Options.restore(bytes)
        storeOptions()
        prefs.removeObject(forKey:"recoveryOptions")
        canRestoreGraphics = false
        note("Previous graphics restored. Original materials remain active.")
    }
    func editOptions() {
        originalOptions = change?.before ?? options
        panel = .settings
    }
    func applyOptions() {
        defer { originalOptions = nil }
        guard world != nil else { storeOptions(); panel = .worlds; return }
        if let before = originalOptions {
            change = before == options ? nil : GraphicsChange(before:before,after:options)
        }
        resume()
    }
    func commitOptions(_ id: UUID) {
        guard change?.id == id, change?.after == options else { return }
        storeOptions()
        change = nil
        record("Live graphics change applied")
    }
    func rollbackOptions(_ reason: String) {
        guard let change else { return }
        options = change.before
        self.change = nil
        cut += 1
        pause()
        note("Could not apply graphics changes. Previous settings restored. "+reason)
    }
    func leaveWorld() {
        guard world != nil,closingSession == nil else { return }
        // Keep the paused world alive until the final queued snapshot is
        // durable. A failed write must leave the same session available.
        if !measuring {
            closingSession = session
            loading = true
        }
        pause()
        if let change { options = change.before; self.change = nil }
        if measuring {
            if measuringRadiance { finishRadiance("ended_early") }
            record("End validation")
            probeFile = nil
            measuring = false; measuringDiffuse = false; measuringField = false; measuringRadiance = false
            options = preProbeOptions ?? .profile(.medium)
            preProbeOptions = nil
            world = nil; panel = .worlds; refresh()
        }
    }
    func note(_ text: String) {
        status = text
        record(text)
    }
    func record(_ text: String) {
        let path = logs, validation = probeFile != nil
        files.async {
            let line = Data("\(Date())  \(text)\n".utf8)
            if validation {
                do {
                    if !FileManager.default.fileExists(atPath:path.path) {
                        try line.write(to:path,options:.withoutOverwriting)
                    } else {
                        let handle = try FileHandle(forWritingTo:path)
                        defer { try? handle.close() }
                        if try handle.seekToEnd()<4*1024*1024 { try handle.write(contentsOf:line) }
                    }
                } catch {
                    DispatchQueue.main.async {
                        if self.probeFile == path {
                            self.probeFile = nil
                            self.fail("Could not save the validation log. "+error.localizedDescription)
                        }
                    }
                }
                return
            }
            var old = (try? Data(contentsOf:path)) ?? Data()
            old.append(line)
            try? Data(old.suffix(96000)).write(to:path,options:.atomic)
        }
    }
    func refresh() {
        let db = archive
        files.async {
            var ids = Set<UUID>()
            for url in (try? FileManager.default.contentsOfDirectory(at:db.folder,includingPropertiesForKeys:nil)) ?? [] {
                if let id = UUID(uuidString:String(url.lastPathComponent.prefix(36))),
                   [id.uuidString+".world",id.uuidString+".world.bak"].contains(url.lastPathComponent) { ids.insert(id) }
            }
            let rows = ids.map { id -> WorldInfo in
                guard let s = db.load(id) else { return WorldInfo(id:id,name:"Unreadable save",detail:"Kept for recovery") }
                let mode = s.survival == nil ? "Creative" : "Peaceful"
                return WorldInfo(id:id,name:s.name,detail:"\(mode) · \(s.terrain.kind.rawValue.capitalized) · seed \(s.terrain.seed) · \(s.edits.count) edits")
            }.sorted { $0.name < $1.name }
            DispatchQueue.main.async { self.worlds = rows }
        }
    }
    func modifyWorld(_ action: @escaping (Archive) throws -> Void) {
        guard !saving, !loading, world == nil else { return }
        loading = true
        let db = archive
        files.async {
            let result = Result { try action(db) }
            DispatchQueue.main.async {
                self.loading = false
                do { try result.get(); self.status = ""; self.refresh() }
                catch { self.note("World operation failed. "+error.localizedDescription) }
            }
        }
    }
    func importWorld(_ url: URL) {
        modifyWorld { db in
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            guard url.pathExtension.lowercased() == "world", let save = db.read(url) else {
                throw CocoaError(.fileReadCorruptFile)
            }
            try db.copyWorld(save)
        }
    }
    func open(_ id: UUID) {
        loading = true
        files.async {
            let save = self.archive.load(id)
            DispatchQueue.main.async {
                self.loading = false
                if let save { self.start(save) } else { self.note("World and backup unreadable. Both copies preserved.") }
            }
        }
    }
    func start(_ save: Save) {
        guard closingSession == nil else { return }
        status = ""; warning = ""; stats = ""; saveWarning = ""
        suspension = nil
        let map = World(save)
        map.stepped = { [weak self] in self?.audio.play($0,foot:true) }
        map.thunder = { [weak self] in self?.audio.thunder() }
        world = map; session = UUID()
        resume()
        saveWorld()
    }
    func saveWorld() {
        guard !measuring, let snapshot = world?.save else { return }
        if saving { pendingSave = snapshot; return }
        saving = true
        if saveTask == .invalid {
            saveTask = UIApplication.shared.beginBackgroundTask { [weak self] in self?.endTask() }
        }
        write(snapshot)
    }
    private func write(_ snapshot: Save) {
        files.async {
            let failure: String?
            do { try self.archive.write(snapshot); failure = nil }
            catch { failure = error.localizedDescription }
            DispatchQueue.main.async {
                if let next = self.pendingSave {
                    if let failure { self.record("Earlier snapshot failed. "+failure) }
                    self.pendingSave = nil; self.write(next)
                } else {
                    self.saving = false; self.endTask()
                    let closing = self.closingSession == self.session
                    if closing { self.closingSession = nil; self.loading = false }
                    guard snapshot.id == self.world?.save.id else { return }
                    if let failure {
                        self.saveWarning = "Save failed. "+failure
                        if closing { self.panel = .pause }
                        self.note(self.saveWarning+" Keep this world open and retry Save & exit.")
                    } else {
                        if !self.saveWarning.isEmpty { self.status = ""; self.saveWarning = "" }
                        if closing {
                            self.world = nil; self.panel = .worlds; self.refresh()
                        }
                    }
                }
            }
        }
    }
    private func endTask() {
        if saveTask != .invalid { UIApplication.shared.endBackgroundTask(saveTask); saveTask = .invalid }
    }
    func resume() {
        guard suspension == nil,closingSession == nil else { return }
        if measuring { record("Validation active") }
        camera.lastInput = CACurrentMediaTime()
        cut += 1; pad = Controls(); clearKeys(); panel = .play
        prefs.set(true,forKey:"playing")
        if options.sound { audio.start() }
    }
    func pause() {
        clearKeys()
        if measuring && panel == .play { record("Validation paused") }
        if cameraMode != .player { exitCamera() }
        touching = false
        suspension = nil
        if world != nil {
            if panel == .play { panel = .pause }
            pad = Controls(); audio.stop(); saveWorld()
        }
        prefs.set(false,forKey:"playing")
    }
    func fail(_ reason: String) {
        pause()
        note("Rendering paused. Settings and world preserved. "+reason)
    }
    func reduceMemory() {
        let repeated = pressure
        pressureUntil = CACurrentMediaTime()+20
        world?.stream(2)
        if repeated && panel == .play { suspend("Repeated memory warning",seconds:20) }
        else { record("Memory warning. Trimming distant chunks for 20 seconds.") }
    }
    func suspend(_ reason: String, seconds: Double) {
        guard panel == .play else { return }
        clearKeys()
        resumeAfter = max(resumeAfter,CACurrentMediaTime()+seconds)
        if suspension == nil {
            pad = Controls(); audio.stop(); saveWorld()
            prefs.set(false,forKey:"playing")
        }
        suspension = reason
        record(reason)
    }
    func checkRecovery() {
        guard active, suspension != nil else { return }
        let now = CACurrentMediaTime()
        if ProcessInfo.processInfo.thermalState == .critical {
            resumeAfter = max(resumeAfter,now+5)
        } else if now >= resumeAfter {
            suspension = nil
            resume()
            record("Resuming requested settings")
        }
    }
    func chooseLayer(_ name: String) { importPack(packURL,install:false,layer:name) }
    func importPack(_ url: URL,install: Bool = true,layer: String? = nil) {
        loading = true
        let local = packURL
        files.async {
            let scope = url.startAccessingSecurityScopedResource()
            defer { if scope { url.stopAccessingSecurityScopedResource() } }
            do {
                guard url.pathExtension.lowercased()=="mcpack" else { throw PackError("Choose an .mcpack file.") }
                let data = try Pack.bytes(url)
                let decoded = try Pack(data:data,layer:layer)
                if install {
                    try FileManager.default.createDirectory(at:local.deletingLastPathComponent(),withIntermediateDirectories:true)
                    try data.write(to:local,options:.atomic)
                }
                DispatchQueue.main.async {
                    self.pack = decoded
                    self.prefs.set(decoded.selected,forKey:"subpack")
                    self.prefs.set(true,forKey:"usePack"); self.loading = false; self.note(decoded.report)
                }
            } catch {
                DispatchQueue.main.async {
                    self.loading = false
                    if !install && self.pack.images.isEmpty { self.original() }
                    self.note(error.localizedDescription)
                }
            }
        }
    }
    func original() { pack = Pack(); prefs.set(false,forKey:"usePack"); status = "" }
}
