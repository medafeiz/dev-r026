import Foundation
import AVFoundation

final class Soundscape {
    private let engine = AVAudioEngine()
    private let effects = AVAudioPlayerNode(), wind = AVAudioPlayerNode()
    private let format = AVAudioFormat(standardFormatWithSampleRate:24000,channels:1)!
    private var samples: [AVAudioPCMBuffer] = []
    init() {
        for node in [wind,effects] {
            engine.attach(node); engine.connect(node,to:engine.mainMixerNode,format:format)
        }
        for i in 0...4 {
            let length = i == 0 ? 72000 : i == 4 ? 58000 : 2800
            guard let clip = AVAudioPCMBuffer(pcmFormat:format,frameCapacity:AVAudioFrameCount(length)),
                  let dst = clip.floatChannelData?[0] else { return }
            clip.frameLength = clip.frameCapacity
            var air: Float = 0
            for j in 0..<length {
                let t = Float(j)/24000, noise = Float.random(in:-1...1)
                air = air*0.971+noise*0.029
                let envelope = exp(-t*Float(25+i*5))
                let pitch = Float(65+80*i)
                dst[j] = i == 4 ? air*exp(-t*1.7)*(1.4+0.5*sin(t*15)) :
                    i == 0 ? air*(0.08+0.05*sin(2*Float.pi*t/3)) :
                    (0.18*noise+sin(t*2*Float.pi*pitch)*0.22)*envelope
            }
            samples.append(clip)
        }
    }
    func start() {
        guard !engine.isRunning, samples.count==5 else { return }
        do {
            try AVAudioSession.sharedInstance().setCategory(.ambient)
            try engine.start()
            wind.scheduleBuffer(samples[0],at:nil,options:.loops)
            wind.play(); effects.play()
        } catch { NSLog("Ambient audio unavailable") }
    }
    func stop() { wind.stop(); effects.stop(); engine.stop() }
    func thunder() {
        if engine.isRunning { effects.scheduleBuffer(samples[4],at:nil,options:.interrupts) }
    }
    func play(_ block: Block, foot: Bool = false) {
        guard engine.isRunning else { return }
        let i = foot ? 1 : block.medium || block.emits ? 3 : 2
        effects.scheduleBuffer(samples[i],at:nil,options:.interrupts)
    }
}
