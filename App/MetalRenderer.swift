import SwiftUI
import MetalKit
import Darwin
import simd

struct MetalView: UIViewRepresentable {
    let game: Game
    let preview: [Float]?
    func makeCoordinator() -> Renderer { Renderer(game) }
    func makeUIView(context: Context) -> MTKView {
        let v = MTKView(frame:.zero,device:game.device)
        v.delegate = context.coordinator
        v.colorPixelFormat = .rgba16Float
        v.framebufferOnly = true
        v.autoResizeDrawable = false
        v.drawableSize = CGSize(width:1280,height:720)
        v.preferredFramesPerSecond = 30
        v.isUserInteractionEnabled = false
        (v.layer as? CAMetalLayer)?.colorspace = CGColorSpace(name:CGColorSpace.extendedLinearSRGB)
        context.coordinator.prepare()
        return v
    }
    func updateUIView(_ view: MTKView, context: Context) {
        view.isPaused = game.paused
        if context.coordinator.preview != preview {
            context.coordinator.preview = preview
            if preview != nil { view.draw() }
        }
    }
}

private struct Frame {
    var clip, inverse, last, light: simd_float4x4
    var eye, sun, previous, params, gi, spec, limits, effects, medium, sky, post, grading, target, jitter, edit, lamp: V4
    var solar, moon, weather, atmosphere: V4
    mutating func applyEnvironment(_ bodies: Celestial,_ options: Options) {
        let scale = options.environmentScale(day:bodies.day)
        let daylight = bodies.day*(1-0.96*bodies.solarCover)
        sun.w = bodies.radiance*scale
        sky.w = (0.0003+daylight+bodies.moonlight*0.08)*scale
        atmosphere.w = scale
        solar.w = options.shadowStrength
    }
}

#if !targetEnvironment(simulator)
private final class DiffuseMeasurement {
    // Coprime to both the four sampling phases and the eight jitter positions.
    static func countsRays(_ index: Int) -> Bool { index%31 == 0 }
    let paths, receiver: MTLComputePipelineState
    private let output: MTLBuffer
    private static let count = 4096
    private var recorded = false
    private var lastBin = -1
    private var stats = TemporalVariance(), filtered = TemporalVariance()
    init(_ d: MTLDevice,_ library: MTLLibrary) throws {
        paths = try d.makeComputePipelineState(function:checked(library.makeFunction(name:"measureDiffuse")))
        receiver = try d.makeComputePipelineState(function:checked(library.makeFunction(name:"measureReceiver")))
        output = try checked(d.makeBuffer(length:Self.count*16+4*256,options:.storageModeShared))
    }
    func sample(_ cb: MTLCommandBuffer,_ pipeline: Pipelines,_ targets: Targets,_ frame: Frame,
                _ lights: [SceneEmitter],index: Int,elapsed: Double,game: Game) throws {
        guard lights.count==4, let scene = pipeline.geometry.scene else { return }
        var f = frame
        let n = Self.count
        let first = !recorded
        let offset = n*16+(index%4)*256
        let countRays = Self.countsRays(index)
        if countRays {
            let blit = try checked(cb.makeBlitCommandEncoder())
            blit.copy(from:pipeline.map,sourceOffset:512*512*4,to:output,destinationOffset:offset+32,size:48)
            blit.endEncoding()
        }
        let enc = try checked(cb.makeComputeCommandEncoder())
        enc.setBytes(&f,length:MemoryLayout<Frame>.stride,index:0)
        if first {
            enc.setComputePipelineState(paths)
            enc.setAccelerationStructure(scene,bufferIndex:1)
            enc.setBuffer(output,offset:0,index:2)
            enc.setBytes(lights,length:lights.count*MemoryLayout<SceneEmitter>.stride,index:3)
            enc.setBytes(pipeline.slices,length:pipeline.slices.count*4,index:4)
            enc.setTexture(pipeline.atlas,index:0); enc.setTexture(targets.shadow,index:1)
            enc.setSamplerState(pipeline.sampler,index:0)
            pipeline.geometry.declareSceneReads(enc)
            enc.dispatchThreads(MTLSize(width:n,height:1,depth:1),
                threadsPerThreadgroup:MTLSize(width:paths.threadExecutionWidth,height:1,depth:1))
            recorded = true
        }
        enc.setComputePipelineState(receiver)
        enc.setBuffer(output,offset:offset,index:2)
        enc.setTexture(targets.history[index%2],index:0)
        enc.setTexture(targets.guides[index%2],index:1)
        enc.setTexture(targets.modulation,index:2)
        let one = MTLSize(width:1,height:1,depth:1)
        enc.dispatchThreads(one,threadsPerThreadgroup:one)
        enc.endEncoding()
        cb.addCompletedHandler { [weak self,output] command in
            guard command.status == .completed else { return }
            let sample = output.contents().advanced(by:offset).load(as:V4.self)
            let resolved = output.contents().advanced(by:offset+16).load(as:V4.self)
            if countRays {
                let sites = output.contents().advanced(by:offset+48).load(as:SIMD4<UInt32>.self)
                let history = output.contents().advanced(by:offset+64).load(as:SIMD4<UInt32>.self)
                let rays = output.contents().advanced(by:offset+32).load(as:SIMD4<UInt32>.self)
                DispatchQueue.main.async {
                    game.record("T04 frame \(index) · GI segments primary \(rays.x) secondary \(rays.y) · GI visibility lamp \(rays.z) sun \(rays.w) · fresh sites \(sites.x) · GI segments from foliage \(sites.y) transparent \(sites.z) · transport alpha rejects \(sites.w) · history accepted \(history.x) rejected \(history.y)")
                }
            }
            if first {
                let values = output.contents().bindMemory(to:V4.self,capacity:n)
                var mean = V4.zero, valid = 0
                var contribution = TemporalVariance()
                for i in 0..<n {
                    let v = values[i]
                    guard v.x>=0, v.y.isFinite, v.z.isFinite, v.w.isFinite else { continue }
                    mean += v; valid += 1
                    contribution.add(Double(v.z))
                }
                mean /= Float(max(1,valid))
                let error = sqrt(contribution.variance/Double(max(1,valid)))
                let line = "T04 hardware diffuse paths \(valid)/\(n) · direct \(mean.x) · first \(mean.y) · second \(mean.z) · total \(mean.w) · second standard error \(error)"
                DispatchQueue.main.async { game.record(line) }
            }
            DispatchQueue.main.async {
                guard let self else { return }
                let bin = Int(elapsed/10)
                if self.lastBin != bin {
                    if self.lastBin>=0 {
                        let phase = self.lastBin<6 ? "stationary" : "moving"
                        game.record("T04 \(phase) \(self.lastBin*10)s · receiver linear GI before spatial filter · "+self.stats.summary)
                        game.record("T04 \(phase) \(self.lastBin*10)s · receiver linear GI after spatial filter · "+self.filtered.summary)
                    }
                    self.lastBin = bin; self.stats = TemporalVariance(); self.filtered = TemporalVariance()
                }
                let luma = simd_dot(sample,V4(0.2126,0.7152,0.0722,0))
                self.stats.add(sample.w>0 ? Double(luma) : -1)
                let post = simd_dot(resolved,V4(0.2126,0.7152,0.0722,0))
                self.filtered.add(resolved.w>0 ? Double(post) : -1)
            }
        }
    }
}
#endif

