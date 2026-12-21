#if !targetEnvironment(simulator)
import Darwin
import Metal
import os
import simd

final class RadianceCache {
    struct SceneSample {
        let frame, phase, validAtSubmission: Int
        let epoch: UInt32
        let outside, hits, cold, fallback: UInt32
        let rgbSum: SIMD3<UInt32>
        var hitRate: Double? {
            let total = UInt64(hits)+UInt64(cold)
            return total == 0 ? nil : Double(hits)/Double(total)
        }
        var auditSignature: [UInt32] { [outside,hits,cold,rgbSum.x,rgbSum.y,rgbSum.z] }
    }
    struct Storage {
        let addresses, jobs, values: MTLBuffer
        let samples: Int
        var bytes: Int { addresses.allocatedSize + jobs.allocatedSize + values.allocatedSize }
    }

    let pipeline: MTLComputePipelineState
    let counters: MTLBuffer
    let sceneCounters: MTLBuffer
    private(set) var storage: Storage?
    private(set) var epoch: UInt32 = 1
    private(set) var available = 0
    private(set) var footprint = 0
    private(set) var lastGPU: Double?
    private(set) var completedUpdates = 0
    private(set) var occupied = 0
    private(set) var verified = 0
    private(set) var rejected = 0
    private(set) var secondBounce = 0
    private(set) var rays = 0
    private(set) var sceneSample: SceneSample?
    private(set) var samplingScene = false
    private(set) var inFlight = false
    private(set) var sweeps = 0
    private(set) var evictions = 0
    private(set) var lastReset = "uninitialized"
    private var cursor = 0
    private var next = 0.0
    private var nextMemory = 0.0
    private var recovery = 0.0
    private var previousHeadroom = 0
    private var reserve = 0
    private var light: SIMD4<Float>?
    private var environment: SIMD4<Float>?
    private var sources = [SceneEmitter]()
    private weak var world: World?

    init(_ device: MTLDevice, _ pipeline: MTLComputePipelineState) throws {
        self.pipeline = pipeline
        counters = try checked(device.makeBuffer(length: 32, options: .storageModeShared))
        sceneCounters = try checked(device.makeBuffer(length: 32, options: .storageModeShared))
        counters.label = "GI update counters"
    }

    func invalidate(_ reason: String) {
        // Float metadata carries the epoch exactly. Retire storage at wrap.
        if epoch == 0x00ff_ffff { storage = nil; epoch = 0 }
        epoch += 1
        cursor = 0
        occupied = 0
        sweeps = 0
        sceneSample = nil
        lastGPU = nil
        lastReset = reason
        next = 0
    }

    func release(_ reason: String = "inactive") {
        if storage != nil {
            evictions += 1
            invalidate(reason)
        }
        storage = nil
    }

    func releaseForPressure(now: Double) {
        release("memory_pressure")
        recovery = now + 10
    }

