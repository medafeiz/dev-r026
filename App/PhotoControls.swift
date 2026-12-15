import SwiftUI
import Metal
import CoreImage

extension Game {
    // Copy the real output on its producer queue before a later frame can reuse it.
    func takePhoto(_ frame: MTLTexture,on queue: MTLCommandQueue) {
        guard !savingPhoto else { return }
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat:frame.pixelFormat,width:frame.width,
                                                            height:frame.height,mipmapped:false)
        desc.storageMode = .private
        desc.usage = .shaderRead
        guard let copy = queue.device.makeTexture(descriptor:desc), let cmd = queue.makeCommandBuffer(),
              let blit = cmd.makeBlitCommandEncoder() else {
            photoNotice = "Insufficient memory to capture a photo."
            return
        }
        savingPhoto = true; photoNotice = "Saving…"
        let zero = MTLOrigin(x:0,y:0,z:0)
        blit.copy(from:frame,sourceSlice:0,sourceLevel:0,sourceOrigin:zero,
                  sourceSize:MTLSize(width:frame.width,height:frame.height,depth:1),
                  to:copy,destinationSlice:0,destinationLevel:0,destinationOrigin:zero)
        blit.endEncoding()
        cmd.addCompletedHandler { [weak self] buffer in
            let error = buffer.error
            DispatchQueue.global(qos:.utility).async {
                do {
                    if let error { throw error }
                    guard let linear = CGColorSpace(name:CGColorSpace.extendedLinearSRGB),
                          let srgb = CGColorSpace(name:CGColorSpace.sRGB),
                          let source = CIImage(mtlTexture:copy,options:[.colorSpace:linear]) else {
                        throw CocoaError(.fileWriteUnknown)
                    }
                    let url = URL.documentsDirectory.appendingPathComponent("Medalight-\(UUID()).png")
                    try CIContext(mtlDevice:copy.device).writePNGRepresentation(of:source.oriented(.downMirrored),
                        to:url,format:.RGBA8,colorSpace:srgb)
                    DispatchQueue.main.async {
                        self?.photoURL = url; self?.photoNotice = "Saved PNG"; self?.savingPhoto = false
                    }
                } catch {
                    DispatchQueue.main.async {
                        self?.photoNotice = error.localizedDescription; self?.savingPhoto = false
                    }
                }
            }
        }
        cmd.commit()
    }
}

struct PhotoControls: View {
    @ObservedObject var game: Game
    @State private var hidden = false
    @State private var stick = CGSize.zero
    var body: some View {
        ZStack {
            if hidden {
                Color.clear.contentShape(Rectangle()).ignoresSafeArea().onTapGesture { hidden = false }
            } else {
                TouchArea(change:{ _,delta in
                    game.pad.turn += SIMD2(Float(delta.x),-Float(delta.y))*(0.004*game.options.sensitivity)
                }).ignoresSafeArea()
                VStack(spacing:8) {
                    HStack {
                        Button("Back",systemImage:"chevron.left") { game.exitCamera() }
                        Text("Time paused").font(.caption)
                        Spacer()
                        Text(game.photoNotice).font(.caption).lineLimit(2)
                        if let url = game.photoURL { ShareLink(item:url) }
                        Button("Hide",systemImage:"eye.slash") { game.pad = Controls(); hidden = true }
                        Button("Capture",systemImage:"camera.fill") { game.capture = true }
                            .disabled(game.savingPhoto)
                    }.padding(10).background(.regularMaterial,in:Capsule())
                    Spacer()
                    HStack(spacing:14) {
                        if game.world?.save.survival == nil {
                            Circle().fill(.ultraThinMaterial).frame(width:92,height:92)
                                .overlay(Circle().fill(.white.opacity(0.7)).frame(width:30).offset(stick))
                                .overlay(TouchArea(change:{ value,_ in
                                    let d = max(32,hypot(value.x,value.y))
                                    stick = CGSize(width:value.x/d*30,height:value.y/d*30)
                                    game.pad.walk = SIMD2(Float(value.x/d),-Float(value.y/d))
                                },release:{ _ in stick = .zero; game.pad.walk = .zero }))
                            VStack {
                                altitude("chevron.up",\.jump)
                                altitude("chevron.down",\.crouch)
                            }
                        }
                        Spacer()
                        VStack {
                            HStack {
                                Text("FOV \(Int(game.photoFOV))°").frame(width:90)
                                Slider(value:$game.photoFOV,in:50...110)
                            }
                            HStack {
                                Text("Light ×\(game.photoExposure,specifier:"%.2f")").frame(width:90)
                                Slider(value:$game.photoExposure,in:0.1...8)
                            }
                        }.font(.callout.monospacedDigit()).frame(maxWidth:320).padding(10)
                            .background(.regularMaterial,in:RoundedRectangle(cornerRadius:18))
                    }
                }.padding(14).buttonStyle(.bordered).tint(.white)
            }
        }
    }
    func altitude(_ symbol: String,_ key: WritableKeyPath<Controls,Bool>) -> some View {
        Image(systemName:symbol).frame(width:44,height:44).background(.regularMaterial,in:Circle())
            .overlay(TouchArea(change:{ _,_ in game.pad[keyPath:key] = true },
                               release:{ _ in game.pad.cancel(key) }))
    }
}
