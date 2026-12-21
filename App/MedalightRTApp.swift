import SwiftUI
import UniformTypeIdentifiers
import AVFoundation

private enum AppVersion {
    static let display = Bundle.main.object(forInfoDictionaryKey:"CFBundleShortVersionString") as? String ?? "—"
}

@main
struct MedalightRTApp: App {
    @StateObject private var game = Game()
    @Environment(\.scenePhase) private var phase
    var body: some Scene {
        WindowGroup {
            Root(game:game)
                .preferredColorScheme(.dark)
                .onAppear {
                    if CommandLine.arguments.contains("--validation-gi") {
                        game.beginProbe(diffuse:true)
                        return
                    }
                    if CommandLine.arguments.contains("--validation-flight") {
                        game.beginProbe()
                        return
                    }
                    if CommandLine.arguments.contains("--validation-coast") {
                        game.beginProbe(field:true)
                        return
                    }
                    #if targetEnvironment(simulator)
                    if CommandLine.arguments.contains("--observatory") {
                        game.options = .profile(.low)
                        var terrain = Terrain(); terrain.kind = .observatory
                        game.start(Save("Smoke test",terrain))
                    }
                    #endif
                }
                .statusBarHidden()
                .persistentSystemOverlays(.hidden)
                .onChange(of:phase) { _,new in
                    game.active = new == .active
                    if !game.active { game.pause() }
                }
                .onReceive(NotificationCenter.default.publisher(for:UIApplication.didReceiveMemoryWarningNotification)) { _ in
                    if game.world != nil { game.reduceMemory() }
                }
                .onReceive(NotificationCenter.default.publisher(for:AVAudioSession.interruptionNotification)) { _ in game.pause() }
                .onReceive(Timer.publish(every:1,on:.main,in:.common).autoconnect()) { _ in game.checkRecovery() }
                .onReceive(Timer.publish(every:25,on:.main,in:.common).autoconnect()) { _ in
                    if !game.paused { game.saveWorld() }
                }
        }
    }
}

