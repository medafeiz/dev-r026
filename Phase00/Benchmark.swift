import Foundation
import Metal

let resolutions = [(392,180),(782,360),(1174,540),(1566,720),(2348,1080)]
let scenes = ["Dense","Sparse","Caves","Outdoor","Edits"]
let backends = ["A · Metal","B · DDA","C · Masks"]
let tests = ["Closest","Visibility","Primary","Diffuse","Direct","One bounce","Two bounces","Rebuild","20 min"]
struct Config: Codable {
    var backend = 0, scene = 4, resolution = 1, reach = 64, side = 64
    var test = 7, bounce = 2, spp = 1
}

struct Row: Codable {
    let timestamp = Date()
    let scene, test, backend, round, width, height, side, reach, bounces, spp: Int
    let occupied, triangles, sharedBytes, backendBytes, scratchBytes: Int
    let buildMS: Double
    let stage: String
    let thermalStart: Int
    var thermalEnd = 0
    var elapsedMS = 0.0
    var samples = 0
    var submitted = 0, completed = 0
    var gpuMedianMS, gpuP95MS, cpuMedianMS, cpuP95MS, fps, raysPerGPUSecond: Double?
    var updateMedianMS, updateP95MS, speedup, reductionPercent: Double?
    var editMS: [Double]?
    var maxRGBError = 0.0, meanRGBError = 0.0
    var differentPixels = 0
    var probesPassed = 0
    var verifiedEdgeTies = 0
}

struct Report: Encodable {
    let title = "MedalightRT v1.2 Phase 00"
    let source = Bundle.main.object(forInfoDictionaryKey:"BenchmarkSHA") as? String ?? "local"
    let device: String
    let os = ProcessInfo.processInfo.operatingSystemVersionString
    let config: Config
    let automatic: Bool
    var rows = [Row]()
    var state = "Running"
}

private func percentile(_ values: [Double],_ fraction: Double) -> Double? {
    guard !values.isEmpty else { return nil }
    return values.sorted()[Int(ceil(Double(values.count)*fraction))-1]
}
private var thermal: Int { ProcessInfo.processInfo.thermalState.rawValue }

final class Benchmark {
    let config: Config
    let gpu: GPU
    let progress: (String) -> Void
    let stopped: () -> Bool
    var report: Report
    let width, height: Int

    init(_ c: Config,_ auto: Bool,_ progress: @escaping (String) -> Void,
         _ stopped: @escaping () -> Bool) throws {
        config = c
        let (x,y) = resolutions[c.resolution]
        width = x
        height = y
        let engine = try GPU(x,y)
        gpu = engine
        self.progress = progress
        self.stopped = stopped
        report = Report(device:engine.device.name,config:c,automatic:auto)
    }

    private func check() throws {
        if stopped() { throw Failure("Stopped") }
        if thermal == ProcessInfo.ThermalState.critical.rawValue { throw Failure("Critical thermal state") }
    }

    private func row(_ w: World,_ p: Params,_ b: Int,_ round: Int,_ r: Resources,_ stage: String) -> Row {
        Row(scene:Int(p.size.w),test:Int(p.run.x),backend:b,round:round,width:width,height:height,
            side:w.n,reach:config.reach,bounces:Int(p.run.z),spp:Int(p.run.w),occupied:w.occupied,
            triangles:w.faces.count*2,sharedBytes:gpu.sharedBytes+r.faces.allocatedSize,
            backendBytes:r.backendBytes,scratchBytes:r.scratchBytes,buildMS:r.buildMS,
            stage:stage,thermalStart:thermal)
    }

