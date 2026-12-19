import MetalKit
import simd

struct RenderFailure: LocalizedError {
    var errorDescription: String?
    init(_ reason: String) { errorDescription = reason }
}
func checked<T>(_ value: T?,_ reason: String = "GPU memory allocation failed") throws -> T {
    guard let value else { throw RenderFailure(reason) }
    return value
}

final class Batch {
    let vertices: MTLBuffer
    let count: Int
    #if !targetEnvironment(simulator)
    var blas: MTLAccelerationStructure?
    #endif
    init(_ d: MTLDevice, _ data: [V4]) throws {
        count = data.count
        vertices = try checked(d.makeBuffer(bytes:data,length:data.count*16,options:.storageModeShared))
    }
}

final class Geometry {
    // Outside the legal terrain domain. Dynamic bodies share a separate
    // primitive structure so moving joints never dirty a terrain BLAS.
    private let actors = Tile(Int32.max,Int32.max)
    private let outer = Tile(Int32.max,0)
    private var distant: Batch?
    private let terrainQueue = DispatchQueue(label:"Medalight.horizon",qos:.utility)
    private var cache = HorizonCache()
    private var building = false
    private var nextRing: (HorizonRequest,HorizonMesh)?
    private var currentRing: HorizonRequest?
    private(set) var proxyCount = 0
    private(set) var fillingAcceleration = false
    private var actorTime = -1.0
    private var ranges = ActorRanges(), lastRanges = ActorRanges()
    private var lastActors: MTLBuffer?
    private var showedPlayer = false
    var meshes: [Tile:Batch] = [:]
    var invalid = true
    #if !targetEnvironment(simulator)
    var scene: MTLAccelerationStructure?
    private var sceneResources: [MTLResource] = []
    private var instanceTable: MTLBuffer?
    private var tableAllocations = 0, tableHits = 0
    private var scratch: MTLBuffer?
    private var trimScratch = false
    private var builds = 0, scratchAllocations = 0, scratchHits = 0
    var buildReport: String {
        "AS builds \(builds) · scratch allocated \(scratchAllocations) · reused \(scratchHits) · held \((scratch?.length ?? 0)/1024) KiB" +
        " · instance tables \(tableAllocations) · reused \(tableHits)"
    }
    func limitBuildCaches(_ trim: Bool) {
        trimScratch = trim
        if trim { scratch = nil; instanceTable = nil }
    }
    func declareSceneReads(_ encoder: MTLComputeCommandEncoder) {
        // Declare exactly the indirect resources referenced by this TLAS.
        if !sceneResources.isEmpty { encoder.useResources(sceneResources,usage:.read) }
    }
    var bytes: Int { meshes.values.reduce(distant?.vertices.length ?? 0) { $0+$1.vertices.length+($1.blas?.size ?? 0) } }
    #else
    var bytes: Int { meshes.values.reduce(distant?.vertices.length ?? 0) { $0+$1.vertices.length } }
    #endif
    let device: MTLDevice
    private var trimmedEpoch = -1
    // Reserve logical room for a replacement color set before growing distant
    // geometry. The Metal working-set recommendation is a hint, not free RAM.
    var outputHeadroom = 0
    private func admits(_ newBytes: Int) -> Bool {
        let hint = device.recommendedMaxWorkingSetSize
        return hint == 0 || UInt64(device.currentAllocatedSize+newBytes+outputHeadroom) < hint
    }
    init(_ d: MTLDevice) { device = d }
    private func trim(_ world: World) {
        guard trimmedEpoch != world.streamEpoch else { return }
        trimmedEpoch = world.streamEpoch
        for key in meshes.keys where key != actors && key != outer && world.chunks[key] == nil {
            // Keep only the detailed holes in the currently displayed ring.
            // Other tiles from abandoned requests can retire during fast travel.
            if currentRing?.detailed.contains(key) == true { continue }
            meshes[key] = nil
            invalid = true
        }
    }
    func purgeDistant(_ world: World) {
        if currentRing != nil || nextRing != nil || building {
            if meshes[outer] != nil { invalid = true }
            meshes[outer] = nil; distant = nil; currentRing = nil; nextRing = nil
            cache = HorizonCache(); proxyCount = 0; building = false
            trimmedEpoch = -1
        }
        trim(world)
    }
    func horizonResident(_ world: World,_ detail: DetailRanges) -> Bool {
        detail.horizon == detail.full || (currentRing?.epoch == world.streamEpoch && currentRing?.detail == detail)
    }
    func horizon(_ world: World,_ detail: DetailRanges) throws {
        if detail.horizon == detail.full { purgeDistant(world); return }
        if horizonResident(world,detail) { return }
        trim(world)
        if let (request,mesh) = nextRing {
            if request.epoch == world.streamEpoch && request.detail == detail {
                // The new ring already omits every requested full-detail tile.
                // On first load there is no previous terrain to preserve.
                if currentRing != nil && !world.detailResident { return }
                nextRing = nil
                guard mesh.bytes<=32*1024*1024, admits(mesh.bytes) else { throw RenderFailure("Horizon allocation limit") }
                let ray = mesh.traced.isEmpty ? nil : try Batch(device,mesh.traced)
                let far = mesh.distant.isEmpty ? nil : try Batch(device,mesh.distant)
                // Hand off the two bands together before retiring the previous terrain.
                meshes[outer] = ray; distant = far; proxyCount = mesh.tiles
                currentRing = request; invalid = true
                trimmedEpoch = -1
                trim(world)
                return
            }
            nextRing = nil
        }
        guard !building else { return }
        building = true
        let request = world.horizonRequest(detail)
        let edits = world.index, terrain = world.save.terrain, worker = cache
        terrainQueue.async { [weak self] in
            let mesh = worker.build(request,terrain:terrain,edits:edits)
            DispatchQueue.main.async { [weak self] in
                guard let self, self.cache === worker else { return }
                self.building = false; self.nextRing = (request,mesh)
            }
        }
    }
    func animate(_ world: World,eye: V3,now: Double,mode: CameraMode) throws {
        let player = world.save.player
        let visible = (player.third || mode == .cinema) && mode != .photo && simd_distance(eye,player.eyes)>0.64
        let animals = world.save.fauna?.animals ?? []
        if !visible && !showedPlayer && now-actorTime<0.08 { return }
        actorTime = now; showedPlayer = visible
        var model = ActorMesh()
        let time = Float(now.truncatingRemainder(dividingBy:4096))
        if visible { model.explorer(player,world.pose,time:time) }
        for a in animals {
            let squared = simd_distance_squared(eye,a.position)
            let radius = Float(16*world.simulationChunks)
            if squared<radius*radius { model.animal(a,time:time,detailed:squared<22*22) }
        }
        guard !model.vertices.isEmpty || meshes[actors] != nil else { return }
        // Compare the packed stream, including face codes. Never mutate storage
        // referenced by an in-flight draw or an acceleration structure.
        if let prior = meshes[actors], prior.count == model.vertices.count,
           model.vertices.withUnsafeBytes({ memcmp(prior.vertices.contents(),$0.baseAddress!,$0.count) == 0 }) {
            ranges = model.ranges
            return
        }
        meshes[actors] = model.vertices.isEmpty ? nil : try Batch(device,model.vertices)
        ranges = model.ranges
        invalid = true
    }
    func actorMotion(reset: Bool,draw: (MTLBuffer,MTLBuffer,[(current:Range<Int>,old:Range<Int>)]) throws -> Void) rethrows {
        let current = meshes[actors]?.vertices
        defer { lastActors = current; lastRanges = ranges }
        guard !reset, let current,let lastActors,current !== lastActors else { return }
        let pairs = ranges.matching(lastRanges)
        if !pairs.isEmpty { try draw(current,lastActors,pairs) }
    }
    func ingest(_ world: World) -> Bool {
        if !world.ready.isEmpty {
            let (key,data) = world.ready[0]
            if data.isEmpty { meshes[key] = nil }
            else {
                guard bytes + data.count*16 < 192*1024*1024, admits(data.count*16),
                      let m = try? Batch(device,data) else { return false }
                meshes[key] = m
            }
            world.ready.removeFirst()
            invalid = true
        }
        return true
    }
    #if !targetEnvironment(simulator)
    func invalidateAcceleration() {
        scene = nil
        sceneResources = []
        instanceTable = nil
        scratch = nil
        fillingAcceleration = false
        for m in meshes.values { m.blas = nil }
        invalid = true
    }
    private func build(_ descriptor: MTLAccelerationStructureDescriptor,
                       _ cb: MTLCommandBuffer) throws -> MTLAccelerationStructure {
        let sizes = device.accelerationStructureSizes(descriptor:descriptor)
        let plan = BuildScratch(required:sizes.buildScratchBufferSize,resident:scratch?.length ?? 0,trim:trimScratch)
        guard bytes+sizes.accelerationStructureSize < 228*1024*1024,
              admits(sizes.accelerationStructureSize+plan.additional),
              sizes.buildScratchBufferSize < 64*1024*1024 else { throw RenderFailure("Ray geometry limit") }
        let target = try checked(device.makeAccelerationStructure(size:sizes.accelerationStructureSize))
        // Each build gets a distinct encoder on the same tracked command
        // queue. Never overlap writes within one encoder or use a heap alias.
        let work: MTLBuffer
        if plan.additional==0,let scratch {
            work = scratch
            scratchHits += 1
        } else {
            work = try checked(device.makeBuffer(length:plan.additional,options:[.storageModePrivate,.hazardTrackingModeTracked]))
            if plan.retain { scratch = work }
            scratchAllocations += 1
        }
        let encoder = try checked(cb.makeAccelerationStructureCommandEncoder())
        encoder.label = descriptor is MTLInstanceAccelerationStructureDescriptor ? "Scene TLAS" : "Mesh BLAS"
        encoder.build(accelerationStructure:target,descriptor:descriptor,scratchBuffer:work,scratchBufferOffset:0)
        encoder.endEncoding()
        builds += 1
        return target
    }
    private func instances(_ count: Int) throws -> MTLBuffer {
        let stride = MemoryLayout<MTLAccelerationStructureInstanceDescriptor>.stride
        let plan = InstanceTable(count:count,capacity:(instanceTable?.length ?? 0)/stride,trim:trimScratch)
        if plan.entriesToAllocate==0,let instanceTable {
            tableHits += 1
            return instanceTable
        }
        // Immutable after creation. A growing scene gets a fresh buffer
        // while previously submitted commands retain their original table.
        var item = MTLAccelerationStructureInstanceDescriptor()
        item.transformationMatrix = MTLPackedFloat4x3(columns:(
            MTLPackedFloat3Make(1,0,0),MTLPackedFloat3Make(0,1,0),
            MTLPackedFloat3Make(0,0,1),MTLPackedFloat3Make(0,0,0)))
        item.options = .opaque
        item.mask = 255
        var rows = Array(repeating:item,count:plan.entriesToAllocate)
        for i in rows.indices { rows[i].accelerationStructureIndex = UInt32(i) }
        let table = try checked(device.makeBuffer(bytes:rows,length:rows.count*stride,options:.storageModeShared))
        tableAllocations += 1
        if plan.retain { instanceTable = table }
        return table
    }
    func update(_ cb: MTLCommandBuffer, enabled: Bool) throws -> Bool {
        guard enabled else {
            scratch = nil
            instanceTable = nil
            sceneResources = []
            if scene == nil && !fillingAcceleration && !invalid { return false }
            scene = nil
            fillingAcceleration = false
            for m in meshes.values { m.blas = nil }
            invalid = false
            return false
        }
        if scene != nil && !invalid { return true }
        scene = nil
        sceneResources = []
        var built = 0
        for mesh in meshes.values where mesh.blas == nil {
            guard built < 2 else { fillingAcceleration = true; return false }
            let g = MTLAccelerationStructureTriangleGeometryDescriptor()
            g.vertexBuffer = mesh.vertices
            g.vertexFormat = .float3
            g.vertexStride = 16
            g.triangleCount = mesh.count/3
            g.primitiveDataBuffer = mesh.vertices
            g.primitiveDataBufferOffset = 12
            g.primitiveDataStride = 48
            g.primitiveDataElementSize = 4
            let desc = MTLPrimitiveAccelerationStructureDescriptor()
            desc.geometryDescriptors = [g]
            mesh.blas = try build(desc,cb)
            built += 1
        }
        invalid = false; fillingAcceleration = false
        let list = meshes.values.compactMap(\.blas)
        if list.isEmpty { return false }
        let top = MTLInstanceAccelerationStructureDescriptor()
        top.instanceCount = list.count
        top.instancedAccelerationStructures = list
        top.instanceDescriptorBuffer = try instances(list.count)
        scene = try build(top,cb)
        sceneResources = list.map { $0 as MTLResource }
        return true
    }

