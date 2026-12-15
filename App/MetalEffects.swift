import MetalKit
#if canImport(MetalFX)
import MetalFX
#endif

struct Features {
    var hardware = false, spatial = false, temporal = false, interpolation = false, denoising = false
    var edr = false, metal4 = false
    var variableRasterization = false
    init(_ d: MTLDevice?) {
        guard let d else { return }
        variableRasterization = d.supportsRasterizationRateMap(layerCount:1)
        #if !targetEnvironment(simulator)
        hardware = d.supportsRaytracing && d.supportsFamily(.apple9)
        #endif
        #if canImport(MetalFX)
        spatial = MTLFXSpatialScalerDescriptor.supportsDevice(d)
        temporal = MTLFXTemporalScalerDescriptor.supportsDevice(d)
        edr = UIScreen.main.potentialEDRHeadroom > 1
        if #available(iOS 26.0,*) {
            metal4 = d.supportsFamily(.metal4)
            interpolation = MTLFXFrameInterpolatorDescriptor.supportsDevice(d)
            denoising = MTLFXTemporalDenoisedScalerDescriptor.supportsDevice(d)
        }
        #endif
    }
}

struct Dimensions: Equatable {
    var width, height, outWidth, outHeight: Int
    var mode: Scaling
    var generate, denoise: Bool
    init(_ o: Options, _ aspect: Float, _ features: Features) {
        mode = o.scaling
        if mode == .temporal && !features.temporal { mode = .spatial }
        if mode == .spatial && !features.spatial { mode = .off }
        let ratio = mode == .off ? 1 : o.quality.scale
        outHeight = o.output
        outWidth = Int((Float(o.output)*aspect/2).rounded())*2
        width = Int((Float(outWidth)*ratio/2).rounded())*2
        height = Int((Float(outHeight)*ratio/2).rounded())*2
        generate = features.interpolation && o.interpolate
        denoise = features.denoising && mode == .temporal && o.rt
    }
}

func targetTexture(_ device: MTLDevice,_ format: MTLPixelFormat,_ w: Int,_ h: Int) throws -> MTLTexture {
    let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat:format,width:w,height:h,mipmapped:false)
    desc.storageMode = .private
    desc.usage = format == .depth32Float ? [.renderTarget,.shaderRead] : [.renderTarget,.shaderRead,.shaderWrite]
    return try checked(device.makeTexture(descriptor:desc))
}

struct ViewState {
    var view, projection: simd_float4x4
    var jitter: SIMD2<Float>
    var vertical, dt: Float
    var reset: Bool
}

#if canImport(MetalFX)
@available(iOS 26.0,*)
private final class Interpolation {
    let fx: MTLFXFrameInterpolator
    let image: MTLTexture
    init?(_ device: MTLDevice,_ size: Dimensions) {
        let d = MTLFXFrameInterpolatorDescriptor()
        d.inputWidth = size.width; d.inputHeight = size.height
        d.outputWidth = size.outWidth; d.outputHeight = size.outHeight
        d.colorTextureFormat = .rgba16Float; d.outputTextureFormat = .rgba16Float
        d.depthTextureFormat = .depth32Float; d.motionTextureFormat = .rg16Float
        guard let effect = d.makeFrameInterpolator(device:device),
              let texture = try? targetTexture(device,.rgba16Float,size.outWidth,size.outHeight) else { return nil }
        fx = effect; image = texture
    }
    func encode(_ cb: MTLCommandBuffer, _ view: ViewState, _ depth: MTLTexture, _ motion: MTLTexture,
                _ current: MTLTexture, _ previous: MTLTexture) {
        fx.motionVectorScaleX = 1; fx.motionVectorScaleY = 1
        fx.colorTexture = current; fx.prevColorTexture = view.reset ? current : previous
        fx.depthTexture = depth; fx.motionTexture = motion; fx.outputTexture = image
        fx.nearPlane = 0.05; fx.farPlane = 480
        fx.fieldOfView = view.vertical; fx.aspectRatio = Float(current.width)/Float(current.height)
        fx.jitterOffsetX = view.jitter.x; fx.jitterOffsetY = view.jitter.y
        fx.isDepthReversed = false; fx.shouldResetHistory = view.reset; fx.deltaTime = view.dt
        fx.encode(commandBuffer:cb)
    }
}

