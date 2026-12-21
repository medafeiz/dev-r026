import SwiftUI

struct SettingsPanel: View {
    @ObservedObject var game: Game
    private var o: Options { game.options }
    private var cap: Features { game.features }
    private func binding<T>(_ path: WritableKeyPath<Options,T>) -> Binding<T> {
        Binding(get:{ game.options[keyPath:path] },set:{ game.options[keyPath:path] = $0 })
    }
    private func toggle(_ title: String,_ path: WritableKeyPath<Options,Bool>) -> some View {
        Toggle(title,isOn:binding(path))
    }
    private func count(_ title: String,_ path: WritableKeyPath<Options,Int>,_ bounds: ClosedRange<Int>) -> some View {
        Stepper("\(title)  \(o[keyPath:path])",value:binding(path),in:bounds)
    }
    private func slide(_ title: String,_ path: WritableKeyPath<Options,Float>,_ bounds: ClosedRange<Float>) -> some View {
        VStack(alignment:.leading) {
            Text("\(title)  \(o[keyPath:path],specifier:"%.2f")").font(.subheadline)
            Slider(value:binding(path),in:bounds)
        }
    }
    private func percent(_ title: String,_ path: WritableKeyPath<Options,Float>,_ maximum: Float) -> some View {
        VStack(alignment:.leading) {
            Text("\(title)  \(Int((100*o[keyPath:path]).rounded()))%").font(.subheadline)
            Slider(value:binding(path),in:0...maximum,step:0.01)
        }
    }
    private func choices(_ title: String,_ path: WritableKeyPath<Options,Int>,_ names: [String],_ values: [Int] = []) -> some View {
        Picker(title,selection:binding(path)) {
            ForEach(names.indices,id:\.self) { i in Text(names[i]).tag(values.isEmpty ? i : values[i]) }
        }
    }
    private func samples(_ path: WritableKeyPath<Options,Float>,_ spec: Bool) -> some View {
        Picker("Samples / pixel",selection:binding(path)) {
            ForEach(Options.rates.filter { !spec || $0<=8 },id:\.self) { rate in
                Text(rate.formatted()).tag(rate)
            }
        }
    }
    var body: some View {
        Form {
            Section("Graphics") {
                Picker("Preset",selection:Binding(get:{o.preset},set:selectPreset)) {
                    ForEach(Preset.allCases,id:\.self) { Text($0.rawValue).tag($0) }
                }.pickerStyle(.segmented)
                Text("\(cap.hardware ? "Hardware RT" : "Raster only") · Metal 4 \(cap.metal4 ? "available" : "unavailable") · MetalFX denoise \(cap.denoising ? "available" : "unavailable")")
                    .font(.caption)
                if !o.rt || !cap.hardware {
                    Text("Raster uses one transparent layer, approximate water depth and sky reflections. Offscreen reflections and layered refraction require RT.")
                        .font(.caption)
                }
                if o.preset == .custom {
                    LookLibrary(game:game)
                    presentation
                    lighting
                    appearance
                } else {
                    Text("\(o.output)p · \(o.rt && cap.hardware ? "Hybrid" : "Raster") · \(o.distance) chunks. Choose Custom to adjust individual effects.")
                        .font(.footnote)
                }
            }
            Section("Play") {
                slide("Horizontal field of view",\.fov,50...110)
                slide("Look sensitivity",\.sensitivity,0.3...3)
                slide("Control size",\.size,0.7...1.4)
                toggle("Left-handed layout",\.left)
                toggle("Sound",\.sound)
                Toggle("Cinematic view after 30 seconds idle",isOn:$game.autoCinema)
                toggle("Performance overlay",\.debug)
                DisclosureGroup("Physical keyboard") {
                    Text("WASD moves. Drag or use the arrows to look. Hold Shift to sprint, Space to jump or rise, and C to crouch or descend.")
                    Text("Q breaks and R places. E opens inventory. V changes view. F toggles creative flight. Escape leaves the camera or pauses play.")
                }
                HUDSettings(game:game)
            }
            if cap.hardware {
                Section("Observatory radiance cache") {
                    Picker("GI update target",selection:Binding(get:{o.radianceRate ?? 0},set:{game.options.radianceRate = $0})) {
                        ForEach(RadianceGrid.rates,id:\.self) { hz in
                            Text(hz == 0 ? "Adaptive" : "\(hz) Hz").tag(hz)
                        }
                    }
                    Picker("Capacity ceiling",selection:Binding(get:{o.radianceCapacityMiB ?? 512},set:{game.options.radianceCapacityMiB = $0})) {
                        ForEach(RadianceGrid.tiersMiB,id:\.self) { value in Text("\(value) MiB").tag(value) }
                    }
                }
            }
        }.scrollContentBackground(.hidden).buttonStyle(.automatic)
    }
    private func selectPreset(_ preset: Preset) {
        if preset == .custom { game.options.preset = preset; return }
        game.options = o.applyingGraphics(.profile(preset))
    }
    @ViewBuilder private var presentation: some View {
        DisclosureGroup("Display & performance") {
            choices("Output",\.output,["720p","1080p"],[720,1080])
            Picker("Upscaling",selection:binding(\.scaling)) {
                ForEach(Scaling.allCases,id:\.self) { m in
                    Text(m.rawValue).tag(m).disabled(m == .spatial && !cap.spatial || m == .temporal && !cap.temporal)
                }
            }
            if !cap.spatial || !cap.temporal { Text("Disabled scalers are unsupported on this GPU.").font(.caption) }
            if o.scaling != .off {
                Picker("Internal quality",selection:binding(\.quality)) {
                    ForEach(Quality.allCases,id:\.self) { Text($0.rawValue).tag($0) }
                }
                toggle("Dynamic resolution",\.dynamic)
            }
            choices("Rendered FPS",\.fps,["20","30","40","60","90","120","Uncapped"],Options.caps)
            toggle("MetalFX frame interpolation",\.interpolate).disabled(!cap.interpolation)
            Text(cap.interpolation ? "Keeps interpolation on by limiting rendered FPS to half the display rate. Adds latency." :
                "Requires iOS 26 and MetalFX interpolation support.").font(.caption)
            toggle("Extended dynamic range",\.hdr).disabled(!cap.edr)
            if !cap.edr { Text("No display headroom for HDR.").font(.caption) }
            count("Full terrain · chunks",\.distance,2...16)
            Stepper("Simulation · \(o.detail.simulation)",value:Binding(get:{o.detail.simulation},
                set:{game.options.simulationChunks = $0}),in:1...o.distance)
            Stepper("Ray geometry · \(o.detail.ray)",value:Binding(get:{o.detail.ray},
                set:{game.options.rayChunks = $0}),in:o.distance...20)
            Stepper("Horizon · \(o.detail.horizon)",value:Binding(get:{o.detail.horizon},
                set:{game.options.horizonChunks = $0}),in:o.detail.ray...26)
            Text("Detailed terrain is always available to rays. Distant terrain uses coarser surfaces. The horizon includes the full ray range.").font(.caption)
            toggle("Proactive thermal pacing",\.automatic)
            Text("Proactive mode caps at 30 FPS in fair heat. Serious heat caps at 20 FPS even in manual mode. Critical heat saves and pauses until safe.").font(.caption)
        }
    }
    @ViewBuilder private var lighting: some View {
        toggle("Hardware ray tracing",\.rt).disabled(!cap.hardware)
        if !cap.hardware { Text("Requires Apple9 or newer with ray tracing support.").font(.caption) }
        if o.rt && cap.hardware {
            toggle("Path-traced primary rays",\.path)
            DisclosureGroup("Indirect diffuse light") {
                toggle("Ray-traced GI",\.gi)
                if o.gi {
                    Text("Diffuse bounces  2")
                    samples(\.giSPP,false)
                    Toggle("Fixed foveated GI",isOn:Binding(get:{o.peripheralGI == true},
                        set:{game.options.peripheralGI = $0}))
                    Text("Halves diffuse sample density near screen edges, down to 0.25. Keeps the center, textures, depth and motion at their selected quality. Compute shading only. Hardware rate maps \(cap.variableRasterization ? "available" : "unavailable").")
                        .font(.caption)
                    choices("Resolution",\.giDiv,["Full","Half","Quarter"],[1,2,4])
                    if !o.path && (o.history == 0 || o.history >= 4) {
                        Picker("Stable GI refresh",selection:Binding(get:{o.giPeriod},
                            set:{game.options.giRefresh = $0})) {
                            Text("100%").tag(1)
                            Text("50%").tag(2)
                            Text("25%").tag(4)
                        }
                        Text("Applies to stable primary samples. Each fresh visit keeps its sample count. Fractional rates stay at or above one visit per four rendered frames. Changes and noisy surfaces refresh sooner.")
                            .font(.caption)
                    }
                    slide("Range",\.giRange,1...256)
                    percent("GI Intensity",\.intensity,3)
                    Text("100% is calibrated. Higher values enhance indirect light.").font(.caption)
                }
                toggle("Adaptive sampling",\.adaptive)
                Toggle("Automatic history",isOn:Binding(get:{o.history==0},set:{game.options.history = $0 ? 0 : 12}))
                if o.history != 0 { count("History frames",\.history,1...64) }
            }
            DisclosureGroup("Reflections & transmission") {
                toggle("Glossy reflections",\.reflections)
                if o.reflections {
                    count("Reflection bounces",\.specBounces,1...4)
                    samples(\.specSPP,true)
                    choices("Resolution",\.specDiv,["Full","Half","Quarter"],[1,2,4])
                    slide("Range",\.specRange,1...256)
                    slide("Roughness cutoff",\.cutoff,0...1)
                }
                toggle("Refractive interfaces",\.transmission)
                if o.transmission {
                    count("Interface limit",\.interfaces,2...8)
                    choices("Caustics",\.caustics,["Off","Approximation","Ray-traced"])
                }
            }
            DisclosureGroup("Shadows & occlusion") {
                percent("Shadow Strength",\.shadowStrength,1)
                Text("Artistic control for daylight sky fill. Direct sunlight and lamps are unchanged.").font(.caption)
                toggle("Ray-traced shadows",\.shadows)
                if o.shadows {
                    count("Shadow samples",\.shadowSPP,1...8)
                    slide("Shadow distance",\.shadowRange,1...256)
                    slide("Sun diameter in degrees",\.sunSize,0...5)
                    toggle("Colored shadows",\.colored)
                }
                if o.gi { Text("GI already accounts for ambient visibility. Turn it off to use separate AO.").font(.caption) }
                else {
                    toggle("Ray-traced AO",\.ao)
                    if o.ao { slide("AO radius",\.radius,0.1...10); count("AO samples",\.aoSPP,1...8) }
                }
            }
        }
    }
    @ViewBuilder private var appearance: some View {
        DisclosureGroup("Sky & lens") {
            percent("Night Environment Brightness",\.nightBrightness,1)
            choices("Clouds",\.clouds,["Off","Voxel","Volumetric"])
            toggle("Volumetric lighting and fog",\.fog)
            toggle("Automatic daylight exposure",\.autoExposure)
            if !o.autoExposure { slide("Exposure",\.exposure,0.1...8) }
            choices("Tone curve",\.tone,["Filmic","Reinhard","Exponential"])
            slide("Output sharpening",\.sharpening,0...1)
            slide("Contrast",\.contrast,0.7...1.3)
            toggle("Bloom",\.bloom)
            toggle("Motion blur",\.motion)
            toggle("Depth of field",\.focus)
            toggle("Vignette",\.vignette)
            toggle("Film grain",\.grain)
        }
        DisclosureGroup("Surfaces") {
            toggle("Normal mapping",\.normals)
            toggle("Parallax mapping",\.parallax)
            toggle("Linear filtering instead of nearest",\.linear)
            toggle("Mipmaps",\.mip)
            if o.mip && o.linear { choices("Anisotropy",\.aniso,["1×","2×","4×","8×"],[1,2,4,8]) }
        }
    }
}
