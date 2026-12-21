import Foundation

enum Preset: String, Codable, CaseIterable { case low = "Low", medium = "Medium", high = "High", ultra = "Ultra", custom = "Custom" }
enum Scaling: String, Codable, CaseIterable { case off = "Off", spatial = "MetalFX Spatial", temporal = "MetalFX Temporal" }
enum Quality: String, Codable, CaseIterable {
    case native = "Native", quality = "Quality", balanced = "Balanced", performance = "Performance", ultra = "Ultra Performance"
    var scale: Float {
        switch self {
        case .native: return 1
        case .quality: return 2/3
        case .balanced: return 0.58
        case .performance: return 0.5
        case .ultra: return 1/3
        }
    }
}
struct Options: Codable, Equatable {
    var preset = Preset.custom
    var rt = true, path = false, gi = true, reflections = true, transmission = true, shadows = true, ao = false
    var bounces = 2, giSPP: Float = 1, giDiv = 2, giRange: Float = 48, intensity: Float = 1
    var history = 0, adaptive = false
    var specBounces = 1, specSPP: Float = 1, specDiv = 2, specRange: Float = 64, cutoff: Float = 0.55
    var interfaces = 4, caustics = 1
    var shadowSPP = 1, shadowRange: Float = 64, sunSize: Float = 0.53, colored = true
    var radius: Float = 2, aoSPP = 2
    var scaling = Scaling.spatial, quality = Quality.performance, output = 1080, dynamic = false, interpolate = true
    var fps = 30, distance = 4, automatic = true, debug = false
    // Missing keys migrate old saves and named presets without changing their full-detail radius.
    var simulationChunks: Int?, rayChunks: Int?, horizonChunks: Int?
    var peripheralGI: Bool?
    var usesPeripheralGI: Bool { rt && gi && peripheralGI == true && giSPP>0.25 }
    // Optional so older worlds and named looks retain their selected SPP.
    var giRefresh: Int?
    var radianceRate: Int?
    var radianceCapacityMiB: Int?
    var giPeriod: Int {
        guard rt && gi && !path && (history == 0 || history >= 4) else { return 1 }
        return giRefresh ?? 1
    }
    var detail: DetailRanges { DetailRanges(self) }
    var fog = false, clouds = 1, autoExposure = true, exposure: Float = 1, tone = 0
    // Optional storage keeps pre-1.1.2 options and named looks decodable.
    var nightAmount: Float?
    var shadowAmount: Float?
    var shadowStrength: Float {
        get { shadowAmount ?? 0.8 }
        set { shadowAmount = limited(newValue,0,1) }
    }
    var nightBrightness: Float {
        get { nightAmount ?? 0.25 }
        set { nightAmount = limited(newValue,0,1) }
    }
    func environmentScale(day: Float) -> Float {
        1 + (4*nightBrightness-1)*(1-day)
    }
    var sharpeningAmount: Float?, contrastAmount: Float?
    var sharpening: Float {
        get { sharpeningAmount ?? 0.22 }
        set { sharpeningAmount = limited(newValue,0,1) }
    }
    var contrast: Float {
        get { contrastAmount ?? 1 }
        set { contrastAmount = limited(newValue,0.7,1.3) }
    }
    var bloom = true, motion = false, focus = false, vignette = true, grain = false, hdr = false
    var normals = true, parallax = false, linear = false, mip = true, aniso = 1
    var fov: Float = 85, sensitivity: Float = 1, size: Float = 1, left = false, sound = true
    static let rates: [Float] = [0.25,0.5,1,2,4,8,16]
    static let caps = [20,30,40,60,90,120,0]
    static func profile(_ preset: Preset) -> Options {
        var o = Options()
        o.preset = preset
        switch preset {
        case .low:
            o.rt = false; o.output = 720; o.distance = 3; o.bloom = false; o.clouds = 0
            o.scaling = .off; o.quality = .native
        case .medium:
            o.output = 720; o.giDiv = 4; o.specDiv = 4; o.clouds = 2
        case .high, .custom: o.clouds = 2
        case .ultra:
            o.specBounces = 2; o.shadowSPP = 2; o.giDiv = 1; o.distance = 6
            o.quality = .balanced; o.scaling = .temporal; o.fog = true; o.clouds = 2
        }
        return o
    }
    static func restore(_ data: Data?) -> Options {
        guard let data, var o = try? JSONDecoder().decode(Self.self,from:data),
              (1...8).contains(o.bounces), (1...4).contains(o.specBounces),
              rates.contains(o.giSPP), rates.dropLast().contains(o.specSPP),
              [1,2,4].contains(o.giDiv), [1,2,4].contains(o.specDiv),
              [1,2,4].contains(o.giRefresh ?? 1),
              (2...8).contains(o.interfaces), (1...8).contains(o.shadowSPP), (1...8).contains(o.aoSPP),
              (2...16).contains(o.distance), (1...16).contains(o.simulationChunks ?? 3),
              (2...20).contains(o.rayChunks ?? 7), (2...26).contains(o.horizonChunks ?? 14),
              [720,1080].contains(o.output), caps.contains(o.fps),
              [1,2,4,8].contains(o.aniso), (50...110).contains(o.fov), (0.3...3).contains(o.sensitivity),
              (0.7...1.4).contains(o.size), (0...64).contains(o.history), (0...1).contains(o.cutoff),
              (0...4).contains(o.intensity), (0...5).contains(o.sunSize), (0.1...10).contains(o.radius),
              (0...1).contains(o.shadowStrength), (0...1).contains(o.nightBrightness), (0...1).contains(o.sharpening), (0.7...1.3).contains(o.contrast),
              (0.1...8).contains(o.exposure), [o.giRange,o.specRange,o.shadowRange].allSatisfy({ (1...256).contains($0) }),
              [o.caustics,o.clouds,o.tone].allSatisfy({ (0...2).contains($0) }) else { return .profile(.low) }
        // Retain other choices from legacy transport settings.
        o.migrateTransport()
        return o
    }
    mutating func migrateTransport() {
        if (1...8).contains(bounces) { bounces = 2 }
        if (3...4).contains(intensity) { intensity = 3 }
    }
    mutating func constrain(hardware: Bool) {
        rt = rt && hardware
        bounces = 2
        if !rt { path = false; gi = false; reflections = false; transmission = false; shadows = false; ao = false }
        if !transmission { caustics = 0 }
        if gi { ao = false }
    }
}

struct GraphicsChange {
    let id = UUID()
    let before: Options
    let after: Options
    var samplerChanged: Bool {
        before.linear != after.linear || before.aniso != after.aniso || before.mip != after.mip
    }
}