@available(iOS 26.0,*)
private final class Denoise {
    let fx: MTLFXTemporalDenoisedScaler
    let diffuse, specular, normal, rough: MTLTexture
    init?(_ device: MTLDevice,_ size: Dimensions) {
        let d = MTLFXTemporalDenoisedScalerDescriptor()
        let w = size.width, h = size.height
        d.inputWidth = w; d.inputHeight = h
        d.outputWidth = size.outWidth; d.outputHeight = size.outHeight
        d.colorTextureFormat = .rgba16Float; d.outputTextureFormat = .rgba16Float
        d.depthTextureFormat = .depth32Float; d.motionTextureFormat = .rg16Float
        d.diffuseAlbedoTextureFormat = .rgba16Float; d.specularAlbedoTextureFormat = .rgba16Float
        d.normalTextureFormat = .rgba16Float; d.roughnessTextureFormat = .r16Float
        guard let effect = d.makeTemporalDenoisedScaler(device:device),
              let a = try? targetTexture(device,.rgba16Float,w,h),
              let b = try? targetTexture(device,.rgba16Float,w,h),
              let n = try? targetTexture(device,.rgba16Float,w,h),
              let r = try? targetTexture(device,.r16Float,w,h) else { return nil }
        fx = effect; diffuse = a; specular = b; normal = n; rough = r
    }
    func encode(_ cb: MTLCommandBuffer, _ view: ViewState, _ depth: MTLTexture, _ motion: MTLTexture,
                _ color: MTLTexture, _ output: MTLTexture) {
        fx.colorTexture = color; fx.outputTexture = output; fx.depthTexture = depth; fx.motionTexture = motion
        fx.motionVectorScaleX = 1; fx.motionVectorScaleY = 1
        fx.diffuseAlbedoTexture = diffuse; fx.specularAlbedoTexture = specular
        fx.normalTexture = normal; fx.roughnessTexture = rough
        fx.jitterOffsetX = view.jitter.x; fx.jitterOffsetY = view.jitter.y
        fx.viewToClipMatrix = view.projection; fx.worldToViewMatrix = view.view
        fx.isDepthReversed = false; fx.shouldResetHistory = view.reset; fx.preExposure = 1
        fx.encode(commandBuffer:cb)
    }
}

#endif