extension Block {
    var tint: Color { Color(red:Double(base.x),green:Double(base.y),blue:Double(base.z)) }
}
private let mint = Color(red:0.52,green:0.93,blue:0.74)
private struct Root: View {
    @ObservedObject var game: Game
    @State private var picking = false
    @State private var renaming: WorldInfo?
    @State private var removing: WorldInfo?
    @State private var newName = ""
    @State private var config = Terrain()
    @State private var title = ""
    @State private var seed = ""
    @State private var custom = false
    @State private var peaceful = false
    @State private var validation = false
    private var previewing: Bool { game.panel == .settings && game.world != nil }
    var body: some View {
        ZStack {
            LinearGradient(colors:[Color(red:0.045,green:0.11,blue:0.16),Color(red:0.07,green:0.24,blue:0.26)],
                           startPoint:.topLeading,endPoint:.bottomTrailing).ignoresSafeArea()
            if game.world == nil { WorldBackdrop() }
            if game.world != nil {
                MetalView(game:game,preview:previewing && game.active && game.suspension == nil ?
                    [game.options.sharpening,game.options.contrast,game.options.nightBrightness,game.options.intensity,game.options.shadowStrength] : nil).id(game.session).ignoresSafeArea()
                if !game.paused && !game.measuring {
                    PlayKeyboard(game:game).frame(width:1,height:1)
                }
            }
            if let reason = game.suspension {
                VStack(spacing:12) {
                    Text("Rendering paused").font(.headline)
                    Text(reason).multilineTextAlignment(.center)
                    Text("Saving world. Will retry automatically.").font(.caption)
                    Button("Pause menu") { game.pause() }
                }.padding(24).background(.regularMaterial,in:RoundedRectangle(cornerRadius:18))
            }
            else if game.panel == .play && game.measuring {
                VStack {
                    HStack {
                        Button("Pause validation") { game.pause() }.buttonStyle(.borderedProminent)
                        Spacer()
                    }
                    Spacer()
                    Text(game.stats+"\n"+game.warning).font(.caption2.monospaced()).padding(8)
                        .background(.black.opacity(0.6),in:RoundedRectangle(cornerRadius:10))
                }.padding(12)
            }
            else if game.panel == .play {
                switch game.cameraMode {
                case .player:
                    HUD(game:game)
                    if game.hud[.crosshair].visible {
                        GeometryReader { proxy in
                            let spec = game.hud[.crosshair]
                            let aim = Reticle(spec,width:Float(proxy.size.width),height:Float(proxy.size.height),fov:game.options.fov)
                            Image(systemName:"plus").font(.system(size:10*spec.scale,weight:.medium))
                                .foregroundStyle(.white).shadow(radius:1).opacity(spec.alpha)
                                .position(x:CGFloat(aim.center.x),y:CGFloat(aim.center.y))
                        }.ignoresSafeArea().allowsHitTesting(false).accessibilityHidden(true)
                    }
                case .photo: PhotoControls(game:game)
                case .cinema: TouchArea(change:{ _,_ in game.activity() }).ignoresSafeArea()
                }
            }
            else {
                if game.world != nil && !previewing { Color.black.opacity(0.18).ignoresSafeArea() }
                VStack(spacing:8) {
                    if game.panel != .worlds && game.panel != .pause {
                        HStack {
                            Button(game.panel == .settings && game.world != nil ? "Apply & resume" : "Back",systemImage:"chevron.left") { back() }
                            Spacer()
                            Text("MEDALIGHT  /  \(AppVersion.display)").font(.caption.bold()).tracking(2)
                        }
                    }
                    switch game.panel {
                    case .worlds: home
                    case .create: creation
                    case .pause: pause
                    case .settings: SettingsPanel(game:game)
                    case .packs: packs
                    case .inventory:
                        if let w = game.world, w.save.survival != nil { SurvivalPanel(game:game,world:w) }
                        else { Inventory(game:game) }
                    case .sky:
                        if let world = game.world { SkyPanel(game:game,world:world) }
                    case .fixture:
                        if let w = game.world, let p = w.selection?.hit {
                            if w.read(p).adjustable { LampPanel(game:game,world:w,position:p) }
                            else { OpticalPanel(game:game,world:w,position:p) }
                        }
                    case .play: EmptyView()
                    }
                    if !game.status.isEmpty { Text(game.status).font(.caption).foregroundStyle(.yellow).lineLimit(3) }
                }
                .padding(16).frame(maxWidth:previewing ? 440 : 960)
                .background {
                    if game.panel != .worlds {
                        RoundedRectangle(cornerRadius:26,style:.continuous).fill(.thinMaterial)
                            .overlay(RoundedRectangle(cornerRadius:26).stroke(.white.opacity(0.19),lineWidth:0.7))
                    }
                }
                .padding(10).buttonStyle(.bordered).tint(mint)
                .frame(maxWidth:.infinity,alignment:previewing ? .leading : .center)
                .disabled(game.loading || (game.panel == .worlds && game.saving))
                if game.loading { ProgressView().padding().background(.regularMaterial,in:RoundedRectangle(cornerRadius:16)) }
            }
        }
        .fileImporter(isPresented:$picking,allowedContentTypes:[.data]) {
            do {
                let url = try $0.get()
                if game.panel == .worlds { game.importWorld(url) }
                else { game.importPack(url) }
            } catch { game.note(error.localizedDescription) }
        }
        .confirmationDialog("Engineering validation",isPresented:$validation,titleVisibility:.visible) {
            Button("T04 · Indirect light") { game.beginProbe(diffuse:true,interpolate:true) }
                .disabled(!game.features.hardware)
            Button("T15 · Camera with FG requested") { game.beginProbe(interpolate:true) }
            Button("T15 · Camera without FG") { game.beginProbe(interpolate:false) }
            Button("T15 · Coast with FG requested") { game.beginProbe(field:true,interpolate:true) }
            Button("T15 · Coast without FG") { game.beginProbe(field:true,interpolate:false) }
            Button("Cancel",role:.cancel) {}
        } message: {
            Text("Original materials, fixed settings and a temporary scene. Motion starts after 60 seconds. Pause to export the log.")
        }
        .alert("Rename world",isPresented:Binding(get:{renaming != nil},set:{if !$0 { renaming = nil }}),presenting:renaming) { item in
            TextField("World name",text:$newName)
            Button("Cancel",role:.cancel) {}
            Button("Save") {
                let title = newName
                game.modifyWorld { try $0.rename(item.id,to:title) }
            }.disabled(newName.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty)
        }
        .confirmationDialog("Delete world?",isPresented:Binding(get:{removing != nil},set:{if !$0 { removing = nil }}),
                            titleVisibility:.visible,presenting:removing) { item in
            Button("Delete “\(item.name)”",role:.destructive) { game.modifyWorld { try $0.retire(item.id) } }
            Button("Cancel",role:.cancel) {}
        } message: { _ in
            Text("A recovery copy will remain in local app storage.")
        }
    }
    func back() {
        if game.panel == .inventory { game.resume(); return }
        if game.panel == .settings {
            game.applyOptions()
            return
        }
        game.status = ""
        game.panel = game.world == nil ? .worlds : .pause
    }
    var titleMenu: some View {
        VStack(alignment:.leading,spacing:12) {
            HStack(spacing:10) {
                Image(systemName:"cube.transparent.fill").font(.title).accessibilityHidden(true)
                Text("EDITION   /   \(AppVersion.display)").tracking(2).font(.caption.bold())
            }.foregroundStyle(mint)
            Text("medaLightRT").font(.system(size:40,weight:.black,design:.rounded))
                .lineLimit(1).minimumScaleFactor(0.55).shadow(color:.black.opacity(0.6),radius:6)
                .onLongPressGesture(minimumDuration:2) {
                    if game.options.debug && game.world == nil { validation = true }
                }
            Text("Don't make your RT core sleep.").font(.subheadline)
            Button {
                config = Terrain(); title = ""; seed = ""; peaceful = false; custom = false; game.panel = .create
            } label: {
                Label("Create world",systemImage:"plus").font(.headline).frame(maxWidth:.infinity,minHeight:34)
            }.buttonStyle(.borderedProminent).foregroundStyle(.black).buttonBorderShape(.capsule)
            HStack {
                Button { game.editOptions() } label: { Text("Settings").frame(maxWidth:.infinity,minHeight:30) }
                Button { game.panel = .packs } label: { Text("Materials").frame(maxWidth:.infinity,minHeight:30) }
            }.font(.subheadline.bold()).lineLimit(1).minimumScaleFactor(0.72).tint(.white)
                .buttonBorderShape(.capsule).background(.black.opacity(0.32),in:Capsule())
            if game.canRestoreGraphics {
                Button("Reapply previous graphics") { game.restoreGraphics() }
            }
            if game.features.hardware {
                Button("Run radiance validation",systemImage:"timer") { game.beginProbe(radiance:true) }
            }
            if let report = game.radianceReport { ShareLink("Export radiance JSON",item:report) }
            if game.saving { ProgressView("Saving world") }
        }
    }
    func destination(_ title: String,_ subtitle: String,_ symbol: String,_ tint: Color) -> some View {
        HStack(spacing:12) {
            Image(systemName:symbol).font(.title2).foregroundStyle(tint)
                .frame(width:44,height:44).background(tint.opacity(0.14),in:RoundedRectangle(cornerRadius:13))
            VStack(alignment:.leading,spacing:3) {
                Text(title).font(.headline)
                Text(subtitle).font(.caption).foregroundStyle(.white.opacity(0.8))
            }.frame(maxWidth:.infinity,alignment:.leading)
            Image(systemName:"plus").font(.callout.bold()).foregroundStyle(tint)
        }.padding(10).background(.white.opacity(0.085),in:RoundedRectangle(cornerRadius:18))
    }
    var home: some View {
        GeometryReader { proxy in
            HStack(spacing:0) {
                ViewThatFits(in:.vertical) {
                    titleMenu.fixedSize(horizontal:false,vertical:true)
                    ScrollView { titleMenu }
                }.frame(width:min(274,proxy.size.width*0.39))
                Spacer(minLength:16)
                worldsMenu.frame(width:min(468,proxy.size.width*0.55))
            }.frame(maxHeight:.infinity)
        }.frame(maxHeight:game.worlds.isEmpty ? 312 : 480)
    }
    var worldsMenu: some View {
            VStack(alignment:.leading,spacing:12) {
                HStack {
                    Text("Worlds").font(.title2.bold())
                    Spacer()
                    Button("Import",systemImage:"square.and.arrow.down") { picking = true }
                        .buttonBorderShape(.capsule).font(.subheadline.bold())
                }
                ScrollView {
                    VStack(alignment:.leading,spacing:8) {
                        ForEach(game.worlds) { item in
                            HStack {
                            Button { game.open(item.id) } label: {
                                VStack(alignment:.leading) {
                                    Text(item.name).bold()
                                    Text(item.detail).font(.caption).foregroundStyle(.white.opacity(0.8))
                                }.frame(maxWidth:.infinity,alignment:.leading).padding(4)
                            }
                            Menu {
                                Button("Rename") { newName = item.name; renaming = item }
                                Button("Duplicate") {
                                    game.modifyWorld { db in
                                        guard let save = db.load(item.id) else { throw CocoaError(.fileReadCorruptFile) }
                                        try db.copyWorld(save)
                                    }
                                }
                                ShareLink("Export .world",item:game.archive.path(item.id))
                                Button("Delete",role:.destructive) { removing = item }
                            } label: {
                                Image(systemName:"ellipsis.circle").frame(width:38,height:38)
                            }.accessibilityLabel("Manage "+item.name)
                            }
                        }
                        if !game.worlds.isEmpty { Divider().padding(.vertical,4) }
                        Text("New test worlds").font(.subheadline.weight(.medium)).foregroundStyle(.secondary)
                        Button { game.start(.laboratory()) } label: {
                            destination("Optical Lab","Mirrors, lenses and sensors","triangle",mint)
                        }.buttonStyle(.plain)
                        Button {
                            var scene = Terrain(); scene.kind = .observatory; scene.seed = 1
                            game.start(Save("The Observatory",scene))
                        } label: {
                            destination("The Observatory","Lighting, glass and water","sun.max.fill",.orange)
                        }.buttonStyle(.plain)
                    }
                }
            }.padding(18)
                .background(.black.opacity(0.28),in:RoundedRectangle(cornerRadius:26))
                .background(.thinMaterial,in:RoundedRectangle(cornerRadius:26))
                .overlay(RoundedRectangle(cornerRadius:26).stroke(.white.opacity(0.22),lineWidth:0.8))
    }
    var creation: some View {
        Form {
            Section("New world") {
                TextField("World name",text:$title)
                Picker("Mode",selection:$peaceful) {
                    Text("Creative").tag(false)
                    Text("Peaceful survival").tag(true)
                }.pickerStyle(.segmented)
                TextField("Numeric seed or leave blank for random",text:$seed)
                Picker("Terrain",selection:$config.kind) {
                    Text("Islands").tag(Landscape.islands)
                    Text("Flat").tag(Landscape.flat)
                    Text("Observatory").tag(Landscape.observatory)
                }.pickerStyle(.segmented)
                if config.kind != .observatory {
                    Toggle("Customize terrain",isOn:$custom)
                    if custom {
                        Stepper("Terrain height  \(config.height)",value:$config.height,in:8...128)
                        if config.kind == .islands {
                            Stepper("Sea level  \(config.sea)",value:$config.sea,in:8...108)
                            Stepper("Biome scale  \(config.scale)",value:$config.scale,in:24...240,step:4)
                        }
                    }
                }
                Button("Enter world") {
                    var terrain = custom ? config : Terrain()
                    terrain.kind = config.kind
                    terrain.seed = Int32(seed) ?? config.seed
                    game.start(Save(title.isEmpty ? terrain.kind.rawValue.capitalized : title,terrain,survival:peaceful))
                }.disabled(!seed.isEmpty && Int32(seed)==nil)
            }
        }.scrollContentBackground(.hidden)
    }
    var pause: some View {
        ScrollView {
        VStack(spacing:14) {
            Text(game.world?.save.name ?? "Paused").font(.largeTitle.bold())
            Text("World paused").font(.caption).foregroundStyle(mint)
            if !game.measuring {
                HStack {
                    Button("Photography",systemImage:"camera") { game.viewScene(.photo) }
                    Button("Cinematic",systemImage:"film") { game.viewScene(.cinema) }
                        .disabled(game.world?.safeForCinema != true)
                }
            }
            if let w = game.world, let p = w.selection?.hit,
               w.read(p).adjustable || w.read(p).shaped || w.read(p) == .sensor {
                Button("Inspect "+w.read(p).name,systemImage:"lightbulb") { game.panel = .fixture }
            } else if game.world?.save.terrain.kind == .laboratory {
                Text("Aim at an instrument, sensor or lamp and pause to inspect it.").font(.caption)
            }
            HStack {
                Button("Resume",systemImage:"play.fill") { game.resume() }
                Button("Settings",systemImage:"gear") { game.editOptions() }.disabled(game.measuring)
                Button("Sky",systemImage:"cloud.sun") { game.panel = .sky }.disabled(game.measuring)
                    Button(game.measuring ? "End validation" : "Save & exit") { game.leaveWorld() }
            }
            if let report = game.radianceReport { ShareLink("Export radiance JSON",item:report) }
            if !game.measuringRadiance && FileManager.default.fileExists(atPath:game.logs.path) { ShareLink("Export log",item:game.logs) }
            Text(game.stats).font(.caption2.monospaced()).multilineTextAlignment(.center)
        }
        }
    }
    var packs: some View {
        VStack(spacing:16) {
            Text("Surface library").font(.title.bold())
            if !game.pack.layers.isEmpty {
                Picker("Subpack",selection:Binding(get:{game.pack.selected},set:game.chooseLayer)) {
                    ForEach(game.pack.layers,id:\.self) { name in Text(name).tag(name) }
                }.pickerStyle(.menu)
            }
            ScrollView {
                Text(game.pack.report).font(.callout).textSelection(.enabled)
            }.frame(maxHeight:110)
            Text("Local .mcpack · PNG or TGA tiles up to 256 × 256 · 48 MiB archive limit").font(.caption)
            HStack {
                Button("Import pack",systemImage:"folder") { picking = true }
                Button("Restore originals") { game.original() }
                if FileManager.default.fileExists(atPath:game.logs.path) { ShareLink("Log",item:game.logs) }
            }
        }.frame(maxHeight:.infinity)
    }
}