    // Drain once per group. No per-frame CPU result inspection or ray atomics.
    private func batch(_ w: World,_ p: Params,_ b: Int,_ r: Resources,_ full: Bool,
                       _ frames: Int,_ rays: Int,_ data: inout Row) throws {
        var times = [Double](), cpu = [Double]()
        let start = now()
        var left = frames
        while left > 0 {
            try check()
            try autoreleasepool {
                var commands = [MTLCommandBuffer]()
                for _ in 0..<min(8,left) {
                    let a = now()
                    let cb = try gpu.submit(p,b,r,w.faces.count,full:full)
                    cpu.append(now()-a)
                    commands.append(cb)
                    data.submitted += rays
                }
                try gpu.finish(commands[commands.count-1])
                for cb in commands {
                    guard cb.status == .completed else { throw Failure("GPU frame failed") }
                    let dt = (cb.gpuEndTime-cb.gpuStartTime)*1000
                    if cb.gpuStartTime > 0 && dt > 0 { times.append(dt) }
                    data.completed += rays
                }
                left -= commands.count
            }
        }
        data.samples = frames
        data.elapsedMS = now()-start
        data.thermalEnd = thermal
        data.cpuMedianMS = percentile(cpu,0.5)
        data.cpuP95MS = percentile(cpu,0.95)
        if full { data.fps = 1000*Double(frames)/data.elapsedMS }
        if times.count == frames {
            data.gpuMedianMS = percentile(times,0.5)
            data.gpuP95MS = percentile(times,0.95)
            data.raysPerGPUSecond = Double(data.completed)*1000/times.reduce(0,+)
        }
    }

    private func validate(_ w: World,_ p: Params,_ label: String) throws -> [Int] {
        let probesIn = probes(w)
        let truth = probesIn.map { reference(w,$0) }
        var baseline = [V](), counts = [Int]()
        for b in 0..<3 {
            try check()
            progress("\(label) · validating \(backends[b])")
            try autoreleasepool {
                let r = try gpu.build(w,b)
                try gpu.validateProbes(w,b,r,probesIn,truth)
                var result = row(w,p,b,0,r,"validation")
                result.probesPassed = probesIn.count*2
                if p.run.x != 8 {
                    if b == 0 { try gpu.prepare(p,r,w.faces.count) }
                    try gpu.finish(gpu.submit(p,b,r,w.faces.count))
                    let values = gpu.values(p.pixels)
                    if b == 0 { baseline = Array(values) }
                    var rays = 0
                    for (i,v) in values.enumerated() {
                        let a = baseline[i]
                        guard v.x.isFinite && v.y.isFinite && v.z.isFinite && v.w.isFinite else {
                            throw Failure("\(label) nonfinite output at \(i)")
                        }
                        if p.run.x <= 4 {
                            if !match(v,a,p.run.x) {
                                guard p.run.x != 2, edgeAgreement(w,try gpu.readProbe(i),v,a) else {
                                    throw Failure("\(label) \(backends[b]) pixel \(i) \(v) vs A \(a)")
                                }
                                result.verifiedEdgeTies += 1
                            }
                            rays += 1
                        } else {
                            rays += Int(v.w)
                            let error = Double(max(abs(v.x-a.x),max(abs(v.y-a.y),abs(v.z-a.z))))
                            result.maxRGBError = max(result.maxRGBError,error)
                            result.meanRGBError += error/Double(p.pixels)
                            if error > 0.002 { result.differentPixels += 1 }
                        }
                    }
                    counts.append(rays)
                    guard result.meanRGBError <= 0.0001 && result.differentPixels*10000 <= p.pixels else {
                        throw Failure("\(label) \(backends[b]) RGB error \(result.meanRGBError), \(result.differentPixels) outliers")
                    }
                }
                result.thermalEnd = thermal
                report.rows.append(result)
            }
        }
        return counts
    }

    private func updates(_ initial: World,_ p: Params,_ b: Int,_ round: Int) throws {
        var w = initial
        let addr = w.index(w.edit)
        var r = try gpu.build(w,b)
        var result = row(w,p,b,round,r,"editPair")
        var times = [Double]()
        for j in 0..<14 {
            try check()
            try autoreleasepool {
                let start = now()
                w.cells[addr] = j%2 == 0 ? 4 : 0
                w.extract()
                r = try gpu.build(w,b)
                if j >= 2 { times.append(now()-start) }
            }
        }
        result.samples = times.count
        result.editMS = times
        result.elapsedMS = times.reduce(0,+)
        result.updateMedianMS = percentile(times,0.5)
        result.updateP95MS = percentile(times,0.95)
        result.thermalEnd = thermal
        report.rows.append(result)
    }