    #endif
    func draw(_ enc: MTLRenderCommandEncoder, matrix: simd_float4x4) {
        var m = matrix
        enc.setVertexBytes(&m,length:64,index:1)
        // Only cull the raster pass. Off-screen occluders and reflectors stay
        // in the acceleration structure and in the independent sun frustum.
        let row0 = m.transpose.columns.0, row1 = m.transpose.columns.1
        let row2 = m.transpose.columns.2, row3 = m.transpose.columns.3
        let planes = [row3+row0,row3-row0,row3+row1,row3-row1,row2,row3-row2]
        for (key,mesh) in meshes where key != actors && key != outer {
            let center = V4(Float(key.x*16+8),128,Float(key.y*16+8),1)
            let outside = planes.contains { plane in
                let radius = 8*(abs(plane.x)+abs(plane.z))+128*abs(plane.y)
                return simd_dot(plane,center) < -radius
            }
            if outside { continue }
            enc.setVertexBuffer(mesh.vertices,offset:0,index:0)
            enc.drawPrimitives(type:.triangle,vertexStart:0,vertexCount:mesh.count)
        }
        for mesh in [meshes[actors],meshes[outer],distant].compactMap({ $0 }) {
            enc.setVertexBuffer(mesh.vertices,offset:0,index:0)
            enc.drawPrimitives(type:.triangle,vertexStart:0,vertexCount:mesh.count)
        }
    }
}

