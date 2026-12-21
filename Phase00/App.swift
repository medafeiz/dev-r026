import SwiftUI
import UIKit

@main
struct PhaseApp: App {
    var body: some Scene { WindowGroup { Panel() } }
}

final class StopFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false
    func stop() { lock.lock(); cancelled = true; lock.unlock() }
    func read() -> Bool { lock.lock(); defer { lock.unlock() }; return cancelled }
}

struct Panel: View {
    @Environment(\.scenePhase) private var phase
    @State private var config = Config()
    @State private var flag: StopFlag?
    @State private var status = "Ready · offscreen rendering"
    @State private var file: URL?
    private var running: Bool { flag != nil }
    private var bounce: Binding<Int> {
        Binding(get: { config.bounce }, set: { value in
            config.bounce = value
            if config.test != 9 { config.test = 5+value }
        })
    }

    var body: some View {
        NavigationStack {
            VStack(spacing:0) {
                Text(status)
                    .font(.system(.footnote,design:.monospaced))
                    .foregroundStyle(.mint).frame(maxWidth:.infinity,minHeight:68,alignment:.leading)
                    .padding(.horizontal).background(Color.black)
                Form {
                    Section("Single run") {
                        Picker("Traversal",selection:$config.backend) {
                            ForEach(backends.indices,id:\.self) { i in Text(backends[i]).tag(i) }
                        }.pickerStyle(.segmented)
                        Picker("Workload",selection:$config.test) {
                            ForEach(tests.indices,id:\.self) { i in Text("T0\(i+1) · \(tests[i])").tag(i+1) }
                        }.onChange(of:config.test) { _,t in
                            if (5...7).contains(t) { config.bounce = t-5 }
                            if t == 8 { config.scene = 5 }
                        }
                        Picker("Scene",selection:$config.scene) {
                            ForEach(scenes.indices,id:\.self) { i in Text(scenes[i]).tag(i+1) }
                        }.disabled(config.test == 8)
                        Picker("GI bounces",selection:bounce) {
                            ForEach(0...2,id:\.self) { i in Text("\(i)").tag(i) }
                        }.pickerStyle(.segmented)
                        if config.test == 9 { Text("20 minutes. Begin at nominal thermal state. Keep the app open.").font(.caption) }
                    }
                    Section("Shared settings") {
                        Picker("Resolution",selection:$config.resolution) {
                            ForEach(resolutions.indices,id:\.self) { i in
                                Text("\(resolutions[i].0) × \(resolutions[i].1)").tag(i)
                            }
                        }
                        Picker("World side",selection:$config.side) {
                            ForEach([32,64,96],id:\.self) { n in Text("\(n) voxels").tag(n) }
                        }
                        Picker("Ray distance",selection:$config.reach) {
                            ForEach([16,32,64,128,256],id:\.self) { n in Text("\(n)").tag(n) }
                        }
                        Picker("Lighting samples",selection:$config.spp) {
                            ForEach([1,2,4,8],id:\.self) { n in Text("\(n) spp").tag(n) }
                        }
                    }
                }.disabled(running)
                VStack {
                    Button("Automatic A/B/C · all scenes · T01–08") { start(true) }
                        .buttonStyle(.borderedProminent).disabled(running)
                    HStack {
                        Button("Start") { start(false) }.disabled(running)
                        Button("Stop",role:.destructive) { flag?.stop() }.disabled(!running)
                        Button("Reset") { config = Config(); file = nil; status = "Ready" }.disabled(running)
                        if let file { ShareLink("Export",item:file) }
                    }.buttonStyle(.bordered)
                }.padding(.vertical,10)
            }
            .navigationTitle("MedalightRT v1.2 Phase 00")
            .navigationBarTitleDisplayMode(.inline)
        }.onChange(of:phase) { _,value in
            if value != .active { flag?.stop() }
        }
    }

    private func start(_ auto: Bool) {
        let token = StopFlag(), settings = config
        flag = token
        status = "Preparing device and validating outputs…"
        file = nil
        UIApplication.shared.isIdleTimerDisabled = true
        DispatchQueue.global(qos:.userInitiated).async {
            do {
                let job = try Benchmark(settings,auto,{ message in
                    DispatchQueue.main.async { status = message }
                },token.read)
                job.run()
                let encoder = JSONEncoder()
                encoder.dateEncodingStrategy = .iso8601
                let root = FileManager.default.urls(for:.documentDirectory,in:.userDomainMask)[0]
                let url = root.appendingPathComponent("MedalightRT v1.2 Phase 00 \(UUID().uuidString).json")
                try encoder.encode(job.report).write(to:url,options:.atomic)
                let summary = job.report.state+" · \(job.report.rows.count) records"
                DispatchQueue.main.async { finish(summary,url) }
            } catch {
                let message = error.localizedDescription
                DispatchQueue.main.async { finish(message,nil) }
            }
        }
    }

    private func finish(_ message: String,_ url: URL?) {
        status = message
        file = url
        flag = nil
        UIApplication.shared.isIdleTimerDisabled = false
    }
}
