import Foundation
import Metal
import QuartzCore

struct Failure: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}
func require<T>(_ value: T?) throws -> T {
    guard let value else { throw Failure("Metal resource unavailable") }
    return value
}
func now() -> Double { CACurrentMediaTime() * 1000 }
struct Params {
    var size, run: U
    var pixels: Int { Int(size.x * size.y) }
    var grid: MTLSize { MTLSize(width:Int(size.x),height:Int(size.y),depth:1) }
}
struct Resources {
    let faces, cells, masks: MTLBuffer
    var acceleration: MTLAccelerationStructure?
    var buildMS = 0.0
    var scratchBytes = 0
    var backendBytes: Int {
        if let acceleration { return acceleration.allocatedSize }
        return cells.allocatedSize + (masks === faces ? 0 : masks.allocatedSize)
    }
}

final class GPU {
    let device: MTLDevice
    private let queue: MTLCommandQueue
    private let pipelines: [MTLComputePipelineState]
    private let raster: MTLRenderPipelineState
    private let depthState: MTLDepthStencilState
    let g, depth: MTLTexture
    let rays, output: MTLBuffer
    var sharedBytes: Int { g.allocatedSize + depth.allocatedSize + rays.allocatedSize + output.allocatedSize }

    init(_ width: Int, _ height: Int) throws {
        let d = try require(MTLCreateSystemDefaultDevice())
        guard d.supportsRaytracing else { throw Failure("Hardware ray tracing unavailable") }
        device = d
        queue = try require(d.makeCommandQueue())
        let library = try require(d.makeDefaultLibrary())
        pipelines = try ["hardware","denseGrid","hierarchy","batches"].map {
            try d.makeComputePipelineState(function: require(library.makeFunction(name:$0)))
        }
        let desc = MTLRenderPipelineDescriptor()
        desc.vertexFunction = library.makeFunction(name:"primary")
        desc.fragmentFunction = library.makeFunction(name:"surfacePass")
        desc.colorAttachments[0].pixelFormat = .rgba32Float
        desc.depthAttachmentPixelFormat = .depth32Float
        raster = try d.makeRenderPipelineState(descriptor:desc)
        let ds = MTLDepthStencilDescriptor()
        ds.depthCompareFunction = .less
        ds.isDepthWriteEnabled = true
        depthState = try require(d.makeDepthStencilState(descriptor:ds))
        let tex = MTLTextureDescriptor.texture2DDescriptor(pixelFormat:.rgba32Float,width:width,height:height,mipmapped:false)
        tex.storageMode = .private
        tex.usage = [.renderTarget,.shaderRead]
        g = try require(d.makeTexture(descriptor:tex))
        tex.pixelFormat = .depth32Float
        tex.usage = .renderTarget
        depth = try require(d.makeTexture(descriptor:tex))
        rays = try require(d.makeBuffer(length:width*height*32,options:.storageModePrivate))
        output = try require(d.makeBuffer(length:width*height*16,options:.storageModeShared))
    }

    func upload<T>(_ a: [T]) throws -> MTLBuffer {
        try a.withUnsafeBytes { raw in
            try require(device.makeBuffer(bytes:require(raw.baseAddress),length:raw.count,options:.storageModeShared))
        }
    }

    func finish(_ cb: MTLCommandBuffer) throws {
        cb.waitUntilCompleted()
        if let error = cb.error { throw error }
        guard cb.status == .completed else { throw Failure("Incomplete GPU submission") }
    }

    func build(_ w: World, _ backend: Int) throws -> Resources {
        let faces = try upload(w.faces)
        let start = now()
        // A shared binding is a harmless unused argument in specialized kernels.
        var r = Resources(faces:faces,cells:backend == 0 ? faces : try upload(w.cells),
                          masks:backend == 2 ? try upload(w.masks()) : faces)
        if backend == 0 {
            let vertices = try upload(w.vertices())
            let geo = MTLAccelerationStructureTriangleGeometryDescriptor()
            geo.vertexBuffer = vertices
            geo.vertexFormat = .float3
            geo.vertexStride = 16
            geo.triangleCount = w.faces.count*2
            geo.opaque = true
            let desc = MTLPrimitiveAccelerationStructureDescriptor()
            desc.geometryDescriptors = [geo]
            let sizes = device.accelerationStructureSizes(descriptor:desc)
            let acceleration = try require(device.makeAccelerationStructure(size:sizes.accelerationStructureSize))
            let scratch = try require(device.makeBuffer(length:max(1,sizes.buildScratchBufferSize),options:.storageModePrivate))
            let cb = try require(queue.makeCommandBuffer())
            let enc = try require(cb.makeAccelerationStructureCommandEncoder())
            enc.build(accelerationStructure:acceleration,descriptor:desc,scratchBuffer:scratch,scratchBufferOffset:0)
            enc.endEncoding()
            cb.commit()
            try finish(cb)
            r.acceleration = acceleration
            r.scratchBytes = vertices.allocatedSize + scratch.allocatedSize
        }
        r.buildMS = now()-start
        return r
    }