private final class Pipelines {
    let queue: MTLCommandQueue
    let geometry: Geometry
    let atlas: MTLTexture
    let layout: AtlasPlan
    private(set) var slices: [UInt32]
    private var lastTick = 0
    func animate(_ now: Double) {
        guard layout.animated else { return }
        let tick = Int(now*20)
        if tick != lastTick { slices = layout.slices(tick); lastTick = tick }
    }
    let depth, sameDepth: MTLDepthStencilState
    let actorMotion: MTLRenderPipelineState
    let surface, opaque, shadow, display, outline: MTLRenderPipelineState
    let raster, resolve, post, guides: MTLComputePipelineState
    let library: MTLLibrary
    var rt, photons: MTLComputePipelineState?
    let map: MTLBuffer
    #if !targetEnvironment(simulator)
    private(set) var measurement: DiffuseMeasurement?
    var radiance: RadianceCache?
    #else
    private(set) var historyReport = ""
    #endif
    private(set) var sampler: MTLSamplerState
    private var sampled: Options
    init(_ device: MTLDevice, _ o: Options, _ pack: Pack, _ capable: Bool,measure: Bool) throws {
        queue = try checked(device.makeCommandQueue())
        layout = AtlasPlan(pack)
        slices = layout.slices(0)
        atlas = try makeAtlas(device,pack,queue,layout)
        geometry = Geometry(device)
        let library = try checked(device.makeDefaultLibrary(),"Missing default.metallib")
        self.library = library
        #if !targetEnvironment(simulator)
        if capable && measure { measurement = try DiffuseMeasurement(device,library) }
        #endif
        func render(_ name: String,_ pixel: String?,_ format: MTLPixelFormat) throws -> MTLRenderPipelineState {
            let desc = MTLRenderPipelineDescriptor()
            desc.vertexFunction = try checked(library.makeFunction(name:name),name)
            if let pixel { desc.fragmentFunction = try checked(library.makeFunction(name:pixel),pixel) }
            desc.colorAttachments[0].pixelFormat = format
            if name == "outlineVertex" {
                desc.colorAttachments[0].isBlendingEnabled = true
                desc.colorAttachments[0].sourceRGBBlendFactor = .sourceAlpha
                desc.colorAttachments[0].destinationRGBBlendFactor = .oneMinusSourceAlpha
                desc.colorAttachments[0].destinationAlphaBlendFactor = .oneMinusSourceAlpha
            }
            if name == "surfaceVertex" || name == "motionVertex" { desc.depthAttachmentPixelFormat = .depth32Float }
            return try device.makeRenderPipelineState(descriptor:desc)
        }
        func kernel(_ name: String) throws -> MTLComputePipelineState {
            try device.makeComputePipelineState(function:checked(library.makeFunction(name:name),name))
        }
        surface = try render("surfaceVertex","surfaceCode",.r32Float)
        opaque = try render("surfaceVertex","opaqueLayer",.rgba16Float)
        shadow = try render("surfaceVertex","shadowCoverage",.invalid)
        display = try render("screenVertex","displayColor",.rgba16Float)
        outline = try render("outlineVertex","outlineColor",.rgba16Float)
        actorMotion = try render("motionVertex","motionColor",.rg16Float)
        raster = try kernel("rasterLight"); resolve = try kernel("resolve")
        post = try kernel("postprocess"); guides = try kernel("denoiseGuides")
        // Twelve counter slots after the caustic map, written only by sampled T04 frames.
        map = try checked(device.makeBuffer(length:512*512*4+48,options:.storageModePrivate))
        let z = MTLDepthStencilDescriptor()
        z.depthCompareFunction = .less; z.isDepthWriteEnabled = true
        depth = try checked(device.makeDepthStencilState(descriptor:z))
        z.depthCompareFunction = .equal; z.isDepthWriteEnabled = false
        sameDepth = try checked(device.makeDepthStencilState(descriptor:z))
        sampled = o
        sampler = try Self.makeSampler(device,o)
        #if targetEnvironment(simulator)
        if CommandLine.arguments.contains("--observatory") {
            let test = try kernel("verifySampling")
            let output = try checked(device.makeBuffer(length:112*16,options:.storageModeShared))
            let plant = try checked(device.makeBuffer(length:16*16,options:.storageModeShared))
            let velocities = try checked(device.makeBuffer(length:16*16,options:.storageModeShared))
            let current = SIMD2<Float>(0.25,-0.389), prior = SIMD2<Float>(-0.25,0.167)
            var shifts = V4(current.x,current.y,prior.x,prior.y)
            let a = projection(1174,540,90,current)
            let matrices = [a,a.inverse,projection(1174,540,90,prior)]
            let command = try checked(queue.makeCommandBuffer())
            let encoder = try checked(command.makeComputeCommandEncoder())
            encoder.setComputePipelineState(test)
            encoder.setBuffer(output,offset:0,index:0)
            encoder.setBuffer(plant,offset:0,index:1)
            encoder.setBytes(matrices,length:3*MemoryLayout<simd_float4x4>.stride,index:2)
            encoder.setBuffer(velocities,offset:0,index:3)
            encoder.setBytes(&shifts,length:16,index:4)
            let extent = MTLSize(width:16,height:1,depth:1)
            encoder.dispatchThreads(extent,threadsPerThreadgroup:extent)
            encoder.endEncoding(); command.commit(); command.waitUntilCompleted()
            guard command.status == .completed else { throw RenderFailure("Sampling test command failed") }
            let counts = output.contents().bindMemory(to:SIMD4<UInt32>.self,capacity:112)
            for block in Block.allCases {
                let id = Int(block.rawValue)
                let flags = counts[80+id/16]
                let bit = UInt32(1) << (id%16)
                guard (flags.x & bit != 0) == block.medium, (flags.y & bit != 0) == block.cutout else {
                    throw RenderFailure("Shadow classification mismatch for block \(id)")
                }
            }
            let wind = plant.contents().bindMemory(to:V4.self,capacity:16)
            let motion = velocities.contents().bindMemory(to:V4.self,capacity:16)
            var moving = false
            for x in 0..<16 {
                let pixels = Float(587)/Float(x+2)
                let expectedMotion = V4(0,0,0.25*pixels,0.125*pixels)
                guard simd_distance(motion[x],expectedMotion)<0.02 else {
                    throw RenderFailure("Motion vector direction, depth or jitter mismatch at depth \(x+2)")
                }
                let expected = SIMD4<UInt32>(4,x==0 || x==15 ? 2 : 4,1,0)
                guard counts[x] == expected else { throw RenderFailure("Unexpected peripheral sample rate") }
                guard counts[x+96] == SIMD4<UInt32>(4,2,1,1) else {
                    throw RenderFailure("GI refresh coverage or confidence rejection mismatch")
                }
                let hits: UInt32 = x%2==1 && (x/4)%2==1 ? 1 : 0
                guard counts[x+16] == SIMD4<UInt32>(hits,4,4,4) else {
                    throw RenderFailure("Sparse sampling or surface rejection mismatch")
                }
                guard counts[x+80].z == 1, counts[x+80].w == 1 else {
                    throw RenderFailure("Emitter face, cloud profile or output adjustment mismatch")
                }
                let ggx = counts[x+32]
                guard counts[x+64] == SIMD4<UInt32>(repeating:1) else {
                    throw RenderFailure("Voxel plane or packed normal mismatch")
                }
                guard counts[x+48] == SIMD4<UInt32>(0,1,2,3) else {
                    throw RenderFailure("Diffuse and reflection eligibility mismatch")
                }
                guard ggx.w==65535 else { throw RenderFailure("Sparse diffuse coverage failed") }
                guard ggx.x==64,ggx.y==64,(3066...3071).contains(Int(ggx.z)) else {
                    throw RenderFailure("Visible GGX energy or normal check failed")
                }
                let v = wind[x]
                guard v.x==0 && v.z==0 && v.w==0 && abs(v.y)<0.18 else { throw RenderFailure("Invalid wind displacement") }
                if abs(v.y-wind[0].y)>0.04 { moving = true }
            }
            guard moving else { throw RenderFailure("No vegetation movement") }
            historyReport = try checkHistory(device,queue,resolve,try kernel("inspectHistory"))
        }
        #endif
    }
    func updateSampler(_ options: Options) throws {
        guard sampled.linear != options.linear || sampled.aniso != options.aniso || sampled.mip != options.mip else { return }
        sampler = try Self.makeSampler(queue.device,options)
        sampled = options
    }
    private static func makeSampler(_ device: MTLDevice,_ o: Options) throws -> MTLSamplerState {
        let sd = MTLSamplerDescriptor()
        sd.sAddressMode = .repeat; sd.tAddressMode = .repeat
        sd.minFilter = o.linear ? .linear : .nearest; sd.magFilter = sd.minFilter
        sd.mipFilter = o.mip ? .linear : .notMipmapped
        sd.maxAnisotropy = o.linear && o.mip ? o.aniso : 1
        return try checked(device.makeSamplerState(descriptor:sd))
    }
}