private struct Inventory: View {
    @ObservedObject var game: Game
    @State private var query = ""
    @State private var category = "All"
    var body: some View {
        VStack {
            HStack {
                TextField("Find a block",text:$query).textFieldStyle(.roundedBorder)
                Picker("Filter",selection:$category) {
                    ForEach(["All","Plants","Terrain","Workshop"],id:\.self) { Text($0) }
                }.pickerStyle(.segmented)
            }
            Text("Choose a block for slot \((game.world?.save.player.slot ?? 0)+1)").font(.caption)
            Text("Aim at an RGB, spot or beam lamp and pause to adjust it.").font(.caption2).foregroundStyle(mint)
            ScrollView {
                LazyVGrid(columns:[GridItem(.adaptive(minimum:104))]) {
                    ForEach(Block.allCases,id:\.self) { b in
                        if b != .air && (category == "All" || b.group == category) &&
                            (query.isEmpty || b.name.localizedCaseInsensitiveContains(query)) {
                            Button {
                                if let world = game.world {
                                    let slot = world.save.player.slot
                                    world.save.player.slots[slot] = b
                                }
                                game.resume()
                            } label: {
                                VStack {
                                    Image(systemName:"cube.fill").foregroundStyle(b.tint).font(.title)
                                    Text(b.name).font(.caption)
                                }.frame(width:80,height:60)
                            }
                        }
                    }
                }
            }
        }
    }
}