    private func render(_ cb: MTLCommandBuffer,_ p: inout Params,_ r: Resources,_ count: Int) throws {
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = g
        pass.colorAttachments[0].clearColor = MTLClearColorMake(0,0,0,0)
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].storeAction = .store
        pass.depthAttachment.texture = depth
        pass.depthAttachment.clearDepth = 1
        pass.depthAttachment.loadAction = .clear
        pass.depthAttachment.storeAction = .dontCare
        let e = try require(cb.makeRenderCommandEncoder(descriptor:pass))
        e.setRenderPipelineState(raster)
        e.setDepthStencilState(depthState)
        e.setVertexBuffer(r.faces,offset:0,index:0)
        e.setVertexBytes(&p,length:32,index:1)
        e.drawPrimitives(type:.triangle,vertexStart:0,vertexCount:count*6)
        e.endEncoding()
    }

    func prepare(_ params: Params,_ r: Resources,_ count: Int) throws {
        var p = params
        let cb = try require(queue.makeCommandBuffer())
        if p.run.x <= 4 {
            let e = try require(cb.makeComputeCommandEncoder())
            e.setComputePipelineState(pipelines[3])
            e.setBuffer(rays,offset:0,index:0)
            e.setBytes(&p,length:32,index:1)
            e.dispatchThreads(p.grid,threadsPerThreadgroup:MTLSize(width:8,height:8,depth:1))
            e.endEncoding()
        } else { try render(cb,&p,r,count) }
        cb.commit()
        try finish(cb)
    }

    func submit(_ params: Params,_ backend: Int,_ r: Resources,_ count: Int,
                full: Bool = false, probes: MTLBuffer? = nil) throws -> MTLCommandBuffer {
        var p = params
        let cb = try require(queue.makeCommandBuffer())
        if full { try render(cb,&p,r,count) }
        let e = try require(cb.makeComputeCommandEncoder())
        e.setComputePipelineState(pipelines[backend])
        e.setBuffer(r.faces,offset:0,index:0)
        e.setBuffer(r.cells,offset:0,index:1)
        e.setBuffer(r.masks,offset:0,index:2)
        e.setBuffer(probes ?? rays,offset:0,index:3)
        e.setBytes(&p,length:32,index:4)
        e.setBuffer(output,offset:0,index:5)
        e.setTexture(g,index:0)
        if let a = r.acceleration { e.setAccelerationStructure(a,bufferIndex:6) }
        e.dispatchThreads(p.grid,threadsPerThreadgroup:MTLSize(width:8,height:8,depth:1))
        e.endEncoding()
        cb.commit()
        return cb
    }

    // Only called on a validation discrepancy. Preserve the GPU-generated
    // float bits rather than reimplementing camera or RNG math on the CPU.
    func readProbe(_ index: Int) throws -> Probe {
        let stride = MemoryLayout<Probe>.stride
        let dst = try require(device.makeBuffer(length:stride,options:.storageModeShared))
        let cb = try require(queue.makeCommandBuffer())
        let blit = try require(cb.makeBlitCommandEncoder())
        blit.copy(from:rays,sourceOffset:index*stride,to:dst,destinationOffset:0,size:stride)
        blit.endEncoding()
        cb.commit()
        try finish(cb)
        return dst.contents().load(as:Probe.self)
    }

    func values(_ count: Int) -> UnsafeBufferPointer<V> {
        UnsafeBufferPointer(start:output.contents().assumingMemoryBound(to:V.self),count:count)
    }

    func validateProbes(_ w: World,_ b: Int,_ r: Resources,_ tests: [Probe],_ expected: [[V]]) throws {
        let input = try upload(tests)
        for t: UInt32 in [1,2] {
            let p = Params(size:U(UInt32(tests.count),1,UInt32(w.n),0),run:U(t,0,0,1))
            try finish(submit(p,b,r,0,probes:input))
            for (i,v) in values(tests.count).enumerated() {
                guard expected[i].contains(where: { match(v,$0,t) }) else {
                    throw Failure("Backend \(b) T0\(t) probe \(i) got \(v), expected \(expected[i])")
                }
            }
        }
    }
}

func match(_ a: V,_ b: V,_ t: UInt32) -> Bool {
    a.w == b.w && (t == 2 || (a.y == b.y && a.z == b.z && abs(a.x-b.x) <= 0.0005))
}