#if targetEnvironment(simulator)
/// Feed controlled illumination into the real reconstruction kernel. No ray
/// tracing or interpolation is used to create these synthetic inputs.
private func checkHistory(_ device: MTLDevice,_ queue: MTLCommandQueue,
                          _ resolve: MTLComputePipelineState,_ inspect: MTLComputePipelineState) throws -> String {
    let w = 32, h = 8
    let z = try targetTexture(device,.depth32Float,w,h)
    let codes = try targetTexture(device,.r32Float,w,h)
    let motion = try targetTexture(device,.rg16Float,w,h)
    let layers = try (0..<8).map { _ in try targetTexture(device,.rgba16Float,w,h) }
    let raw = layers[0], gi = layers[1], spec = layers[2], direct = layers[3]
    let history = [layers[4],layers[5]], guide = [layers[6],layers[7]]
    let cases = 8, panLength = 16
    let count = cases+panLength
    func signal(_ step: Int) -> Double { step%2==0 ? 0.21875 : 0.28125 }
    let output = try checked(device.makeBuffer(length:w*count*16,options:.storageModeShared))
    let cmd = try checked(queue.makeCommandBuffer())
    let proj = projection(Float(w),Float(h),90,.zero)
    let row = MTLSize(width:w,height:1,depth:1)
    // Seed, translate, edit, change depth, replace material, cut, no diffuse.
    for test in 0..<count {
        // The independent cases all read the seed. Then track the same
        // point for 16 frames using the actual two alternating history sets.
        let step = test-cases
        let first = test==0 || step==0
        let eye = V3(step>=0 ? Float(step) : (first ? 0 : 1),0,0)
        let oldEye = V3(Float(max(0,step-1)),0,0)
        let last = proj*viewMatrix(oldEye,V3(0,0,-1))
        let clip = proj*viewMatrix(eye,V3(0,0,-1))
        let point = proj*V4(0,0,test==3 ? -12 : -16,1)
        let pass = MTLRenderPassDescriptor()
        pass.depthAttachment.texture = z
        pass.depthAttachment.loadAction = .clear; pass.depthAttachment.storeAction = .store
        pass.depthAttachment.clearDepth = Double(point.z/point.w)
        let level: Double = step>=0 ? signal(step) : (first ? 0.25 : 0.3125)
        let bright = first || (step>0 && step%2==0)
        let id = Int((test==4 ? Block.basalt : Block.chalk).rawValue)
        let fills = [MTLClearColorMake(Double(id*8+4),0,0,0),
                     MTLClearColorMake(0.125,0,0,test==6 ? 2 : 3),
                     test==7 ? MTLClearColorMake(0,0,0,0) : MTLClearColorMake(level,level,level,1),
                     MTLClearColorMake(bright ? 0.75 : 0.375,0,0,1)]
        for (slot,texture) in [codes,raw,gi,spec].enumerated() {
            pass.colorAttachments[slot].texture = texture
            pass.colorAttachments[slot].loadAction = .clear
            pass.colorAttachments[slot].storeAction = .store
            pass.colorAttachments[slot].clearColor = fills[slot]
        }
        let clear = try checked(cmd.makeRenderCommandEncoder(descriptor:pass))
        clear.endEncoding()
        var frame = Frame(clip:clip,inverse:clip.inverse,last:last,light:proj,
            eye:V4(eye,0),sun:.zero,previous:V4(oldEye,0),params:V4(Float(max(1,step)),12,first || test==5 ? 1 : 0,0),
            gi:V4(2,1,1,48),spec:V4(1,1,1,64),limits:.zero,effects:.zero,medium:.zero,sky:.zero,
            post:.zero,grading:.zero,target:.zero,jitter:.zero,
            edit:test==2 ? V4(0.5,-0.5,-16,1.6) : .zero,lamp:.zero,
            solar:.zero,moon:.zero,weather:.zero,atmosphere:.zero)
        let i = step>=0 ? step%2 : (first ? 0 : 1)
        let enc = try checked(cmd.makeComputeCommandEncoder())
        enc.setComputePipelineState(resolve)
        var disabled: UInt32 = 0
        enc.setBuffer(output,offset:0,index:2)
        enc.setBytes(&disabled,length:4,index:5)
        enc.setBytes(&frame,length:MemoryLayout<Frame>.stride,index:0)
        let textures: [MTLTexture?] = [nil,z,codes,nil,raw,gi,spec,history[1-i],guide[1-i],
                                      history[i],guide[i],motion,direct]
        for (slot,texture) in textures.enumerated() { enc.setTexture(texture,index:slot) }
        enc.dispatchThreads(MTLSize(width:w,height:h,depth:1),threadsPerThreadgroup:row)
        enc.endEncoding()
        let probe = try checked(cmd.makeComputeCommandEncoder())
        probe.setComputePipelineState(inspect)
        probe.setBuffer(output,offset:test*w*16,index:0)
        probe.setTexture(history[i],index:0); probe.setTexture(guide[i],index:1)
        probe.setTexture(direct,index:2)
        probe.dispatchThreads(row,threadsPerThreadgroup:row)
        probe.endEncoding()
    }
    cmd.commit(); cmd.waitUntilCompleted()
    guard cmd.status == .completed else { throw RenderFailure("Reconstruction command failed") }
    let values = output.contents().bindMemory(to:V4.self,capacity:w*count)
    for test in 0..<cases {
        for x in 0..<w {
            let retained = (test==1 || (test==2 && abs(x-15)>1)) && x<w-1
            let level: Float = test==0 ? 0.25 : test==6 ? 0 : retained ? 0.28125 : 0.3125
            let age: Float = test==6 ? 0 : retained ? 2 : 1
            let v = values[test*w+x]
            if test==7 {
                let valid = x<w-1
                guard v.x == (valid ? 0.25 : 0), v.y == (valid ? 1 : 0), v.z == 0.5 else {
                    throw RenderFailure("Missing GI sample changed age or survived disocclusion")
                }
                continue
            }
            let smoothOK = (test==1 || test==2) ? (0.28...0.313).contains(v.w) : abs(v.w-level)<0.001
            guard abs(v.x-level)<0.001,abs(v.y-age)<0.001,abs(v.z-(test==0 ? 0.875 : 0.5))<0.001,
                  v.w.isFinite,smoothOK else {
                throw RenderFailure("History check failed at case \(test), column \(x), result \(v)")
            }
        }
    }
    var rawStats = TemporalVariance(), resultStats = TemporalVariance()
    var expected = 0.0
    for step in 0..<panLength {
        let offset = (cases+step)*w
        let v = values[offset+23-step]
        let edge = values[offset+w-1]
        let age = min(12,step+1)
        expected += (signal(step)-expected)/Double(age)
        let current: Float = step%2==0 ? 0.875 : 0.5
        guard abs(Double(v.x)-expected)<0.001, abs(Double(v.w)-expected)<0.001,
              abs(v.y-Float(age))<0.01, abs(v.z-current)<0.001,
              edge.y==1, abs(Double(edge.x)-signal(step))<0.001 else {
            throw RenderFailure("Moving history failed at step \(step), tracked \(v), leading edge \(edge)")
        }
        rawStats.add(signal(step))
        resultStats.add(Double(v.w))
    }
    guard resultStats.count==panLength, resultStats.variance < rawStats.variance*0.1 else {
        throw RenderFailure("Moving synthetic diffuse variance exceeded the test tolerance")
    }
    return "T04 Metal synthetic pan passed 16 frames · input variance \(rawStats.variance) · resolved variance \(resultStats.variance)"
}
#endif

private func projection(_ w: Float,_ h: Float,_ fov: Float,_ jitter: SIMD2<Float>) -> simd_float4x4 {
    let x = 1/tan(fov*Float.pi/360), y = x*w/h, z: Float = 480/(0.05-480)
    return simd_float4x4(columns:(V4(x,0,0,0),V4(0,y,0,0),
        V4(jitter.x*2/w,-jitter.y*2/h,z,-1),V4(0,0,0.05*z,0)))
}

private func viewMatrix(_ p: V3,_ d: V3) -> simd_float4x4 {
    let r = simd_normalize(simd_cross(d,V3(0,1,0))), u = simd_cross(r,d)
    return simd_float4x4(rows:[V4(r,-simd_dot(r,p)),V4(u,-simd_dot(u,p)),V4(-d,simd_dot(d,p)),V4(0,0,0,1)])
}
private func flag(_ value: Bool) -> Float { value ? 1 : 0 }

