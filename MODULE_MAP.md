# iPhone maintenance map

Paths below are relative to `App/`, with bare Core filenames under `App/Core/`. Rows are inspection starting points, not an exhaustive call graph. Start with [the checkpoint](CHECKPOINT.md). See [build and recovery](README.md) and [earlier architecture](PHASE1.md). Local R01 files in the original checkout define product requirements, B01–B17 and T01–T16.

| Area | Entry and dependencies | Contracts and checks |
|---|---|---|
| Session | `MedalightRTApp.swift` Root owns Game and mounts MetalView. `Game.swift` coordinates open, start, saveWorld and leaveWorld. | Session lifetime, pause and restore, T03/T10 |
| Preferences | Game.applyOptions, `SettingsPanel.swift`, `PreferencePanels.swift`, `Options.swift`, `Preferences.swift` | Live apply and rollback, T03 |
| Input | Game.consumeInput, `TouchArea.swift`, `PlayKeyboard.swift`, `Player.swift`, `Actors.swift` | Touch coexistence and collision, T02 |
| Audio | Soundscape in `Game.swift` uses AVFoundation and Block. Game owns start, stop, steps, interactions and thunder. | Device sound toggle, pause and resume |
| Saves and simulation | `World.swift` Save and Archive, World.stream/change/flow | Codable keys, paths, edits and water, T10/T11 |
| Generation | `Terrain.swift` Block, Terrain.generate and Chunk.mesh, World.horizonRequest and `Horizon.swift` | UInt8 IDs, seeds and coordinates, T11 |
| Survival | `Survival.swift`, `Fauna.swift`, `SurvivalPanel.swift` | Inventory and world interactions, T14 |
| Environment | `Climate.swift`, `SkyPanel.swift`, `WorldBackdrop.swift` | Time, wind and weather, T12 |
| Optics | `OpticalBench.swift`, `OpticalShape.swift`, `Lighting.swift`, `LampPanel.swift`, `OpticalPanel.swift` | Shape and emitter data, T06 |
| Materials | Game.importPack, `Pack.swift`, `PackArchive.swift`, `PNGChannels.swift`, `Geometry.swift` | Import safety, atlas and channel mapping, T05/T09 |
| Camera | Game.beginProbe, `CameraRig.swift`, `CameraProbe.swift`, `PhotoControls.swift` | View restoration, T13 |
| GPU | `MetalRenderer.swift` MetalView, Renderer.prepare/draw/encode/submit/present and Pipelines, `Geometry.swift` | Resource lifetime and Swift/Metal buffer layouts, T04–T08 |
| Shaders | `Surface.h` shared by `Transport.metal`, `Guides.metal` and `Reconstruction.metal`. See transport, denoiseGuides, resolve and Renderer file’s checkHistory. | Keep function names, bindings and temporal history, T04–T07 |
| MetalFX | `MetalEffects.swift` Features and Targets, `RenderPolicy.swift` RenderPlan and RenderClock, `FrameMetrics.swift` | FG capability, thermal limits and pacing, T07/T08/T15 |

## Validation from repository root

[Actions](.github/workflows/build.yml) uses macOS 15 and Xcode 26.3. Keep Core flat for `App/Core/*.swift` with `Tests/main.swift` and `Tests/fixtures.py`. XcodeGen [project](project.yml) includes App. Preserve com.medalightrt.app and version 1.1. `Scripts/package.sh` packages unsigned iPhone arm64 Release. `Scripts/smoke.sh` and `SimulatorCheck.swift` exercise simulator paths. Physical RT, FG and thermals require iPhone 16 Pro.

DEFERRED — tablet and Catalyst paths and evidence are indexed [here](DEFERRED_PLATFORMS.md). Exclude them from routine work. Shared input and iPhone build hosts remain active.