func makeAtlas(_ device: MTLDevice, _ pack: Pack, _ queue: MTLCommandQueue,_ plan: AtlasPlan) throws -> MTLTexture {
    let size = pack.extent
    let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat:.rgba8Unorm,width:size,height:size,mipmapped:true)
    desc.textureType = .type2DArray
    desc.arrayLength = plan.frames.count*3
    desc.usage = .shaderRead
    desc.storageMode = .shared
    let result = try checked(device.makeTexture(descriptor:desc))
    typealias Pixel = SIMD4<UInt8>
    var color = [Pixel](repeating:.zero,count:size*size)
    var material = [Pixel](repeating:.zero,count:size*size)
    var detail = [Pixel](repeating:.zero,count:size*size)
    func upload(_ slice: Int,_ pixels: [Pixel]) {
        pixels.withUnsafeBytes {
            result.replace(region:MTLRegionMake2D(0,0,size,size),mipmapLevel:0,slice:slice,
                withBytes:$0.baseAddress!,bytesPerRow:size*4,bytesPerImage:size*size*4)
        }
    }
    for (slice,item) in plan.frames.enumerated() {
        let key = item.id, b = item.block, frame = item.frame
        let albedo = pack.images[key*4], mer = pack.images[key*4+1]
        let normal = pack.images[key*4+2], height = pack.images[key*4+3]
        let standard = Pixel(b.metal ? 255 : 0,b.emits ? (b.plant ? 50 : 255) : 0,b.roughness,255)
        let base = b.base
        for y in 0..<size {
            for x in 0..<size {
                let u = x*16/size, v = y*16/size
                let noise = ((u*17+v*127+key*43) ^ (u*v*13+v*v*5))%29-14
                let vein = b == .bark && u%4==1 || b == .tile && (u==0 || v==0)
                let delta = (b.medium || b == .mirror || b.shaped) ? 0 : noise - (vein ? 30 : 0)
                var paint = b == .flower && v>7 ? Block.grass.base : base
                if b == .sensor {
                    let r = max(abs(2*u-15),abs(2*v-15))
                    if r == 11 { paint = Block.copper.base }
                    if r <= 7 { paint = r == 7 ? Block.cyanGlass.base : Block.obsidian.base }
                }
                let i = y*size+x
                color[i] = albedo?.texel(x,y,size,frame:frame) ??
                    Pixel(UInt8(clamping:Int(paint.x*255)+delta),UInt8(clamping:Int(paint.y*255)+delta),
                          UInt8(clamping:Int(paint.z*255)+delta),b == .water ? 9 : b.medium ? 6 : b.coverage(u,v))
                material[i] = mer?.texel(x,y,size,frame:frame) ?? standard
                var vector = normal?.texel(x,y,size,frame:frame) ?? Pixel(128,128,255,128)
                vector.w = height?.texel(x,y,size,frame:frame).x ?? UInt8(clamping:128+delta)
                detail[i] = vector
            }
        }
        upload(slice*3,color)
        upload(slice*3+1,material)
        upload(slice*3+2,detail)
    }
    let cmd = try checked(queue.makeCommandBuffer()), encoder = try checked(cmd.makeBlitCommandEncoder())
    encoder.generateMipmaps(for:result)
    encoder.endEncoding(); cmd.commit()
    return result
}
