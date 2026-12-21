# iPhone maintenance map

Paths below are relative to `App/`, with bare Core filenames under `App/Core/`. Rows are inspection starting points, not an exhaustive call graph. Start with [the checkpoint](CHECKPOINT.md). See [build and recovery](README.md) and [earlier architecture](PHASE1.md). Local R01 files in the original checkout define product requirements, B01–B17 and T01–T16.

| Area | Entry and dependencies | Contracts and checks |
|---|---|---|
| Session | `MedalightRTApp.swift` Root owns Game and mounts MetalView. `Game.swift` coordinates open, start, saveWorld and leaveWorld. | Session lifetime, pause and restore, T03/T10 |
| Preferences | Game.applyOptions, `SettingsPanel.swift`, `PreferencePanels.swift`, `Options.swift`, `Preferences.swift` | Live apply and rollback, T03 |
| Input | Game.consumeInput, `TouchArea.swift`, `PlayKeyboard.swift`, `Player.swift`, `Actors.swift` | Touch coexistence and collision, T02 |
| Audio | `Soundscape.swift` uses AVFoundation and Block. Game owns start, stop, steps, interactions and thunder. | Device sound toggle, pause and resume |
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

## v1.1.2 · iPhone lighting

- Core/Lighting and World.refreshLights pack six exposed faces above the material ID in color.w with the same 48-byte stride. Rebuild on mesh changes. Surface.h samples atlas albedo and emission or directional settings. Transport evaluates front-facing midpoints and traces one weighted visibility ray per direct emitter. Cards and diffuse vertices sample unit area. Diffuse vertices share one weighted visibility ray across all lights. The two-segment GI loop suppresses matching explicit emitters. Unlisted emission stays visible on ray hits. Glossy paths use material hits. Raster fallback lacks local-light RT occlusion.
- Climate raises the new-world disk size and lowers moonlight. MetalRenderer bounds automatic gain. Surface separates cloud-free diffuse sky from visible clouds and directional, shadow-tested scattering. The solar shadow angle remains separately adjustable. Direct and glossy random streams stay independent of GI.
- Options and SettingsPanel feed displayColor via MetalRenderer.present on each real and generated frame. Neutral settings on the fallback copy. The final pass leaves the outline and pre-display photo capture untouched. Test named looks, live Apply and rollback, neutral output, high-contrast edges, EDR and interpolation. See Apple [fragment constants](https://developer.apple.com/documentation/metal/mtlrendercommandencoder/setfragmentbytes(_:length:index:)) and [frame interpolation](https://developer.apple.com/documentation/metalfx/mtlfxframeinterpolator).

Validation entry points are Tests/main.swift, verifySampling in Reconstruction.metal and Scripts/smoke.sh.
Root supplies the paused settings preview through [MTKView.draw](https://developer.apple.com/documentation/metalkit/mtkview/draw()). It displays the last real output on adjustment changes without a new scene render or frame-generation submission.

## v1.1.3 · iPhone lighting

- Core/Options and Preferences migrate presets. SettingsPanel passes night and GI percentages via MedalightRTApp to MetalRenderer. Paused lighting previews re-encode a frozen frame with active targets. Apply retains the existing graphics transaction. Frame.applyEnvironment supplies sun.w, sky.w and the previously unused atmosphere.w. Auto gain remains daylight-only.
- Transport.diffuseTrace produces calibrated two-segment radiance. Reconstruction.postprocess applies limits.x after variance and edge filtering. Secondary surfaces apply it once in secondaryRadiance. Glossy rays retain GGX and use through for clear hits. Changing intensity cannot affect the diffuse history moments.
- CP04 screen-space feasibility on c7c05d2. The existing depth and codes are frontmost surfaces, including proxies. Path primaries may differ. Transport writes raw HDR and spec in one dispatch. Reading another thread's raw output would race and include view-dependent terms. An SSR candidate would need conservative depth and thickness, face, material, visibility, boundary and proxy rejection, then the same secondaryRadiance evaluation or RT fallback. Only the closest-hit query could be saved. No measured crossover, and front depth cannot rule out hidden nearer surfaces. Keep RT, no depth pyramid or extra history. The existing Hybrid RT label means raster primary plus hardware RT, not SSR. Glossy uses current-frame sparse reconstruction, with temporal upscaling only when selected. A matched A18 Pro benchmark and mirror transition capture are prerequisites for adopting SSR.

- Surface.cloud uses a fixed seed and world-space wind for the weather cells and erosion. cloudProfile shifts the base and top within the original 137–175 slab. View, light and cloud-shadow probes share density. verifySampling checks profile bounds on the simulator. Climate still controls weather coverage. Diffuse sky misses bypass volumetrics.
- CP06 diagnostics remain in RenderPolicy, FrameMetrics and MetalRenderer. Compare T15 Observatory seed 1 and coastal 170450 separately, same requested and effective settings, display rate, starting heat and OS. Use the same 60 s static and 30 s moving phases for both builds. Log submitted real, presented and generated rates separately. Scene GPU includes the fused lighting kernel. Use a device capture for reflection, GI and cloud attribution. Metal allocation is not total system memory.

## iPhone v1.1.8 · T15
- Core/CameraProbe.Transport supplies the same locked options for timing and counts. Game.beginProbe restores user options on exit. With Performance overlay on, hold the title for two seconds for the locked Observatory and coast routes. Keep legacy T04 for receiver variance and bounce evidence. Options.giRefresh survives round trips only.
- MetalRenderer.prepareRayKernel specializes transport constant 0. Only counts mode uses four shared 256-byte slots. With caustics off every 31st scene borrows buffer 2, clears one slot and reads it on completion. Discard all timing from this mode. No extra dispatch or history resources. See Apple [function specialization](https://developer.apple.com/documentation/metal/mtllibrary/makefunction(name:constantvalues:)) and [buffer fills](https://developer.apple.com/documentation/metal/mtlblitcommandencoder).
- Surface.Atlas carries local attribution. Transport groups camera, glossy and through followed by each origin’s diffuse work. Through includes transmission reached inside glossy. Trace calls include shadow continuations. Intersections count intersector invocations including cutout retries. Lamp and sun count shadowRay launches, bounce columns count diffuse segments. These overlap and measure neither hardware node visits nor time. Final words 48 and 49 count off-owner pixels needing local repairs.