    private func measure(_ w: World,_ p: Params,_ b: Int,_ round: Int,_ count: Int,_ label: String) throws {
        let r = try gpu.build(w,b)
        let sustained = p.run.x == 9
        let stages = p.run.x <= 4 ? ["traversal"] : (sustained ? ["frame"] : ["lighting","frame"])
        for stage in stages {
            let full = stage == "frame"
            var warm = row(w,p,b,round,r,stage)
            try batch(w,p,b,r,full,4,count,&warm)
            if sustained && thermal != 0 { throw Failure("Cool to nominal and restart T09") }
            let start = now()
            repeat {
                var result = row(w,p,b,round,r,stage)
                try batch(w,p,b,r,full,sustained ? 32 : 24,count,&result)
                report.rows.append(result)
                let ms = result.gpuMedianMS.map { String(format:"%.2f ms GPU",$0) } ?? "GPU time unavailable"
                let fps = result.fps.map { String(format:" · %.1f FPS",$0) } ?? ""
                let timer = sustained ? " · \(Int((now()-start)/1000))/1200 s" : ""
                progress("\(label) · \(backends[b]) · \(stage)\n\(ms)\(fps) · thermal \(thermal)\(timer)")
            } while sustained && now()-start < 1_200_000
        }
    }

    private func compare(_ start: Int) {
        for i in start..<report.rows.count {
            let item = report.rows[i]
            guard let ms = item.gpuMedianMS,
                  let base = report.rows[start...].first(where: { $0.backend == 0 && $0.stage == item.stage })?.gpuMedianMS else { continue }
            report.rows[i].speedup = base/ms
            report.rows[i].reductionPercent = (1-ms/base)*100
        }
    }

    private func workload(_ scene: Int,_ t: Int) throws {
        try check()
        let label = "S\(scene) · T0\(t)"
        let w = World(config.side,scene)
        let depth = t == 9 ? config.bounce : (5...7).contains(t) ? t-5 : 0
        let p = Params(size:U(UInt32(width),UInt32(height),UInt32(w.n),UInt32(scene)),
                       run:U(UInt32(t),UInt32(config.reach),UInt32(depth),UInt32((5...7).contains(t) || t == 9 ? config.spp : 1)))
        let counts = try validate(w,p,label)
        if t == 8 {
            _ = try validate(World(w.n,5,changed:true),p,label+" added")
            var removed = World(w.n,5,changed:true)
            let address = removed.index(removed.edit)
            removed.cells[address] = 0
            removed.extract()
            _ = try validate(removed,p,label+" removed")
        }
        let auto = report.automatic
        for round in 0..<(auto ? 3 : 1) {
            let start = report.rows.count
            for slot in 0..<(auto ? 3 : 1) {
                try check()
                let b = auto ? (slot+round+scene+t)%3 : config.backend
                progress("\(label) · \(backends[b]) · round \(round+1)")
                try autoreleasepool {
                    if t == 8 { try updates(w,p,b,round+1) }
                    else { try measure(w,p,b,round+1,counts[b],label) }
                }
            }
            if auto { compare(start) }
        }
    }

    func run() {
        do {
            if report.automatic {
                for scene in 1...5 {
                    for t in 1...(scene == 5 ? 8 : 7) {
                        try autoreleasepool { try workload(scene,t) }
                    }
                }
            } else {
                if config.test == 9 && thermal != 0 { throw Failure("Start T09 at nominal thermal state") }
                try workload(config.test == 8 ? 5 : config.scene,config.test)
            }
            report.state = "Complete"
        } catch { report.state = error.localizedDescription }
    }
}
