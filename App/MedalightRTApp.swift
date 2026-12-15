import SwiftUI
import UniformTypeIdentifiers
import AVFoundation

@main
struct MedalightRTApp: App {
    @StateObject private var game = Game()
    @Environment(\.scenePhase) private var phase
    var body: some Scene {
        WindowGroup {
            Root(game:game)
                .preferredColorScheme(.dark)
                .onAppear {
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
    @State private var config = Terrain()
    @State private var title = ""
    @State private var seed = ""
    @State private var custom = false
    var body: some View {
        ZStack {
            LinearGradient(colors:[Color(red:0.045,green:0.11,blue:0.16),Color(red:0.07,green:0.24,blue:0.26)],
                           startPoint:.topLeading,endPoint:.bottomTrailing).ignoresSafeArea()
            if game.world != nil {
                MetalView(game:game).id(game.session).ignoresSafeArea()
            }
            if let reason = game.suspension {
                VStack(spacing:12) {
                    Text("Rendering paused").font(.headline)
                    Text(reason).multilineTextAlignment(.center)
                    Text("Saving world. Will retry automatically.").font(.caption)
                    Button("Pause menu") { game.pause() }
                }.padding(24).background(.regularMaterial,in:RoundedRectangle(cornerRadius:18))
            }
            else if game.panel == .play { HUD(game:game) }
            else {
                if game.world != nil { Color.black.opacity(0.58).ignoresSafeArea() }
                VStack(spacing:8) {
                    if game.panel != .worlds && game.panel != .pause {
                        HStack {
                            Button("Back",systemImage:"chevron.left") { back() }
                            Spacer()
                            Text("MEDALIGHT  /  CREATIVE").font(.caption.bold()).tracking(2)
                        }
                    }
                    switch game.panel {
                    case .worlds: home
                    case .create: creation
                    case .pause: pause
                    case .settings: SettingsPanel(game:game)
                    case .packs: packs
                    case .inventory: Inventory(game:game)
                    case .play: EmptyView()
                    }
                    if !game.status.isEmpty { Text(game.status).font(.caption).foregroundStyle(.yellow).lineLimit(3) }
                }
                .padding(14).frame(maxWidth:960).buttonStyle(.bordered).tint(mint)
                .disabled(game.loading)
                if game.loading { ProgressView().padding().background(.regularMaterial,in:RoundedRectangle(cornerRadius:16)) }
            }
        }
        .fileImporter(isPresented:$picking,allowedContentTypes:[UTType(filenameExtension:"mcpack") ?? .data,.data]) {
            do { game.importPack(try $0.get()) } catch { game.note(error.localizedDescription) }
        }
    }
    func back() {
        if game.panel == .inventory { game.resume(); return }
        if game.panel == .settings {
            game.storeOptions()
            if let save = game.world?.save {
                game.start(save); game.pause()
                return
            }
        }
        game.status = ""
        game.panel = game.world == nil ? .worlds : .pause
    }
    var home: some View {
        HStack(spacing:32) {
            VStack(alignment:.leading,spacing:12) {
                Image(systemName:"cube.transparent.fill").font(.system(size:46)).foregroundStyle(mint)
                Text("MedalightRT").font(.system(size:34,weight:.black,design:.rounded))
                Text("CREATIVE   /   PHASE 1").tracking(3).font(.caption).foregroundStyle(mint)
                Button("Create world",systemImage:"plus") {
                    config = Terrain(); title = ""; seed = ""; custom = false; game.panel = .create
                }.buttonStyle(.borderedProminent).foregroundStyle(.black)
                HStack {
                    Button("Settings") { game.panel = .settings }
                    Button("Materials") { game.panel = .packs }
                }
            }
            VStack(alignment:.leading) {
                Text("Worlds").font(.title2.bold())
                ScrollView {
                    VStack(alignment:.leading,spacing:8) {
                        Button {
                            var scene = Terrain(); scene.kind = .observatory; scene.seed = 1
                            game.start(Save("The Observatory",scene))
                        } label: {
                            Label("New lighting test scene",systemImage:"sun.max.fill").frame(maxWidth:.infinity,alignment:.leading)
                        }
                        ForEach(game.worlds) { item in
                            Button { game.open(item.id) } label: {
                                VStack(alignment:.leading) {
                                    Text(item.name).bold()
                                    Text(item.detail).font(.caption).foregroundStyle(.white.opacity(0.8))
                                }.frame(maxWidth:.infinity,alignment:.leading).padding(4)
                            }
                        }
                    }
                }
            }.padding(18).background(.black.opacity(0.22),in:RoundedRectangle(cornerRadius:20))
        }
    }
    var creation: some View {
        Form {
            Section("New world") {
                TextField("World name",text:$title)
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
                    game.start(Save(title.isEmpty ? terrain.kind.rawValue.capitalized : title,terrain))
                }.disabled(!seed.isEmpty && Int32(seed)==nil)
            }
        }.scrollContentBackground(.hidden)
    }
    var pause: some View {
        VStack(spacing:14) {
            Text(game.world?.save.name ?? "Paused").font(.largeTitle.bold())
            Text("World paused").font(.caption).foregroundStyle(mint)
            HStack {
                Button("Resume",systemImage:"play.fill") { game.resume() }
                Button("Settings",systemImage:"gear") { game.panel = .settings }
                Button("Save & exit") { game.pause(); game.world = nil; game.panel = .worlds; game.refresh() }
            }
            if FileManager.default.fileExists(atPath:game.logs.path) { ShareLink("Export log",item:game.logs) }
            Text(game.stats).font(.caption2.monospaced()).multilineTextAlignment(.center)
        }
    }
    var packs: some View {
        VStack(spacing:16) {
            Text("Surface library").font(.title.bold())
            Text(game.pack.report)
            Text("Local .mcpack · PNG up to 256 × 256 · 24 MiB archive limit").font(.caption)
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
    @State private var drag = CGSize.zero
    @State private var sprint = false
    private var size: CGFloat { CGFloat(game.options.size) }
    var body: some View {
        GeometryReader { geo in
            ZStack {
                Rectangle().fill(.clear).contentShape(Rectangle())
                    .gesture(DragGesture(minimumDistance:0).onChanged { value in
                        let dx = Float(value.translation.width-drag.width), dy = Float(value.translation.height-drag.height)
                        game.pad.turn += SIMD2(dx,-dy)*(0.004*game.options.sensitivity)
                        drag = value.translation
                    }.onEnded { _ in drag = .zero })
                Image(systemName:"plus").font(.title3).shadow(radius:1).allowsHitTesting(false)
                if let world = game.world {
                    VStack {
                        HStack {
                            icon("pause.fill") { game.pause() }
                            icon("person.crop.rectangle") { world.save.player.third.toggle(); game.cut += 1 }
                            icon(world.save.player.flying ? "airplane.circle.fill" : "airplane") {
                                world.save.player.flying.toggle(); world.save.player.velocity = 0
                            }
                            icon(sprint ? "hare.fill" : "hare") { sprint.toggle(); game.pad.sprint = sprint }
                            Spacer()
                            Text(world.save.player.slots[world.save.player.slot].name).font(.caption.bold()).shadow(radius:2)
                            icon("square.grid.3x3.fill") { game.pause(); game.panel = .inventory }
                        }
                        if !game.warning.isEmpty { Text(game.warning).font(.caption2).padding(3).background(.black.opacity(0.6)) }
                        if game.options.debug {
                            Text(game.stats).font(.system(size:10,design:.monospaced)).padding(5)
                                .background(.black.opacity(0.65)).frame(maxWidth:.infinity,alignment:.leading).allowsHitTesting(false)
                        }
                        Spacer()
                        HStack(spacing:4) {
                            ForEach(0..<9,id:\.self) { i in
                                let b = world.save.player.slots[i]
                                Button { world.save.player.slot = i; game.objectWillChange.send() } label: {
                                    Image(systemName:"cube.fill").font(.title3).foregroundStyle(b.tint)
                                        .frame(width:min(39,geo.size.width*0.055),height:36)
                                        .background(.black.opacity(0.64),in:RoundedRectangle(cornerRadius:7))
                                        .overlay(RoundedRectangle(cornerRadius:7).stroke(i==world.save.player.slot ? mint : .clear,lineWidth:2))
                                }
                            }
                        }
                    }
                    HStack {
                        if game.options.left { actions; Spacer(); movement }
                        else { movement; Spacer(); actions }
                    }.frame(maxHeight:.infinity,alignment:.bottom).padding(.bottom,48)
                }
            }.padding(.horizontal,6).padding(.vertical,4).foregroundStyle(.white)
        }
    }
    var movement: some View {
        ZStack {
            Circle().fill(.black.opacity(0.38)).overlay(Circle().stroke(.white.opacity(0.38)))
            Circle().fill(.white.opacity(0.72)).frame(width:42*size).offset(stick)
        }.frame(width:108*size,height:108*size)
            .gesture(DragGesture(minimumDistance:0).onChanged { value in
                let x = value.translation.width, y = value.translation.height
                let norm = max(hypot(x,y),35*size)
                stick = CGSize(width:x/norm*32*size,height:y/norm*32*size)
                game.pad.walk = SIMD2(Float(x/norm),Float(-y/norm))
            }.onEnded { _ in stick = .zero; game.pad.walk = .zero })
    }
    func icon(_ name: String,_ action: @escaping ()->Void) -> some View {
        Button(action:action) {
            Image(systemName:name).frame(width:40*size,height:40*size).background(.black.opacity(0.47),in:Circle())
        }
    }
    func hold(_ name: String,_ key: WritableKeyPath<Controls,Bool>) -> some View {
        Image(systemName:name).frame(width:46*size,height:46*size).background(.black.opacity(0.45),in:Circle())
            .contentShape(Circle()).gesture(DragGesture(minimumDistance:0).onChanged { _ in
                game.pad[keyPath:key] = true
            }.onEnded { _ in game.pad[keyPath:key] = false })
    }
    var actions: some View {
        VStack {
            HStack { icon("minus.square.fill") { edit(false) }; hold("arrow.up",\.jump) }
            HStack { icon("plus.square.fill") { edit(true) }; hold("arrow.down",\.crouch) }
        }
    }
    func edit(_ place: Bool) {
        if let b = game.world?.interact(place:place) { game.audio.play(b); game.cut += 1 }
    }
}