    private func sampleMemory(_ now: Double) {
        guard now >= nextMemory else { return }
        nextMemory = now + 1
        available = os_proc_available_memory()
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.stride)
        let capacity = Int(count)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: capacity) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        footprint = result == KERN_SUCCESS ? Int(clamping: info.phys_footprint) : 0
        let observedDrop = previousHeadroom == 0 ? 0 : max(0, previousHeadroom - available)
        reserve = max(128 << 20, min(512 << 20, max(observedDrop, reserve * 7 / 8)))
        previousHeadroom = available
    }

    func prepare(_ world: World, device: MTLDevice, now: Double, pressure: Bool, tier: Int,
                 topologyChanged: Bool, relight: Bool, sun: SIMD4<Float>, sky: SIMD4<Float>, lights: [SceneEmitter]) {
        if self.world !== world {
            release("world_changed")
            self.world = world
            light = nil
            environment = nil
            sources.removeAll(keepingCapacity: true)
        }
        sampleMemory(now)
        if pressure || available < reserve {
            releaseForPressure(now: now)
            return
        }
        if topologyChanged { release("room_geometry_changed") }
        let previousLight = light
        let previousSky = environment
        // The four explicit emitter slots may reorder with the view. Compare
        // the set and invalidate only on a changed source or exposed face.
        let used = lights.prefix(4)
        let sameSources = used.count == sources.count && used.allSatisfy { source in
            sources.contains { $0.center == source.center && $0.color == source.color && $0.direction == source.direction }
        }
        let settingsChanged = previousSky.map { $0.z != sky.z || $0.w != sky.w } ?? true
        let lightChanged = previousLight.map {
            abs($0.w - sun.w) > max(0.08, $0.w * 0.12) ||
                (sun.w > 0.08 && simd_distance(V3($0.x,$0.y,$0.z), V3(sun.x,sun.y,sun.z)) > 0.18)
        } ?? true
        let skyChanged = previousSky.map { abs($0.x - sky.x) > 0.10 || abs($0.y - sky.y) > 0.10 } ?? true
        if relight || settingsChanged || lightChanged || skyChanged || !sameSources {
            if !topologyChanged || storage != nil {
                invalidate(relight ? "transport_influence_changed" : "lighting_changed")
            }
            light = sun
            environment = sky
            sources = Array(used)
        }
        guard storage == nil, !inFlight, now >= recovery,
              RadianceGrid.tiles.allSatisfy({ world.chunks[$0] != nil }) else { return }
        let limit = RadianceGrid.allocationLimit(tier:tier,available:available,reserve:reserve,
                                                metal:device.currentAllocatedSize,workingSet:device.recommendedMaxWorkingSetSize)
        guard limit>0 else { return }
        storage = allocate(world, device, limit)
        if storage == nil { recovery = now + 10 }
    }

    private func allocate(_ world: World, _ device: MTLDevice, _ budget: Int) -> Storage? {
        var address = [UInt32](repeating: 0, count: RadianceGrid.slots)
        var jobs = [SIMD4<Int32>]()
        let lo = RadianceGrid.origin, side = RadianceGrid.size
        let end = lo &+ side
        for z in lo.z..<end.z {
            for y in lo.y..<end.y {
                for x in lo.x..<end.x {
                    let p = Cell(x,y,z), block = world.read(p)
                    guard block != .air, !block.cutout, !block.medium, !block.shaped, !block.metal else { continue }
                    for face in 0..<6 {
                        let neighbor = world.read(p &+ RadianceGrid.direction(face))
                        guard neighbor == .air || neighbor.cutout || neighbor.medium || neighbor.shaped,
                              let key = RadianceGrid.index(p, face) else { continue }
                        jobs.append(SIMD4(x,y,z,Int32(block.rawValue) * 8 + Int32(face)))
                        address[key] = UInt32(jobs.count)
                    }
                }
            }
        }
        guard !jobs.isEmpty else { return nil }
        let samples = jobs.count * RadianceGrid.samplesPerFace
        let tableBytes = address.count * MemoryLayout<UInt32>.stride
        let jobBytes = jobs.count * MemoryLayout<SIMD4<Int32>>.stride
        let valueBytes = samples * RadianceGrid.sampleStride
        guard valueBytes <= device.maxBufferLength,
              tableBytes + jobBytes + valueBytes <= budget,
              let table = device.makeBuffer(bytes: address, length: tableBytes, options: .storageModeShared),
              let list = device.makeBuffer(bytes: jobs, length: jobBytes, options: .storageModeShared),
              let values = device.makeBuffer(length: valueBytes, options: .storageModeShared) else { return nil }
        guard table.allocatedSize + list.allocatedSize + values.allocatedSize <= budget else { return nil }
        table.label = "Radiance face addresses"
        list.label = "Radiance surfaces"
        values.label = "Persistent diffuse radiance"
        memset(values.contents(), 0, valueBytes)
        return Storage(addresses: table, jobs: list, values: values, samples: samples)
    }

    func batch(now: Double, paths: Int) -> (first: Int, count: Int)? {
        guard let storage, !inFlight, now >= next else { return nil }
        let count = min(paths, storage.samples - cursor)
        guard count > 0 else { return nil }
        return (cursor, count)
    }

    func sampleScene(_ cb: MTLCommandBuffer, frame: Int, phase: Int) {
        samplingScene = true
        let submittedEpoch = epoch, valid = occupied
        cb.addCompletedHandler { [weak self, sceneCounters] command in
            let totals = sceneCounters.contents().load(as: SIMD4<UInt32>.self)
            let rgb = sceneCounters.contents().advanced(by:16).load(as: SIMD4<UInt32>.self)
            let sample = SceneSample(frame:frame,phase:phase,validAtSubmission:valid,epoch:submittedEpoch,
                                     outside:totals.x,hits:totals.y,cold:totals.z,fallback:totals.w,
                                     rgbSum:SIMD3(rgb.x,rgb.y,rgb.z))
            DispatchQueue.main.async {
                guard let self else { return }
                self.samplingScene = false
                if command.status == .completed && self.epoch == submittedEpoch { self.sceneSample = sample }
            }
        }
    }

    // Updates are frozen and all previous writes completed before this read.
    // Rendering may still read the same shared storage.
    func auditSnapshot() -> [String: Any]? {
        guard !inFlight, let storage else { return nil }
        let values = storage.values.contents().assumingMemoryBound(to: SIMD4<Float>.self)
        let jobs = storage.jobs.contents().assumingMemoryBound(to: SIMD4<Int32>.self)
        var checksum: UInt64 = 14695981039346656037
        var valid = 0
        var keys = [[String: Any]]()
        let stride = max(1,storage.samples/12)
        for i in 0..<storage.samples {
            let total = values[i*3], normal = values[i*3+1]
            guard normal.w == Float(epoch), total.w > 0 else { continue }
            valid += 1
            let job = jobs[i/4]
            let first = values[i*3+2]
            checksum = (checksum ^ UInt64(i%4)) &* 1099511628211
            for j in 0..<4 {
                checksum = (checksum ^ UInt64(UInt32(bitPattern:job[j]))) &* 1099511628211
                checksum = (checksum ^ UInt64(total[j].bitPattern)) &* 1099511628211
                checksum = (checksum ^ UInt64(first[j].bitPattern)) &* 1099511628211
                checksum = (checksum ^ UInt64(normal[j].bitPattern)) &* 1099511628211
            }
            if i%stride == 0 {
                keys.append(["cell":[job.x,job.y,job.z],"face":job.w&7,"material":job.w>>3,"tap":i%4,
                             "samples":total.w,"total":[total.x,total.y,total.z],"first":[first.x,first.y,first.z]])
            }
        }
        return ["epoch":epoch,"valid":valid,"evictions":evictions,
                "checksum":String(checksum,radix:16),"samples":keys]
    }

    func submit(_ cb: MTLCommandBuffer, now: Double, hz: Int, first: Int, count: Int) {
        guard let storage else { return }
        inFlight = true
        next = now + 1 / Double(hz)
        let submittedEpoch = epoch
        cb.addCompletedHandler { [weak self, counters] command in
            let done = command.status == .completed
            let elapsed = command.gpuEndTime - command.gpuStartTime
            let result = counters.contents().load(as: SIMD4<UInt32>.self)
            let transport = counters.contents().advanced(by: 16).load(as: SIMD4<UInt32>.self)
            DispatchQueue.main.async {
                guard let self else { return }
                self.inFlight = false
                guard submittedEpoch == self.epoch else { return }
                guard done else {
                    self.release("update_failed")
                    self.recovery = now + 10
                    return
                }
                self.cursor = (first + count) % storage.samples
                if self.cursor == 0 { self.sweeps += 1 }
                self.lastGPU = elapsed > 0 ? elapsed * 1000 : nil
                self.occupied = limited(self.occupied + Int(result.x) - Int(transport.y),0,storage.samples)
                self.verified += Int(result.y)
                self.rejected += Int(result.z)
                self.secondBounce += Int(result.w)
                self.rays += Int(transport.x)
                self.completedUpdates += 1
            }
        }
        cb.commit()
    }
}
#endif