private struct HUD: View {
    @ObservedObject var game: Game
    @State private var stick = CGSize.zero
    @State private var sprint = false
    private var size: CGFloat { CGFloat(game.options.size) }
    @ViewBuilder private func control<C: View>(_ id: Widget,_ bounds: CGSize,_ width: CGFloat,_ height: CGFloat,
                                             @ViewBuilder content: () -> C) -> some View {
        let spec = game.hud[id]
        if spec.visible {
            let left = id.mirror && game.options.left
            let scale = min(CGFloat(spec.scale),bounds.width/width,bounds.height/height)
            let dx = width*scale/2, dy = height*scale/2
            let x = limited(CGFloat(left ? 1-spec.x : spec.x)*bounds.width,dx,bounds.width-dx)
            let y = limited(CGFloat(spec.y)*bounds.height,dy,bounds.height-dy)
            content().scaleEffect(scale).opacity(spec.alpha).position(x:x,y:y)
        }
    }
    var body: some View {
        GeometryReader { proxy in
            let bounds = proxy.size
            ZStack {
                TouchArea(change:{ _,delta in
                    game.touching = true; game.activity()
                    game.pad.turn += SIMD2(Float(delta.x),-Float(delta.y))*(0.004*game.options.sensitivity)
                },release:{ _ in game.touching = false; game.activity() },doubleTap:game.hud[.pause].visible ? nil : { game.pause() })
                if let w = game.world {
                    status(w,bounds)
                    buttons(w,bounds)
                    control(.slots,bounds,390,42) { slots(w) }
                    control(.move,bounds,108*size,108*size) { movement }
                    control(.mine,bounds,44*size,44*size) { icon("minus.square.fill") { game.editBlock(false) } }
                    control(.place,bounds,44*size,44*size) { icon("plus.square.fill") { game.editBlock(true) } }
                    control(.jump,bounds,46*size,46*size) { hold("arrow.up",\.jump) }
                    control(.crouch,bounds,46*size,46*size) { hold("arrow.down",\.crouch) }
                }
                if !game.warning.isEmpty {
                    Text(game.warning).font(.caption2).padding(4).background(.black.opacity(0.6),in:Capsule())
                        .frame(maxWidth:bounds.width*0.65).position(x:bounds.width*0.5,y:bounds.height*0.18)
                        .allowsHitTesting(false)
                }
            }.foregroundStyle(.white)
        }
    }
    @ViewBuilder private func buttons(_ world: World,_ area: CGSize) -> some View {
        control(.pause,area,44*size,44*size) { icon("pause.fill") { game.pause() } }
        control(.view,area,44*size,44*size) {
            icon("person.crop.rectangle") { world.save.player.third.toggle(); game.cut += 1 }
        }
        if world.save.survival == nil {
            control(.flight,area,44*size,44*size) {
                icon(world.save.player.flying ? "airplane.circle.fill" : "airplane") {
                    world.save.player.flying.toggle(); world.save.player.velocity = 0
                    game.objectWillChange.send()
                }
            }
        }
        control(.sprint,area,44*size,44*size) {
            icon(sprint ? "hare.fill" : "hare") { sprint.toggle(); game.pad.sprint = sprint }
        }
        control(.inventory,area,44*size,44*size) {
            icon("square.grid.3x3.fill") { game.pause(); game.panel = .inventory }
        }
    }
    @ViewBuilder private func status(_ world: World,_ area: CGSize) -> some View {
        control(.held,area,132,22) {
            Text(world.save.player.slots[world.save.player.slot].name).font(.caption.bold())
                .lineLimit(1).frame(width:132).shadow(radius:2).allowsHitTesting(false)
        }
        if let life = world.save.survival {
            control(.meters,area,210,28) {
                Text("♥ \(Int(ceil(life.health)))   Food \(Int(ceil(life.hunger)))   Air \(Int(ceil(life.air)))   ·   \(life.tool.rawValue)")
                    .font(.caption.bold()).padding(4).background(.black.opacity(0.55),in:Capsule()).allowsHitTesting(false)
            }
        }
        if game.options.debug {
            control(.diagnostics,area,420,112) {
                Text(game.stats).font(.system(size:10,design:.monospaced)).padding(5)
                    .frame(width:410,alignment:.leading).background(.black.opacity(0.65)).allowsHitTesting(false)
            }
        }
    }
    private func slots(_ world: World) -> some View {
        HStack(spacing:3) {
            ForEach(0..<9,id:\.self) { i in
                let b = world.save.player.slots[i]
                Button { game.activity(); world.save.player.slot = i; game.objectWillChange.send() } label: {
                    Image(systemName:"cube.fill").font(.title3).foregroundStyle(b.tint)
                        .frame(width:39,height:36)
                        .background(.black.opacity(0.45),in:RoundedRectangle(cornerRadius:7))
                        .overlay(alignment:.bottomTrailing) {
                            if let life = world.save.survival {
                                Text("\(life.bag[b,default:0])").font(.caption2.bold()).shadow(radius:2)
                            }
                        }
                        .overlay(RoundedRectangle(cornerRadius:7).stroke(i==world.save.player.slot ? mint : .clear,lineWidth:1.5))
                }.accessibilityLabel("Slot \(i+1), "+b.name)
            }
        }.padding(3).background(.ultraThinMaterial,in:RoundedRectangle(cornerRadius:11))
    }
    var movement: some View {
        ZStack {
            Circle().fill(.black.opacity(0.38)).overlay(Circle().stroke(.white.opacity(0.38)))
            Circle().fill(.white.opacity(0.72)).frame(width:42*size).offset(stick)
        }.frame(width:108*size,height:108*size)
            .overlay(TouchArea(change:{ value,_ in
                game.activity()
                let x = value.x, y = value.y
                let norm = max(hypot(x,y),35*size)
                stick = CGSize(width:x/norm*32*size,height:y/norm*32*size)
                game.pad.walk = SIMD2(Float(x/norm),Float(-y/norm))
            },release:{ _ in stick = .zero; game.pad.walk = .zero }))
    }
    func icon(_ name: String,_ action: @escaping ()->Void) -> some View {
        Button(action:{ game.activity(); action() }) {
            Image(systemName:name).frame(width:40*size,height:40*size).background(.black.opacity(0.47),in:Circle())
        }
    }
    func hold(_ name: String,_ key: WritableKeyPath<Controls,Bool>) -> some View {
        Image(systemName:name).frame(width:46*size,height:46*size).background(.black.opacity(0.45),in:Circle())
            .overlay(TouchArea(change:{ _,_ in
                game.activity()
                game.pad[keyPath:key] = true
            },release:{ cancelled in
                if cancelled { game.pad.cancel(key) }
                else { game.pad[keyPath:key] = false }
            }))
    }
}