final class Renderer: NSObject, MTKViewDelegate {
    private let game: Game
    private var gpu: Pipelines?
    private var preparing = false
    private var buffers: Targets?
    private var previousTargets: Targets?
    private var outstanding = 0
    private var staging: UUID?
    fileprivate var preview: [Float]?
    private var renderedCamera: ViewState?
    private var renderedOptions: Options?
    private var previewLight: V3?
    private var previewBusy = false
    private var nextPreview = 0.0
    private var pending: MTLTexture?
    private var waiting = DrawableWait()
    private var previous: Frame?
    private var index = 0, lastCut = -1, busy = 0, adaptive = 0
    private var policy = RenderPolicy()
    private var tickClock = TickClock()
    private var tickCut = -1
    private var retry = RetryWindow()
    private var stableSince = 0.0
    private var generation = 0
    private var nextRender = 0.0
    private var applied = ""
    private var metrics = FrameMetrics()
    private var measurementEpoch = 0
    private var probeClock = ProbeClock()
    #if targetEnvironment(simulator)
    private let smoke = SimulatorCheck()
    #endif
    private var clock = RenderClock(), start = CACurrentMediaTime()
    private var rendered = 0, shown = 0, generated = 0, gpuMS = 0.0, cpuMS = 0.0, fxMS = 0.0, interpMS = 0.0
    private var cacheUpdateCount = 0
    init(_ game: Game) {
        self.game = game
        super.init()
        #if !targetEnvironment(simulator)
        NotificationCenter.default.addObserver(self,selector:#selector(reclaimRadiance),
            name:UIApplication.didReceiveMemoryWarningNotification,object:nil)
        #endif
    }
    #if !targetEnvironment(simulator)
    @objc private func reclaimRadiance() {
        gpu?.radiance?.releaseForPressure(now:CACurrentMediaTime())
    }
    #endif
    func prepare() {
        guard !preparing else { return }
        guard let device = game.device else { game.fail("Metal unavailable"); return }
        preparing = true
        let o = game.options, pack = game.measuring ? Pack() : game.pack
        let hardware = game.features.hardware, measure = game.measuringDiffuse
        DispatchQueue.global(qos:.userInitiated).async { [weak self] in
            let result = Result { try Pipelines(device,o,pack,hardware,measure:measure) }
            DispatchQueue.main.async {
                guard let self else { return }
                self.preparing = false
                do {
                    self.gpu = try result.get()
                    #if targetEnvironment(simulator)
                    if CommandLine.arguments.contains("--observatory") {
                        self.game.record("T11 Metal sample budgets passed · center 4 · edge 2 · minimum 1 · disabled 0")
                        self.game.record("T04 Metal sample positions and depth rejection passed")
                        self.game.record("T04 Metal diffuse quarter-rate sequence covered all 16 cells")
                        self.game.record("T04 Metal adjacent terraces rejected and coplanar samples retained")
                        self.game.record("T04 Metal history passed translation, local edit, disocclusion, material, cut and current reflection checks")
                        if let report = self.gpu?.historyReport { self.game.record(report) }
                        self.game.record("T06 Metal GGX visibility and integrated energy passed")
                        self.game.record("T06 Metal rough cutoff and internal reflection masks passed")
                        self.game.record("T06 Metal shadow media and cutouts matched every block")
                        self.game.record("T07 Metal motion pixel scale, direction and jitter passed at 16 depths")
                        self.game.record("T12 Metal wind passed · rooted plants, moving tips, static stone and distant cutoff")
                    }
                    #endif
                }
                catch { self.stop(error.localizedDescription) }
            }
        }
    }
    // Recompile a failed kernel on the next bounded retry. Retain already
    // uploaded geometry, previous settings and the rest of the pipeline.
    private func prepareRayKernel(_ p: Pipelines, photons: Bool) {
        guard !preparing else { return }
        preparing = true
        let name = photons ? "photons" : "transport"
        let token = generation, change = game.change?.id
        let library = p.library
        DispatchQueue.global(qos:.userInitiated).async { [weak self] in
            let result = Result {
                let function = try checked(library.makeFunction(name:name),"Missing kernel "+name)
                let state = try library.device.makeComputePipelineState(function:function)
                #if !targetEnvironment(simulator)
                let radiance: RadianceCache?
                if photons { radiance = nil }
                else {
                    let update = try checked(library.makeFunction(name:"updateRadiance"),"Missing GI update kernel")
                    radiance = try RadianceCache(library.device,library.device.makeComputePipelineState(function:update))
                }
                return (state,radiance)
                #else
                return state
                #endif
            }
            DispatchQueue.main.async {
                guard let self else { return }
                self.preparing = false
                guard self.generation == token, self.gpu === p else { return }
                switch result {
                case .success(let pipeline):
                    #if !targetEnvironment(simulator)
                    if photons { p.photons = pipeline.0 }
                    else { p.rt = pipeline.0; p.radiance = pipeline.1 }
                    #else
                    if photons { p.photons = pipeline } else { p.rt = pipeline }
                    #endif
                    self.game.record("Metal pipeline ready · "+name)
                case .failure(let error):
                    let message = "Metal "+name+" creation failed · "+error.localizedDescription
                    self.game.record(message)
                    if self.game.change?.id == change && !self.game.paused { self.stop(message) }
                }
            }
        }
    }
    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) { previous = nil; pending = nil }

    private func uniforms(_ state: Save, _ camera: V3, _ world: World,_ t: Targets,
                          _ o: Options,_ dt: Float,_ reset: Bool) -> (Frame,ViewState) {
        let w = Float(t.size.width), h = Float(t.size.height)
        let climate = state.climate ?? Climate()
        let bodies = Celestial(state.time,climate)
        let light = bodies.key
        let daylight = bodies.day*(1-0.96*bodies.solarCover)
        let haze = max(climate.fog,climate.rain*0.44)
        let exposed = climate.rain>0.01 && world.chunks[tile(cell(camera))]?.openSky(cell(camera)) == true
        let offsets: [SIMD2<Float>] = [[0,-0.167],[-0.25,0.167],[0.25,-0.389],[-0.375,-0.056],
                                      [0.125,0.278],[-0.125,-0.278],[0.375,0.056],[-0.438,0.389]]
        let j = t.jittered ? offsets[index%8] : .zero
        let jittered = projection(w,h,o.fov,j)
        var proj = jittered
        proj.columns.2.x = 0; proj.columns.2.y = 0
        let x = proj.columns.0.x, y = proj.columns.1.y
        let view = viewMatrix(camera,state.player.forward)
        let clip = jittered*view
        let range = Float(o.detail.horizon*16)
        let shadowRange = range + 8
        var ortho = simd_float4x4(diagonal:V4(1/shadowRange,1/shadowRange,-1/1280,1))
        ortho.columns.3.z = 0.5
        var lightClip = ortho*viewMatrix(camera,-light)
        // Quantize translation to the existing 1536-square sun map.
        lightClip.columns.3.x = (lightClip.columns.3.x*768).rounded()/768
        lightClip.columns.3.y = (lightClip.columns.3.y*768).rounded()/768
        let old = reset ? nil : previous
        let target = game.measuring || game.cameraMode != .player ? Cell(-1,-999,-1) : (world.selection?.hit ?? Cell(-1,-999,-1))
        let gain = o.autoExposure ? 0.84+0.16*daylight : o.exposure
        var f = Frame(clip:clip,inverse:clip.inverse,last:old?.clip ?? clip,light:lightClip,
            eye:V4(camera,flag(o.normals)),sun:V4(light,0),
            previous:V4(old?.eye.x ?? camera.x,old?.eye.y ?? camera.y,old?.eye.z ?? camera.z,flag(o.parallax)),
            params:V4(Float(index),Float(o.history == 0 ? (o.giSPP<1 ? 24 : 12) : o.history),flag(reset),flag(o.path)),
            gi:V4(o.gi ? Float(o.bounces) : 0,o.giSPP,Float(o.giDiv),o.giRange),
            spec:V4(o.reflections ? Float(o.specBounces) : 0,o.specSPP,Float(o.specDiv),o.specRange),
            limits:V4(o.intensity,o.cutoff,o.transmission ? Float(o.interfaces) : 0,Float(o.caustics)),
            effects:V4(o.shadows ? Float(o.shadowSPP) : 0,o.shadowRange,o.sunSize*Float.pi/360,Float(o.detail.ray*16)*(o.colored ? 1 : -1)),
            medium:V4(o.ao ? Float(o.aoSPP) : 0,o.radius,Float(world.medium(at:camera).rawValue),range),
            sky:V4(Float(o.clouds),flag(o.fog),Float(climate.elapsed.truncatingRemainder(dividingBy:32768)),0),
            post:V4(flag(o.bloom),flag(o.motion),flag(o.focus),flag(o.vignette)),
            grading:V4(flag(o.grain),gain,Float(o.tone),o.hdr ? Float(UIScreen.main.currentEDRHeadroom) : 1),
            target:V4(V3(target),2/(w*x)),
            jitter:V4(j.x,j.y,old?.jitter.x ?? 0,old?.jitter.y ?? 0),edit:world.diffuseInvalidation(range:o.giRange),
            lamp:V4(Float(world.lights.count),flag(exposed),Float(o.usesPeripheralGI ? o.giPeriod : -o.giPeriod),
                    old?.sky.z ?? Float(climate.elapsed.truncatingRemainder(dividingBy:32768))),
            solar:V4(bodies.solar,o.shadowStrength),moon:V4(bodies.moon,bodies.lunarCover),
            weather:V4(climate.coverage,climate.rain,climate.wetness,climate.flash),
            atmosphere:V4(haze,climate.visibleDiameter*Float.pi/360,bodies.day,0))
        f.applyEnvironment(bodies,o)
        return (f,ViewState(view:view,projection:proj,jitter:j,vertical:2*atan(1/y)*180/Float.pi,dt:dt,reset:reset))
    }

    private func encode(_ p: Pipelines,_ t: Targets,_ cb: MTLCommandBuffer,_ o: Options,
                        _ uniform: Frame,_ i: Int,_ lights: [SceneEmitter], cacheActive: Bool = false) throws {
        var f = uniform
        #if !targetEnvironment(simulator)
        let radiance = cacheActive ? p.radiance : nil
        let audit = game.measuringRadiance
        let phase = audit ? game.radiancePhase : -1
        let sampleScene = radiance?.storage != nil && radiance?.samplingScene == false &&
            ((audit && radiance?.sceneSample?.phase != phase) || (game.options.debug && index%15 == 0))
        #endif
        p.animate(Double(f.sky.z))
        // Only raster needs the first opaque surface behind a medium. Reuse
        // the idle diffuse buffer and discard the intermediate depth.
        for layer in 0..<3 {
            let shadow = layer==0, behind = layer==1
            if behind && o.rt { continue }
            if shadow && (f.sun.w<=0 || game.measuringRadiance) { continue }
            let pass = MTLRenderPassDescriptor()
            pass.depthAttachment.texture = shadow ? t.shadow : t.depth
            pass.depthAttachment.loadAction = .clear; pass.depthAttachment.storeAction = behind ? .dontCare : .store
            pass.depthAttachment.clearDepth = 1
            if !shadow {
                pass.colorAttachments[0].texture = behind ? t.gi : t.codes
                pass.colorAttachments[0].loadAction = .clear; pass.colorAttachments[0].storeAction = .store
                pass.colorAttachments[0].clearColor = MTLClearColorMake(0,0,0,0)
            }
            let e = try checked(cb.makeRenderCommandEncoder(descriptor:pass))
            e.label = shadow ? "Shadow depth" : behind ? "Opaque depth" : "Primary visibility"
            e.setRenderPipelineState(shadow ? p.shadow : behind ? p.opaque : p.surface)
            e.setDepthStencilState(p.depth)
            e.setFragmentTexture(p.atlas,index:0)
            e.setFragmentBytes(p.slices,length:p.slices.count*4,index:4)
            var wind = V4(f.eye.x,f.eye.z,f.sky.z,f.weather.y)
            e.setFragmentBytes(&wind,length:16,index:5)
            if behind { e.setFragmentBytes(&f.eye,length:16,index:6) }
            p.geometry.draw(e,matrix:shadow ? f.light : f.clip)
            e.endEncoding()
        }
        func run(_ pipeline: MTLComputePipelineState, _ textures: [MTLTexture?],
                 ray: Bool = false, photons: Bool = false) throws {
            #if !targetEnvironment(simulator)
            let cache = ray && !photons ? radiance : nil
            let sample = cache != nil && sampleScene
            if sample, let cache {
                let clear = try checked(cb.makeBlitCommandEncoder())
                clear.fill(buffer:cache.sceneCounters,range:0..<32,value:0)
                clear.endEncoding()
            }
            var measure: UInt32 = o.rt && !photons && p.measurement != nil && DiffuseMeasurement.countsRays(index) ? 1 : 0
            if ray && measure != 0 {
                let blit = try checked(cb.makeBlitCommandEncoder())
                blit.fill(buffer:p.map,range:(512*512*4)..<p.map.length,value:0)
                blit.endEncoding()
            }
            #endif
            let enc = try checked(cb.makeComputeCommandEncoder())
            if pipeline === p.resolve {
                #if targetEnvironment(simulator)
                var measure: UInt32 = 0
                #endif
                enc.setBuffer(p.map,offset:512*512*4,index:2)
                enc.setBytes(&measure,length:4,index:5)
            }
            enc.label = ray ? (photons ? "Photons" : "Direct, GI, glossy, transmission and clouds") :
                pipeline === p.post ? "Postprocess" : pipeline === p.guides ? "Denoise guides" :
                pipeline === p.raster ? "Raster lighting" : "Temporal resolve"
            enc.setComputePipelineState(pipeline)
            enc.setBytes(&f,length:MemoryLayout<Frame>.stride,index:0)
            if ray || pipeline === p.raster || pipeline === p.guides {
                let sources = lights.isEmpty ? [SceneEmitter()] : lights
                enc.setBytes(sources,length:MemoryLayout<SceneEmitter>.stride*sources.count,index:3)
                enc.setBytes(p.slices,length:p.slices.count*4,index:4)
            }
            enc.setSamplerState(p.sampler,index:0)
            for (slot,texture) in textures.enumerated() { enc.setTexture(texture,index:slot) }
            #if !targetEnvironment(simulator)
            if ray {
                enc.setAccelerationStructure(p.geometry.scene,bufferIndex:1)
                enc.setBuffer(p.map,offset:0,index:2)
                if !photons {
                    enc.setBytes(&measure,length:4,index:5)
                    let storage = cache?.storage
                    var settings = SIMD4<UInt32>(storage == nil ? 0 : (cache?.epoch ?? 0),sample ? 1 : 0,audit ? 1 : 0,0)
                    if let storage {
                        enc.setBuffer(storage.addresses,offset:0,index:6)
                        enc.setBuffer(storage.values,offset:0,index:7)
                    } else {
                        var emptyAddress: UInt32 = 0
                        var emptySample = (V4.zero,V4.zero,V4.zero)
                        enc.setBytes(&emptyAddress,length:4,index:6)
                        enc.setBytes(&emptySample,length:RadianceGrid.sampleStride,index:7)
                    }
                    enc.setBytes(&settings,length:MemoryLayout<SIMD4<UInt32>>.stride,index:8)
                    enc.setBuffer(try checked(p.radiance).sceneCounters,offset:0,index:9)
                }
                p.geometry.declareSceneReads(enc)
            }
            #endif
            let grid = MTLSize(width:photons ? 512 : t.size.width,height:photons ? 512 : t.size.height,depth:1)
            let width = pipeline.threadExecutionWidth
            let rows = min(4,max(1,pipeline.maxTotalThreadsPerThreadgroup/width))
            enc.dispatchThreads(grid,threadsPerThreadgroup:MTLSize(width:width,height:rows,depth:1))
            enc.endEncoding()
        }
        if o.rt && o.caustics == 2 {
            let pass = try checked(p.photons,"Photon pipeline unavailable")
            let blit = try checked(cb.makeBlitCommandEncoder())
            blit.fill(buffer:p.map,range:0..<p.map.length,value:0)
            blit.endEncoding()
            try run(pass,[p.atlas],ray:true,photons:true)
        }
        let lighting = o.rt ? try checked(p.rt,"Ray pipeline unavailable") : p.raster
        try run(lighting,[p.atlas,t.depth,t.codes,t.shadow,t.raw,t.gi,t.spec,t.modulation,
                          o.rt ? t.history[1-i] : nil,o.rt ? t.guides[1-i] : nil],ray:o.rt)
        try run(p.resolve,[nil,t.depth,t.codes,nil,t.raw,t.gi,t.spec,t.history[1-i],t.guides[1-i],
                           t.history[i],t.guides[i],t.motion,t.local])
        // Resolve has already supplied camera motion for all pixels. Replace
        // only visible moving actor pixels, using their last rendered pose.
        let needsVelocity = t.generated != nil || t.jittered || o.motion
        try p.geometry.actorMotion(reset:f.params.z>0 || !needsVelocity) { current,old,ranges in
            let pass = MTLRenderPassDescriptor()
            pass.colorAttachments[0].texture = t.motion
            pass.colorAttachments[0].loadAction = .load; pass.colorAttachments[0].storeAction = .store
            pass.depthAttachment.texture = t.depth
            pass.depthAttachment.loadAction = .load; pass.depthAttachment.storeAction = .store
            let e = try checked(cb.makeRenderCommandEncoder(descriptor:pass))
            e.setRenderPipelineState(p.actorMotion)
            e.setDepthStencilState(p.sameDepth)
            e.setVertexBytes(&f,length:MemoryLayout<Frame>.stride,index:2)
            var size = SIMD2<Float>(Float(t.size.width),Float(t.size.height))
            e.setFragmentBytes(&size,length:8,index:0)
            for pair in ranges {
                e.setVertexBuffer(current,offset:pair.current.lowerBound*16,index:0)
                e.setVertexBuffer(old,offset:pair.old.lowerBound*16,index:1)
                e.drawPrimitives(type:.triangle,vertexStart:0,vertexCount:pair.current.count)
            }
            e.endEncoding()
        }
        // Resolve consumed raw lighting. Reuse that allocation for MetalFX input.
        let dest = t.size.mode != .off ? t.raw : t.output[i%t.output.count]
        try run(p.post,[t.history[i],t.guides[i],t.motion,dest,t.local,t.modulation])
        if !t.auxiliary.isEmpty { try run(p.guides,[p.atlas,t.depth,t.codes]+t.auxiliary) }
        #if !targetEnvironment(simulator)
        if sampleScene { radiance?.sampleScene(cb,frame:index,phase:phase) }
        #endif
    }
    #if !targetEnvironment(simulator)
    private func updateRadiance(_ p: Pipelines,_ t: Targets,_ uniform: Frame,_ lights: [SceneEmitter],
                                now: Double, cap: Int, rate: Int) throws {
        guard let cache = p.radiance, let storage = cache.storage, let scene = p.geometry.scene else { return }
        let frameBudget = 1000 / Double(max(cap,30))
        // These latest command-buffer spans can overlap and can be from
        // different frames. Their maximum is a pressure signal only.
        let demand = max(gpuMS,max(fxMS,interpMS))
        let load = demand > frameBudget*1.25 ? 3 : demand > frameBudget ? 2 :
            (demand > frameBudget*0.8 || (cache.lastGPU ?? 0) > 1.5 ? 1 : 0)
        let thermal = ProcessInfo.processInfo.thermalState
        if thermal == .critical { return }
        let work = RadianceGrid.updateBudget(rate:rate,pressure:max(load,thermal == .serious ? 3 : 0))
        guard let batch = cache.batch(now:now,paths:work.paths) else { return }
        let update = try checked(p.queue.makeCommandBuffer())
        update.label = "Independent GI update"
        let clear = try checked(update.makeBlitCommandEncoder())
        clear.fill(buffer:cache.counters,range:0..<32,value:0)
        clear.endEncoding()
        let enc = try checked(update.makeComputeCommandEncoder())
        enc.label = "Triangle RT radiance cache update"
        var f = uniform
        let sources = lights.isEmpty ? [SceneEmitter()] : lights
        var args = SIMD4<UInt32>(UInt32(batch.first),cache.epoch,UInt32(truncatingIfNeeded:cache.completedUpdates),
                                  game.measuringRadiance && cache.completedUpdates%13 == 0 ? 1 : 0)
        enc.setComputePipelineState(cache.pipeline)
        enc.setBytes(&f,length:MemoryLayout<Frame>.stride,index:0)
        enc.setAccelerationStructure(scene,bufferIndex:1)
        enc.setBuffer(cache.counters,offset:0,index:2)
        enc.setBytes(sources,length:MemoryLayout<SceneEmitter>.stride*sources.count,index:3)
        enc.setBytes(p.slices,length:p.slices.count*4,index:4)
        enc.setBytes(&args,length:MemoryLayout<SIMD4<UInt32>>.stride,index:5)
        enc.setBuffer(storage.jobs,offset:0,index:6)
        enc.setBuffer(storage.values,offset:0,index:7)
        enc.setTexture(p.atlas,index:0)
        enc.setTexture(t.shadow,index:1)
        enc.setSamplerState(p.sampler,index:0)
        p.geometry.declareSceneReads(enc)
        enc.dispatchThreads(MTLSize(width:batch.count,height:1,depth:1),
                            threadsPerThreadgroup:MTLSize(width:cache.pipeline.threadExecutionWidth,height:1,depth:1))
        enc.endEncoding()
        // The same tracked queue orders AS builds, cache reads and writes.
        // Keep the cache out of the current frame's presentation dependency.
        cache.submit(update,now:now,hz:work.hz,first:batch.first,count:batch.count)
    }
    #endif
    private func stop(_ reason: String) {
        guard game.world != nil else { return }
        generation += 1
        previous = nil; pending = nil
        #if !targetEnvironment(simulator)
        gpu?.geometry.invalidateAcceleration()
        #endif
        if game.change != nil {
            if let previousTargets {
                buffers = previousTargets
                gpu?.geometry.outputHeadroom = previousTargets.outputBytes
            }
            previousTargets = nil
            staging = nil
            game.rollbackOptions(reason)
            #if targetEnvironment(simulator)
            smoke.rolledBack(game,buffers?.size.outHeight)
            #endif
            return
        }
        let now = CACurrentMediaTime()
        retry.failed(now)
        stableSince = 0
        if retry.exhausted {
            game.fail("Retry limit reached. "+reason)
            retry = RetryWindow()
        } else {
            game.suspend("Renderer retry \(retry.failures) · "+reason,seconds:retry.next-now)
        }
    }
    private func submit(_ cb: MTLCommandBuffer, _ stage: Int) {
        let token = generation
        let epoch = measurementEpoch
        let transaction = staging
        #if targetEnvironment(simulator)
        let submittedView = game.cut
        #endif
        outstanding += 1
        let queued = CACurrentMediaTime()
        cb.addCompletedHandler { [weak self, retained = buffers] command in
            _ = retained
            let begin = command.gpuStartTime, end = command.gpuEndTime
            let elapsed = (end-begin)*1000
            let reason = command.error?.localizedDescription
            DispatchQueue.main.async {
                guard let self else { return }
                self.outstanding -= 1
                if stage==0 { self.busy -= 1 }
                guard token == self.generation else { return }
                if let reason {
                    if self.game.change == nil { self.buffers = nil }
                    self.stop("GPU stage \(stage) · "+reason)
                    return
                }
                if stage == 3, let transaction, transaction == self.staging {
                    self.game.commitOptions(transaction)
                    self.previousTargets = nil
                    self.staging = nil
                }
                #if targetEnvironment(simulator)
                if stage == 3,submittedView == self.game.cut,let size = retained?.size {
                    self.smoke.shown(self.game,size)
                }
                #endif
                guard self.measurementEpoch == epoch else { return }
                self.metrics.gpuWindow(start:begin,end:end)
                if stage == 0 { self.metrics.timing(12,(begin-queued)*1000) }
                self.metrics.timing(stage,elapsed)
                switch stage {
                case 0: self.gpuMS = elapsed; self.rendered += 1
                case 1: self.fxMS = elapsed
                case 2: self.interpMS = elapsed
                default: break
                }
            }
        }
        cb.commit()
    }

    private func present(_ texture: MTLTexture, _ view: MTKView, _ p: Pipelines, _ frame: Frame,generated: Bool,previewOnly: Bool = false) throws {
        let acquisition = CACurrentMediaTime()
        #if targetEnvironment(simulator)
        let candidate = smoke.missDrawable(game) ? nil : view.currentDrawable
        #else
        let candidate = view.currentDrawable
        #endif
        metrics.timing(7,(CACurrentMediaTime()-acquisition)*1000)
        guard let drawable = candidate else {
            if previewOnly { return }
            metrics.unavailable()
            if waiting.missed(CACurrentMediaTime()) { throw RenderFailure("Display drawable unavailable") }
            // Retry a real frame without re-encoding it. If an interpolated
            // frame is missed, the corresponding real frame still goes next.
            if !generated { pending = texture }
            return
        }
        if !previewOnly { waiting = DrawableWait() }
        let cmd = try checked(p.queue.makeCommandBuffer(),"Display command buffer unavailable")
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = drawable.texture
        pass.colorAttachments[0].loadAction = .dontCare; pass.colorAttachments[0].storeAction = .store
        let encoder = try checked(cmd.makeRenderCommandEncoder(descriptor:pass),"Display encoder unavailable")
        encoder.setRenderPipelineState(p.display)
        encoder.setFragmentTexture(texture,index:0)
        var adjustment = SIMD2<Float>(game.options.sharpening,game.options.contrast)
        encoder.setFragmentBytes(&adjustment,length:MemoryLayout<SIMD2<Float>>.stride,index:0)
        encoder.drawPrimitives(type:.triangle,vertexStart:0,vertexCount:3)
        let alpha = Float(game.hud.outlineOpacity ?? 0.35)
        if frame.target.y >= 0,alpha>0,let targets = buffers {
            var f = frame
            var size = V4(Float(texture.width),Float(texture.height),Float(targets.size.width),Float(targets.size.height))
            var style = SIMD2<Float>(generated ? 0.5 : 0,alpha)
            encoder.setRenderPipelineState(p.outline)
            encoder.setVertexBytes(&f,length:MemoryLayout<Frame>.stride,index:0)
            encoder.setVertexBytes(&size,length:16,index:1)
            encoder.setVertexBytes(&style,length:8,index:2)
            encoder.setFragmentTexture(targets.depth,index:1)
            encoder.drawPrimitives(type:.triangle,vertexStart:0,vertexCount:72)
        }
        encoder.endEncoding()
        if previewOnly {
            // Same queue as the last upscale. No history, counters or settings commit.
            cmd.present(drawable)
            cmd.commit()
            return
        }
        #if !targetEnvironment(simulator)
        let epoch = measurementEpoch
        drawable.addPresentedHandler { [weak self] frame in
            let stamp = frame.presentedTime
            DispatchQueue.main.async {
                guard let self,self.measurementEpoch==epoch else { return }
                self.metrics.presented(stamp,generated:generated)
                guard stamp>0 else { return }
                self.shown += 1
                if generated { self.generated += 1 }
            }
        }
        #endif
        cmd.present(drawable)
        submit(cmd,3)
    }
    func draw(in view: MTKView) {
        #if !targetEnvironment(simulator)
        if game.pressure { gpu?.radiance?.release() }
        #endif
        if preview != nil, game.panel == .settings, game.active, game.suspension == nil,
           let p = gpu, let t = buffers, let frame = previous, index>0 {
            let slot = (index-1)%2
            let actual = t.output[slot%t.output.count]
            #if canImport(MetalFX)
            let rawPreview = t.size.mode != .off && !t.scaled
            #else
            let rawPreview = t.size.mode != .off
            #endif
            let requested = V3(game.options.nightBrightness,game.options.intensity,game.options.shadowStrength)
            if requested != previewLight, let world = game.world, var options = renderedOptions, var camera = renderedCamera,
               !game.measuring, !game.pressure, ProcessInfo.processInfo.thermalState != .critical {
                // Reuse the last valid scene and targets. Never tick gameplay or
                // apply pending layout/RT changes while dragging a light control.
                guard !previewBusy else { return }
                let now = CACurrentMediaTime()
                if now < nextPreview {
                    previewBusy = true
                    DispatchQueue.main.asyncAfter(deadline:.now()+(nextPreview-now)) { [weak self, weak view] in
                        guard let self else { return }
                        self.previewBusy = false
                        if self.preview != nil && self.game.panel == .settings { view?.draw() }
                    }
                    return
                }
                nextPreview = now+1.0/20
                #if !targetEnvironment(simulator)
                if options.rt && p.geometry.scene == nil { return }
                #endif
                options.nightBrightness = requested.x
                options.intensity = requested.y
                options.shadowStrength = requested.z
                var lit = frame
                let bodies = Celestial(world.save.time,world.save.climate ?? Climate())
                lit.applyEnvironment(bodies,options)
                lit.limits.x = requested.y
                lit.params.z = 1
                do {
                    let cmd = try checked(p.queue.makeCommandBuffer())
                    try encode(p,t,cmd,options,lit,slot,world.lights)
                    #if canImport(MetalFX)
                    camera.reset = true
                    if t.scaled { t.upscale(cmd,camera,slot) }
                    #endif
                    previewBusy = true
                    previewLight = requested
                    cmd.addCompletedHandler { [weak self, weak view] command in
                        let failed = command.error != nil
                        DispatchQueue.main.async {
                            guard let self else { return }
                            self.previewBusy = false
                            if failed { self.previewLight = nil; return }
                            if self.preview != nil && self.game.panel == .settings &&
                                requested != V3(self.game.options.nightBrightness,self.game.options.intensity,self.game.options.shadowStrength) {
                                view?.draw()
                            }
                        }
                    }
                    cmd.commit()
                    try present(rawPreview ? t.raw : actual,view,p,lit,generated:false,previewOnly:true)
                } catch { previewLight = nil }
                return
            }
            // A missed preview can be retried on the next slider change.
            let relit = renderedOptions.map { requested != V3($0.nightBrightness,$0.intensity,$0.shadowStrength) } ?? false
            try? present(relit && rawPreview && previewLight == requested ? t.raw : actual,
                         view,p,frame,generated:false,previewOnly:true)
            return
        }
        if gpu == nil && !game.paused { prepare(); return }
        guard !game.paused, let world = game.world, let p = gpu, let device = game.device,
              view.bounds.height>0, view.bounds.width>0 else { return }
        let now = CACurrentMediaTime()
        let cpuStart = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
        if lastCut != game.cut { waiting = DrawableWait() }
        if staging != game.change?.id {
            guard outstanding == 0 else { return }
            staging = game.change?.id
            previousTargets = staging == nil ? nil : buffers
            adaptive = 0
        }
        let state = ProcessInfo.processInfo.thermalState
        let maxHz = view.window?.screen.maximumFramesPerSecond ?? UIScreen.main.maximumFramesPerSecond
        let plan = policy.plan(game.options,hardware:game.features.hardware,
            interpolation:game.features.interpolation,display:maxHz,heat:Heat(rawValue:state.rawValue) ?? .critical,
            pressure:game.pressure,now:now)
        #if !targetEnvironment(simulator)
        p.geometry.limitBuildCaches(plan.trim)
        #endif
        if plan.trim { world.stream(plan.options.distance); p.geometry.purgeDistant(world) }
        if plan.pause {
            pending = nil
            game.suspend("Critical temperature. Cooling down.",seconds:5)
            return
        }
        let simulationStart = CACurrentMediaTime()
        // Tick independently of the rendered FPS cap, interpolation and GPU back pressure.
        world.simulationChunks = plan.options.detail.simulation
        world.aimOffset = Reticle(game.hud[.crosshair],width:Float(view.bounds.width),
                                   height:Float(view.bounds.height),fov:plan.options.fov).offset
        game.updateCamera(now)
        if tickCut != game.cut { tickCut = game.cut; tickClock = TickClock() }
        let steps = tickClock.count(at:now)
        if !game.measuring && world.chunks[tile(cell(world.save.player.position))] != nil {
            for _ in 0..<steps {
                let input = game.consumeInput()
                switch game.cameraMode {
                case .photo: game.camera.fly(input,creative:world.save.survival == nil,read:world.read)
                case .cinema:
                    world.update(Float(TickClock.step),Controls(),lockPlayer:true)
                    if !world.safeForCinema { game.exitCamera() }
                case .player: world.update(Float(TickClock.step),input)
                }
            }
        }
        metrics.timing(8,(CACurrentMediaTime()-simulationStart)*1000)
        if let frame = pending, let previous, lastCut == game.cut {
            pending = nil
            do { try present(frame,view,p,previous,generated:false) }
            catch { stop(error.localizedDescription) }
            return
        }
        pending = nil
        guard busy<2 else { metrics.backPressure(); return }
        var o = plan.options
        let cacheActive = o.rt && o.gi && world.save.terrain.kind == .observatory &&
            (!game.measuring || game.measuringRadiance)
        if cacheActive { o.path = true; o.bounces = max(2,o.bounces) }
        if game.cameraMode == .photo {
            o.fov = game.photoFOV; o.exposure = game.photoExposure; o.autoExposure = false
        }
        if o.rt && p.rt == nil { prepareRayKernel(p,photons:false); return }
        if o.rt && o.caustics == 2 && p.photons == nil { prepareRayKernel(p,photons:true); return }
        o.hdr = o.hdr && game.features.edr
        let cap = plan.cap
        if now+0.001 < nextRender && lastCut == game.cut { return }
        // Carry display-link rounding error across non-divisor caps such as 90 on 120 Hz.
        nextRender = max(now-0.9/Double(maxHz),nextRender) + 1/Double(cap)
        let qualityStep = cacheActive ? max(0,adaptive-1) : adaptive
        if o.dynamic && qualityStep>0 && o.scaling != .off {
            let levels = Quality.allCases
            o.quality = levels[min(levels.count-1,(levels.firstIndex(of:o.quality) ?? 0)+qualityStep)]
        }
        if o.adaptive && adaptive>0 {
            if !cacheActive { o.giSPP = max(0.25,o.giSPP/Float(1<<adaptive)) }
            o.specSPP = max(0.25,o.specSPP/Float(1<<adaptive))
        }
        let dims = Dimensions(o,Float(view.bounds.width/view.bounds.height),game.features)
        do {
            let resize = buffers?.size != dims
            if resize && outstanding != 0 { return }
            let replacement = resize ? try Targets(device,dims) : nil
            try p.updateSampler(o)
            if let replacement {
                buffers = replacement
                p.geometry.outputHeadroom = replacement.outputBytes
                #if targetEnvironment(simulator)
                if smoke.injectFailure && staging != nil { throw RenderFailure("Simulator test fault after replacing targets") }
                #endif
                game.record("Targets \(replacement.targetBytes>>20) MiB · color set \(replacement.outputBytes>>20) MiB · Metal working-set hint \(device.recommendedMaxWorkingSetSize>>20) MiB")
                previous = nil
                fxMS = 0; interpMS = 0
            }
            let outputSize = CGSize(width:dims.outWidth,height:dims.outHeight)
            if view.drawableSize != outputSize { view.drawableSize = outputSize }
            if let layer = view.layer as? CAMetalLayer, layer.wantsExtendedDynamicRangeContent != o.hdr {
                layer.wantsExtendedDynamicRangeContent = o.hdr
            }
            guard let t = buffers else { return }
            let requestedRate = t.generated != nil ? cap*2 : cap
            let hz = maxHz % requestedRate == 0 ? requestedRate : maxHz
            if view.preferredFramesPerSecond != hz { view.preferredFramesPerSecond = hz }
            if game.measuringField {
                // Only the unsaved validation world follows this camera.
                // Advance the stream center before constructing this frame.
                let elapsed = probeClock.projected(now,view:game.cut)
                world.save.player = CameraProbe.fieldPose(elapsed)
                world.save.climate?.elapsed = elapsed
            }
            let streamStart = CACurrentMediaTime()
            world.stream(o.distance)
            let geometryStart = CACurrentMediaTime()
            metrics.timing(9,(geometryStart-streamStart)*1000)
            let uniformReset = lastCut != game.cut || previous == nil
            let scene = p.geometry
            let drain = o.rt && scene.fillingAcceleration
            let uploadKey = drain ? nil : world.ready.first?.0
            if !drain {
                try scene.horizon(world,o.detail)
                guard scene.ingest(world) else { game.reduceMemory(); stop("Geometry allocation failed"); return }
            }
            world.meshUploaded(uploadKey)
            let avatar = world.save.player
            var stateForView = world.save
            var eye = avatar.camera(world.read)
            if game.cameraMode == .cinema {
                (stateForView.player,eye) = game.camera.orbit(avatar,at:now,read:world.read)
            } else if game.cameraMode == .photo, let photo = game.camera.photo {
                stateForView.player = photo; eye = photo.eyes
            }
            if !drain { try scene.animate(world,eye:eye,now:world.save.climate?.elapsed ?? 0,mode:game.cameraMode) }
            metrics.timing(10,(CACurrentMediaTime()-geometryStart)*1000)
            let cb = try checked(p.queue.makeCommandBuffer())
            #if !targetEnvironment(simulator)
            let asStart = CACurrentMediaTime()
            let ready = try scene.update(cb,enabled:o.rt)
            metrics.timing(11,(CACurrentMediaTime()-asStart)*1000)
            if o.rt && !ready {
                submit(cb,4)
                return
            }
            #else
            scene.invalid = false
            #endif
            var warmed = false
            if game.measuring {
                let cold = probeClock.seconds == nil
                let ready = !plan.trim && world.detailResident && world.ready.isEmpty
                    && scene.horizonResident(world,o.detail)
                probeClock.advance(now,ready:ready,view:game.cut)
                warmed = cold && probeClock.seconds != nil
                if warmed { game.record("T15 reference terrain resident · starting camera timer") }
                let elapsed = probeClock.seconds ?? 0
                #if !targetEnvironment(simulator)
                if game.measuringRadiance, let cache = p.radiance, probeClock.seconds != nil {
                    let sample = cache.sceneSample
                    game.radianceStep(elapsed,
                        converged:RadianceGrid.auditConverged(valid:cache.occupied,slots:cache.storage?.samples ?? 0,
                                                            sweeps:cache.sweeps),
                        sample:sample?.phase == game.radiancePhase ? sample?.auditSignature : nil,
                        snapshot:{ cache.auditSnapshot() })
                }
                #endif
                if !game.measuringField {
                    if game.measuringRadiance { stateForView.player = game.radiancePose(elapsed) }
                    else { stateForView.player = game.measuringDiffuse ? CameraProbe.diffusePose(elapsed) : CameraProbe.pose(elapsed) }
                    eye = stateForView.player.camera(world.read)
                }
            }
            world.refreshLights(at:cacheActive ? V3(0,36,0) : eye)
            let oldPosition = previous.map { V3($0.eye.x,$0.eye.y,$0.eye.z) } ?? eye
            let interval = clock.interval(now,reset:uniformReset)
            let cut = uniformReset || (previous?.params.w ?? 0) != flag(o.path)
                || simd_distance(oldPosition,eye)>3
            // A long gap breaks frame interpolation. Valid diffuse history
            // on unchanged surfaces can still be reprojected after a stall.
            let reset = cut || interval>0.25
            let dt = reset ? 1/Float(cap) : Float(interval)
            var (uniform,viewState) = uniforms(stateForView,eye,world,t,o,dt,cut)
            #if !targetEnvironment(simulator)
            if cacheActive, let cache = p.radiance {
                let epoch = cache.epoch
                let affected = RadianceGrid.affected(uniform.edit,
                                                      transportReach:2*uniform.gi.w+max(48,uniform.effects.y))
                cache.prepare(world,device:device,now:now,pressure:game.pressure,tier:o.radianceCapacityMiB ?? 512,
                              topologyChanged:RadianceGrid.affected(world.invalidation,transportReach:0),
                              relight:affected,sun:uniform.sun,
                              sky:V4(uniform.sky.w,uniform.weather.w,uniform.gi.w,
                                     uniform.atmosphere.w+2*uniform.solar.w+4*uniform.eye.w+8*uniform.previous.w),
                              lights:world.lights)
                if epoch != cache.epoch { uniform.edit = V4(0,36,0,250) }
                if cache.storage != nil { uniform.gi.z = 4 }
            } else { p.radiance?.release() }
            #endif
            var camera = viewState
            camera.reset = reset
            let i = index%2
            try encode(p,t,cb,o,uniform,i,world.lights,cacheActive:cacheActive)
            #if !targetEnvironment(simulator)
            if o.rt,let seconds = probeClock.seconds,let measurement = p.measurement {
                try measurement.sample(cb,p,t,uniform,world.lights,index:index,elapsed:seconds,game:game)
            }
            #endif
            if uniformReset || warmed {
                measurementEpoch &+= 1
                metrics = FrameMetrics()
                start = now; rendered = 0; shown = 0; generated = 0
            }
            busy += 1
            submit(cb,0)
            world.lightingSubmitted()
            #if canImport(MetalFX)
            if t.scaled {
                let fx = try checked(p.queue.makeCommandBuffer())
                t.upscale(fx,camera,i); submit(fx,1)
            } else if t.size.mode != .off {
                let fx = try checked(p.queue.makeCommandBuffer())
                let pass = MTLRenderPassDescriptor()
                pass.colorAttachments[0].texture = t.output[i%t.output.count]
                pass.colorAttachments[0].loadAction = .dontCare; pass.colorAttachments[0].storeAction = .store
                let enc = try checked(fx.makeRenderCommandEncoder(descriptor:pass))
                enc.setRenderPipelineState(p.display)
                enc.setFragmentTexture(t.raw,index:0)
                // Intermediate linear fallback feeds interpolation. Grade only the final presentation.
                var neutral = SIMD2<Float>(0,1)
                enc.setFragmentBytes(&neutral,length:MemoryLayout<SIMD2<Float>>.stride,index:0)
                enc.drawPrimitives(type:.triangle,vertexStart:0,vertexCount:3)
                enc.endEncoding(); submit(fx,1)
            }
            #endif
            let actual = t.output[i%t.output.count]
            if game.capture && game.cameraMode == .photo {
                game.capture = false
                game.takePhoto(actual,on:p.queue)
            }
            #if canImport(MetalFX)
            if let generated = t.generated {
                let fx = try checked(p.queue.makeCommandBuffer())
                t.interpolate(fx,camera,i); submit(fx,2)
                if !reset {
                    try present(generated,view,p,uniform,generated:true)
                    pending = actual
                } else { try present(actual,view,p,uniform,generated:false) }
            } else { try present(actual,view,p,uniform,generated:false) }
            #else
            try present(actual,view,p,uniform,generated:false)
            #endif
            #if !targetEnvironment(simulator)
            if cacheActive && !game.radianceFrozen {
                try updateRadiance(p,t,uniform,world.lights,now:now,cap:cap,rate:o.radianceRate ?? 0)
            }
            #endif
            let wallMS = (CACurrentMediaTime()-now)*1000
            cpuMS = max(0,Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID))-Double(cpuStart))/1e6
            metrics.record(uniformReset || warmed ? 0 : interval*1000,bytes:device.currentAllocatedSize,uploaded:uploadKey != nil)
            metrics.timing(5,wallMS)
            metrics.timing(6,cpuMS)
            metrics.timing(14,max(0,wallMS-cpuMS))
            if !uniformReset { metrics.heat(interval*1000,state == .serious) }
            clock.submitted(now)
            lastCut = game.cut
            renderedCamera = camera
            renderedOptions = o
            previewLight = V3(o.nightBrightness,o.intensity,o.shadowStrength)
            previous = uniform; index += 1
            if stableSince == 0 { stableSince = now }
            if now-stableSince >= 10 && retry.failures > 0 { retry = RetryWindow() }
            let elapsed = now-start
            if elapsed>=1 {
                let r = Int((Double(rendered)/elapsed).rounded())
                #if !targetEnvironment(simulator)
                let s = Int((Double(shown)/elapsed).rounded())
                let g = Int((Double(generated)/elapsed).rounded())
                #endif
                let backend = o.rt ? (o.path ? "Path" : "Hybrid RT") : "Raster"
                let label = "\(backend) · \(t.mode) · \(dims.width)×\(dims.height) → \(dims.outWidth)×\(dims.outHeight)"
                let ms = String(format:"CPU %.1f  scene GPU %.1f  scale %.1f  interpolate %.1f ms",cpuMS,gpuMS,fxMS,interpMS)
                if applied != label {
                    applied = label
                    game.record(label+" · "+device.name+" · "+UIDevice.current.systemVersion)
                }
                #if targetEnvironment(simulator)
                let presentation = "presented FPS unavailable in Simulator"
                #else
                let presentation = "\(s) presented · \(g) generated/s"
                #endif
                let central = min(1,o.giSPP)
                let edge = o.usesPeripheralGI ? min(1,max(0.25,o.giSPP/2)) : central
                func refresh(_ rate: Float) -> Int { Int(100*max(0.25,rate/Float(o.giPeriod))/rate) }
                let cadence = o.gi ? " · stable visits center \(refresh(central))% edge \(refresh(edge))%" : ""
                var cacheInfo = ""
                #if !targetEnvironment(simulator)
                if cacheActive, let cache = p.radiance {
                    let updates = max(0,cache.completedUpdates-cacheUpdateCount)
                    cacheUpdateCount = cache.completedUpdates
                    let hz = Double(updates)/elapsed
                    let allocated = cache.storage?.bytes ?? 0
                    let possible = cache.storage?.samples ?? 0
                    let occupied = cache.occupied
                    let sample = cache.sceneSample
                    let hitRate = sample?.hitRate
                    let rate = hitRate.map { String(format:"%.1f%%",100*$0) } ?? "waiting"
                    let update = cache.lastGPU.map { String(format:"%.2f ms",$0) } ?? "waiting"
                    let frameTimes = metrics.realFrameTimes
                    let timing = frameTimes.map { String(format:"Frame avg %.1f, P95 %.1f ms", $0.x,$0.y) } ?? "Waiting for frame times"
                    cacheInfo = "\n\(timing)\nGI update \(update) · \(String(format:"%.1f",hz)) Hz" +
                        " · \(allocated>>10) KiB allocated · \(occupied*RadianceGrid.sampleStride>>10) KiB occupied" +
                        " · coverage \(occupied)/\(possible) · hits \(rate)" +
                        "\nFootprint \(cache.footprint>>20) MiB · headroom \(cache.available>>20) MiB"
                    if game.measuringRadiance {
                        let seconds = probeClock.seconds ?? 0
                        var row: [String: Any] = [
                            "seconds": seconds, "renderedFPS": Double(rendered)/elapsed, "presentedFPS": Double(shown)/elapsed,
                            "generatedFPS": Double(generated)/elapsed, "sceneCommandGPUms": gpuMS, "scaleCommandGPUms": fxMS,
                            "interpolationCommandGPUms": interpMS, "cacheUpdateHz": hz, "cacheEpoch": cache.epoch,
                            "phase": game.radiancePhase, "coverageSweeps": cache.sweeps, "cacheEvictions": cache.evictions,
                            "lastCacheReset": cache.lastReset,
                            "cacheAllocatedBytes": allocated, "cacheValidSamples": occupied, "cacheSampleSlots": possible,
                            "geometryVerifiedProbeUpdates": cache.verified, "rejectedProbeUpdates": cache.rejected,
                            "probeUpdatesWithSecondSegmentLight": cache.secondBounce, "sampledUpdateIntersections": cache.rays,
                            "metalAllocatedBytes": device.currentAllocatedSize, "footprintBytes": cache.footprint,
                            "availableProcessBytes": cache.available, "thermalState": state.rawValue,
                            "emitterRemoved": game.radianceEdited
                        ]
                        row["cacheHitRateSample"] = hitRate
                        row["lookupFrame"] = sample?.frame
                        row["lookupFrameAge"] = sample.map { index-$0.frame }
                        row["lookupPhase"] = sample?.phase
                        row["lookupEpoch"] = sample?.epoch
                        row["lookupValidAtSubmission"] = sample?.validAtSubmission
                        row["lookupHits"] = sample?.hits
                        row["lookupMappedCold"] = sample?.cold
                        row["lookupUnmapped"] = sample?.outside
                        row["lookupFallbackPaths"] = sample?.fallback
                        row["cacheUpdateCommandGPUms"] = cache.lastGPU
                        row["realFrameAverageMs"] = frameTimes?.x
                        row["realFrameP95Ms"] = frameTimes?.y
                        game.recordRadiance(row,seconds:seconds,thermal:state)
                    }
                } else if cacheActive {
                    cacheInfo = "\nRadiance cache unavailable"
                }
                #endif
                let info = "\(r) rendered · \(presentation)\n\(ms)\n\(label)\n" +
                    "\(world.chunks.count) loaded · \(scene.proxyCount) proxy tiles · Metal \(device.currentAllocatedSize>>20) MiB · heat \(state.rawValue)\n" +
                    "Simulation \(o.detail.simulation) · detail \(o.distance) · ray \(o.rt ? o.detail.ray : 0) · horizon \(o.detail.horizon)\n" +
                    "Fixed GI shading requested \(game.options.peripheralGI == true) · active \(o.usesPeripheralGI)\(cadence)\n" +
                    "Asked \(game.options.preset.rawValue) · \(game.options.output)p · \(game.options.quality.rawValue) · RT \(game.options.rt)\n" +
                    "Active \(o.distance) chunks · GI \(o.gi ? o.bounces : 0)b \(o.gi ? o.giSPP : 0) / \(o.giDiv) · glossy \(o.reflections ? o.specSPP : 0) / \(o.specDiv)\n" +
                    "FG requested \(game.options.interpolate) · active \(t.generated != nil) · render cap \(cap)"+cacheInfo
                var notices: [String] = []
                if !game.saveWarning.isEmpty { notices.append(game.saveWarning) }
                if o.rt != game.options.rt { notices.append("RT inactive") }
                if !game.features.hardware && game.options.rt { notices.append("Needs Apple9 ray tracing") }
                if plan.limitedByHeat { notices.append("Thermal pacing · \(cap) FPS") }
                if plan.limitedByDisplay { notices.append("Display pacing · \(cap) FPS") }
                if game.pressure { notices.append("Memory warning · trimming distant chunks") }
                if o.hdr != game.options.hdr { notices.append("SDR only") }
                if game.options.interpolate && t.generated == nil { notices.append("MetalFX interpolation unsupported by OS or device") }
                if o.distance != game.options.distance || o.quality != game.options.quality || o.giSPP != game.options.giSPP ||
                   t.mode == "Linear fallback" || (game.options.scaling != .off && dims.mode == .off) || (game.options.scaling == .temporal && !t.jittered) {
                    notices.append(label+" · GI \(o.giSPP) spp")
                }
                if !world.message.isEmpty { notices.append(world.message) }
                let auditPhases = ["Converging static cache","Capturing baseline","Rotating 360°","Verifying original pose","Checking lighting edit"]
                let phase = game.measuringRadiance ? auditPhases[game.radiancePhase]+"\n" :
                    (game.measuring ? probeClock.phase+"\n" : "")
                game.stats = phase+info; game.warning = notices.joined(separator:" · ")
                if game.options.debug {
                    #if targetEnvironment(simulator)
                    let counters = "Rendered \(rendered) in \(elapsed) s · presentation counters unavailable"
                    #else
                    let counters = "Rendered \(rendered) · presented \(shown) · generated presented \(generated) in \(elapsed) s\n"+metrics.displaySummary+"\n"+scene.buildReport+" · "+world.meshReport
                    #endif
                    game.record(game.stats+"\n"+counters+"\n"+metrics.summary+"\n"+metrics.timings+"\n"+game.warning)
                }
                let budget = 1000/Double(cap)
                let work = cacheActive ? max(gpuMS,max(fxMS,interpMS)) : gpuMS+fxMS+interpMS
                if work>budget*1.08 { adaptive = min(2,adaptive+1) }
                if work<budget*0.67 { adaptive = max(0,adaptive-1) }
                start = now; rendered = 0; shown = 0; generated = 0
            }
        } catch {
            if error.localizedDescription.contains("allocation") || error.localizedDescription.contains("geometry limit") {
                game.reduceMemory()
            }
            stop(error.localizedDescription)
        }
    }
}