final class Targets {
    let size: Dimensions
    let depth, codes, shadow, raw, gi, spec, motion, modulation: MTLTexture
    let history, guides, output: [MTLTexture]
    let local: MTLTexture
    /// Resource sizes exclude MetalFX private implementation allocations.
    var outputBytes: Int { output.reduce(0) { $0+$1.allocatedSize } + (generated?.allocatedSize ?? 0) }
    var targetBytes: Int {
        let base = [depth,codes,shadow,raw,gi,spec,motion,modulation,local]
        return (base+history+guides+auxiliary).reduce(outputBytes) { $0+$1.allocatedSize }
    }
    #if canImport(MetalFX)
    var spatial: MTLFXSpatialScaler?
    var temporal: MTLFXTemporalScaler?
    private var interpolator: AnyObject?
    private var denoiser: AnyObject?
    var generated: MTLTexture? {
        if #available(iOS 26.0,*) { return (interpolator as? Interpolation)?.image }
        return nil
    }
    var auxiliary: [MTLTexture] {
        if #available(iOS 26.0,*), let den = denoiser as? Denoise { return [den.diffuse,den.specular,den.normal,den.rough] }
        return []
    }
    var mode: String {
        denoiser != nil ? "MetalFX denoise" : temporal != nil ? "MetalFX temporal" :
        spatial != nil ? "MetalFX spatial" : size.mode == .off ? "Native" : "Linear fallback"
    }
    #else
    var generated: MTLTexture? { nil }
    var auxiliary: [MTLTexture] { [] }
    var mode: String { "Native" }
    var jittered: Bool { false }
    #endif
    init(_ device: MTLDevice, _ s: Dimensions) throws {
        size = s
        let w = s.width, h = s.height
        func make(_ format: MTLPixelFormat = .rgba16Float) throws -> MTLTexture { try targetTexture(device,format,w,h) }
        // Allocate interpolation and both full-resolution color frames before
        // optional scaler auxiliaries or any expandable scene geometry.
        #if canImport(MetalFX)
        if #available(iOS 26.0,*), s.generate {
            interpolator = try checked(Interpolation(device,s),"MetalFX interpolation creation failed")
        }
        #endif
        output = try (0..<(s.generate ? 2 : 1)).map { _ in
            try targetTexture(device,.rgba16Float,s.outWidth,s.outHeight)
        }
        depth = try make(.depth32Float); codes = try make(.r32Float)
        shadow = try targetTexture(device,.depth32Float,1536,1536)
        raw = try make(); gi = try make(); spec = try make()
        modulation = try make()
        motion = try make(.rg16Float)
        history = try [make(),make()]; guides = try [make(),make()]
        local = try make()
        #if canImport(MetalFX)
        if s.mode == .temporal {
            let ratio = Float(s.outHeight)/Float(h)
            let minScale = MTLFXTemporalScalerDescriptor.supportedInputContentMinScale(device:device)
            let maxScale = MTLFXTemporalScalerDescriptor.supportedInputContentMaxScale(device:device)
            if ratio >= minScale && ratio <= maxScale {
                if #available(iOS 26.0,*), s.denoise { denoiser = Denoise(device,s) }
                if denoiser == nil {
                    let d = MTLFXTemporalScalerDescriptor()
                    d.inputWidth = w; d.inputHeight = h
                    d.outputWidth = s.outWidth; d.outputHeight = s.outHeight
                    d.colorTextureFormat = .rgba16Float; d.outputTextureFormat = .rgba16Float
                    d.depthTextureFormat = .depth32Float; d.motionTextureFormat = .rg16Float
                    temporal = d.makeTemporalScaler(device:device)
                }
            }
        }
        if s.mode != .off && temporal == nil && denoiser == nil && MTLFXSpatialScalerDescriptor.supportsDevice(device) {
            let d = MTLFXSpatialScalerDescriptor()
            d.inputWidth = w; d.inputHeight = h
            d.outputWidth = s.outWidth; d.outputHeight = s.outHeight
            d.colorTextureFormat = .rgba16Float; d.outputTextureFormat = .rgba16Float
            d.colorProcessingMode = .linear
            spatial = d.makeSpatialScaler(device:device)
        }
        #endif
    }
    #if canImport(MetalFX)
    var jittered: Bool { temporal != nil || denoiser != nil }
    var scaled: Bool { jittered || spatial != nil }
    func upscale(_ cmd: MTLCommandBuffer, _ state: ViewState, _ i: Int) {
        let target = output[i%output.count]
        if #available(iOS 26.0,*), let d = denoiser as? Denoise {
            d.encode(cmd,state,depth,motion,raw,target)
        } else if let fx = temporal {
            fx.colorTexture = raw; fx.outputTexture = target; fx.depthTexture = depth; fx.motionTexture = motion
            fx.motionVectorScaleX = 1; fx.motionVectorScaleY = 1
            fx.jitterOffsetX = state.jitter.x; fx.jitterOffsetY = state.jitter.y
            fx.isDepthReversed = false; fx.reset = state.reset; fx.preExposure = 1
            fx.encode(commandBuffer:cmd)
        } else if let fx = spatial {
            fx.colorTexture = raw; fx.outputTexture = target
            fx.encode(commandBuffer:cmd)
        }
    }
    func interpolate(_ cmd: MTLCommandBuffer,_ state: ViewState,_ i: Int) {
        if #available(iOS 26.0,*), let fx = interpolator as? Interpolation {
            fx.encode(cmd,state,depth,motion,output[i],output[1-i])
        }
    }
    #endif
}
