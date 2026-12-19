#if targetEnvironment(simulator)
import UIKit

/// Exercise actual presentation completions, settings transactions, capture
/// and camera state changes in a fresh synthetic world.
final class SimulatorCheck {
    private var session: UUID?
    private var pass = 0
    private var anchor = V3.zero
    private var frozen: Double?
    private var time: Float = 0
    private var beforeFailure: Options?
    private var restored = false
    private var missed = false
    private var exitAttempted = false, exitRecovered = false
    private(set) var injectFailure = false
    private let token = CommandLine.arguments.last ?? ""
    func missDrawable(_ game: Game) -> Bool {
        guard pass==1,!missed,game.change != nil,CommandLine.arguments.contains("--observatory") else { return false }
        missed = true
        return true
    }
    func rolledBack(_ game: Game,_ height: Int?) {
        guard injectFailure else { return }
        injectFailure = false
        guard height==720,game.options==beforeFailure,game.panel == .pause,
              game.change==nil,game.status.contains("Simulator test fault") else {
            game.record("T03 rollback failed"); pass = 6; return
        }
        restored = true
        game.resume()
    }
    func shown(_ game: Game,_ dimensions: Dimensions) {
        guard CommandLine.arguments.contains("--observatory"), !game.paused, game.change == nil,
              let w = game.world, w.chunks[.zero] != nil, pass<6 else { return }
        if session == nil { session = game.session; anchor = w.save.player.position }
        guard session == game.session, anchor == w.save.player.position else {
            game.record("T03 player or world replaced"); pass = 6; return
        }
        guard dimensions.outHeight == (pass==1 ? 1080 : 720) else {
            game.record("T03 incorrect effective height \(dimensions.outHeight)"); pass = 6; return
        }
        switch pass {
        case 0,1:
            if pass==1 && missed { game.record("T03 recovered pending frame after missing drawable "+token) }
            game.record("T03 completed raster output \(dimensions.outWidth)x\(dimensions.outHeight)")
            pass += 1
            game.pause(); game.editOptions()
            game.options.output = pass == 1 ? 1080 : 720
            game.options.sharpening = pass == 1 ? 0 : 0.35
            game.options.contrast = pass == 1 ? 1 : 1.08
            game.options.nightBrightness = pass == 1 ? 1 : 0
            game.options.shadowStrength = pass == 1 ? 0 : 0.65
            game.options.intensity = pass == 1 ? 0 : 3
            game.options.linear.toggle()
            game.applyOptions()
        case 2:
            guard w.safeForCinema, w.chunks.count>=9 else { return }
            if beforeFailure == nil {
                let saved = Options.restore(UserDefaults.standard.data(forKey:"options"))
                guard saved.sharpening == 0.35, saved.contrast == 1.08,
                      saved.shadowStrength == 0.65, saved.nightBrightness == 0, saved.intensity == 3 else {
                    game.record("T03 output settings persistence failed"); pass = 6; return
                }
                game.record("T03 output adjustments persisted "+token)
                beforeFailure = game.options
                game.pause(); game.editOptions()
                game.options.output = 1080; game.options.linear.toggle()
                game.options.sharpening = 1; game.options.contrast = 0.7
                game.options.shadowStrength = 1
                game.options.nightBrightness = 1; game.options.intensity = 1
                injectFailure = true
                game.applyOptions()
                return
            }
            guard restored else { game.record("T03 missing rollback"); pass = 6; return }
            game.record("T03 injected failure restored settings, targets and next frame "+token)
            game.record("T03 preserved world through 720-1080-720 raster swaps "+token)
            frozen = w.save.climate?.elapsed; time = w.save.time
            game.viewScene(.photo)
            game.capture = true
            pass += 1
        case 3:
            guard !game.capture, !game.savingPhoto else { return }
            guard let url = game.photoURL, let photo = UIImage(contentsOfFile:url.path)?.cgImage,
                  photo.width == dimensions.outWidth, photo.height == dimensions.outHeight,
                  game.cameraMode == .photo, w.save.climate?.elapsed == frozen, w.save.time == time else {
                game.record("T13 photo validation failed "+game.photoNotice); pass = 6; return
            }
            game.record("T13 photo PNG \(photo.width)x\(photo.height) with frozen world")
            game.exitCamera()
            game.viewScene(.cinema)
            pass += 1
        case 4:
            guard game.cameraMode == .cinema else { game.record("T13 orbit failed"); pass = 6; return }
            game.activity()
            guard game.cameraMode == .player else { game.record("T13 input restore failed"); pass = 6; return }
            // Put the floor within interaction reach for the final HUD screenshot.
            w.save.player.pitch = -0.36
            pass += 1
        default:
            if w.selection != nil {
                if !exitAttempted {
                    guard !game.saving else { return }
                    exitAttempted = true
                    // Request an invalid version in the synthetic world's
                    // exit snapshot only. The real archive must reject it.
                    let version = w.save.version
                    w.save.version = Save.currentVersion+1
                    game.leaveWorld()
                    w.save.version = version
                    Task { @MainActor in
                        for _ in 0..<300 where game.saving { try? await Task.sleep(nanoseconds:50_000_000) }
                        guard !game.saving,!game.loading,game.world === w,game.panel == .pause,
                              !game.saveWarning.isEmpty,game.archive.load(w.save.id)?.version == version else {
                            game.record("T10 failed to retain world after rejected write"); return
                        }
                        game.saveWorld()
                        for _ in 0..<300 where game.saving { try? await Task.sleep(nanoseconds:50_000_000) }
                        guard !game.saving,game.saveWarning.isEmpty,
                              game.archive.load(w.save.id)?.player.pitch == w.save.player.pitch else {
                            game.record("T10 retry did not persist the current snapshot"); return
                        }
                        game.record("T10 failed exit retained world and retry saved latest snapshot "+self.token)
                        self.exitRecovered = true
                        game.resume()
                    }
                    return
                }
                guard exitRecovered else { return }
                game.record("T13 photo and orbit restored player "+token)
                pass = 6
            }
        }
    }
}
#endif
