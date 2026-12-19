# v1.1.1 Light R02 · iPhone 16 Pro

## CP0 recovery

Original checkout `~/medalightRT`, branch `medalightRT-v1.1`, local and fetched origin at `aa18ac357903596355fa6d40646d31f6e757af39`. Only untracked Docs present. Verified local tag `backup/v1.1-pre-maintenance-aa18ac3`. Work in `~/medalightRT-maintenance-R02` on `codex/medalightRT-v1.1.1-maintenance`. Use `git status -sb` and `git log -4 --oneline` to identify the current checkpoint commit.

Backup root `~/MedalightRT-recovery-aa18ac3-R02/` outside Git. Get-FileHash SHA256 matched both originals and copies.

- `build/49783415500/MedalightRT.ipa` — `5fbb9a31ac937b004092fde63af1cb5a07034f9f200281e77e4f2ffc24c69f64`. [Run 49783415500](https://github.com/medafeiz/medalightRT/actions/runs/49783415500) success, [artifact 16991353258](https://github.com/medafeiz/medalightRT/actions/runs/49783415500/artifacts/16991353258). R01 records 43 portable PASS lines, unsigned arm64 Release and iPhone simulator smoke.
- Original root `MedalightRT.ipa` — `299fb58d6ad1526f6668c0572808d2afb35abbcd77ab82822c18cd6f683a28bb`. Separate historical binary. Installed IPA unknown.

For rollback use the original checkout or create a fresh worktree at the tag. Verify the chosen IPA hash. Back up phone worlds, preferences and packs independently before testing. Check signing, bundle identity and data compatibility before any in-place installation or downgrade. Never uninstall to test.

## Progress and validation

CP1 based on aa18ac3. See [map](MODULE_MAP.md), [rules](AGENTS.md), [scope](DEFERRED_PLATFORMS.md) and this checkpoint. Tracked paths and key symbols checked. Staged diff and link checks passed. No build inputs changed.

R01 feature work paused. See original local `Docs/MedalightRT_v1.1_R01/` PROGRESS.md, VALIDATION.md, 02_BUG_TRACKER.md and 04_ACCEPTANCE_TESTS.md. No bug closure. Lag, noise, blur, heat and physical T01–T16 remain open, including private T09 fixtures. No phone backup confirmed.

CP1 14f3d6b passed staged diff, link and path checks. CP2 moves the unchanged Soundscape class from App/Game.swift to App/Soundscape.swift. Foundation provides math and logging. AVFoundation moves with audio. Game owns the same instance and callbacks. Reconstruction check passed ignoring checkout line endings. project.yml includes App. MODULE_MAP.md and CHECKPOINT.md updated.

CP3 review only. Pipelines loads rasterLight from Reconstruction.metal. Keep smoke, primary visibility, unsupported-device fallback and recovery separate from supported hardware RT gameplay. No proven dead code. Keep renderer passes, shader ABI, GI, MetalFX and policy unchanged.

## CP4 · CI and unsigned IPA verified, device acceptance pending

[Run 50313401688, attempt 4](https://github.com/medafeiz/medalightRT/actions/runs/50313401688/attempts/4) succeeded on source `4a8e188f8a99e5d143681f77775a3f34e6e35e26`. Job 155533165837 took 6m44s. Resumed from 9730076 with one `gh run rerun 50313401688 --failed`. Attempts 1–3 failed before checkout due to hosted runner capacity (15m01s, 15m00s, 15m00s). Only CHECKPOINT.md changed since the tested source. Recovery tag and both v1.1 backup hashes matched CP0.

- Xcode 26.3, iOS SDK 26.2. Release build and packaging passed. Portable core.log recorded 43 PASS lines.
- [Unsigned IPA 17276576766](https://github.com/medafeiz/medalightRT/actions/runs/50313401688/artifacts/17276576766) saved at `build/50313401688/MedalightRT.ipa` (1,046,020 bytes). SHA-256 `8e6caf6b54249fd2f93c83f9a12d6dc182ccbf00c080b5a47408b713e3a1aa8f` matched CI. Bundle com.medalightrt.app retains version 1.1 and iPhone family 1.
- [Diagnostics 17275834367](https://github.com/medafeiz/medalightRT/actions/runs/50313401688/artifacts/17275834367) saved under `build/50313401688/Diagnostics/`. CI ZIP test and local `./build/50313401688/verify.ps1` passed. Unsigned arm64, minimum iOS 18.0. Mach-O load commands confirmed Metal, MetalKit and MetalFX. default.metallib contained transport, photons, resolve, measureDiffuse, measureReceiver, postprocess and rasterLight.
- iPhone 16 Pro Simulator 18.5 raster smoke passed T03 recovery and settings swaps, T04 history and 16-frame synthetic pan, T06 optics, T07 motion, T10 save retry, T11 sampling, T12 wind and T13 camera subsets. See simulator.log.

Next use a separately signed copy on iPhone 16 Pro after independent phone data export and identity checks. Keep the unsigned archives unchanged. No further CI needed for this documentation update.

After backup and signing checks, test launch, existing worlds, sound toggle, steps, thunder, interactions, pause/resume, inputs, live settings and packs. Compare RTGI, path and hybrid modes, reflections, refraction, FG and heat in matched scenes on iPhone 16 Pro. No runtime or performance conclusion yet.


## v1.1.2 iPhone lighting

WIP from c4c6fc8 in build/lighting on codex/iphone-v1.1.2. Recovery tag backup/pre-lighting-c4c6fc8. Get-FileHash matched CP4 run 50313401688. Inspect shared presentation boundary for iPhone FG ordering. Next audit Transport, Surface, Reconstruction, Options and renderer bindings, test settings and visibility then dispatch build.yml. Risks include temporal instability, exposure and GPU cost. Device gates remain open.
Output increment on c4c6fc8. Options, SettingsPanel, MetalRenderer, Reconstruction, app and package version, Tests/main.swift. Diff, both presentation bindings and monotonic SDR contrast sweep passed locally. Swift round trips pending CI. Next change transport and atmosphere, then build.

Transport WIP on 5463d11. Core Climate, Lighting, World, MetalRenderer, Surface, Transport, Reconstruction, Tests/main.swift. Previous passing IPA remains CP4. git diff --check passed. CI next via git push origin HEAD and gh workflow run build.yml --ref codex/iphone-v1.1.2. Verify portable suite, SDK compilation, iPhone smoke, archive and hashes by run. Compare T04, T07, T08 and T15 on phone. Risk from extra visible-face rays, fixed sampling patterns and matching old worlds. B03 still open.

724d2dc pushed. Run 50415293376 in progress. Live preview follow-up in MetalRenderer, MedalightRTApp, SimulatorCheck and smoke.sh. Reuse latest output during paused adjustment, avoid simulation, frame counters and transaction commits. Validate persistence in simulator. Last verified IPA still CP4.
Run 50415293376 portable, device compilation and packaging passed. Preview diff and smoke markers checked. Simulator in progress.
Follow-up from b9b5a8d. World restricts mask refresh to nearby mesh uploads. Transport weights visible faces and keys selection to emitter cells. Local algebra check matched explicit sums for 8190 binary visibility patterns with one to twelve weighted candidates. This is not a GPU measurement. Next push, gh workflow run build.yml --ref codex/iphone-v1.1.2, verify archive and T03 marker. Check partial-shadow noise on device.

### CI evidence

[Run 50415293376](https://github.com/medafeiz/medalightRT/actions/runs/50415293376) passed on 724d2dc. Xcode 26.3 SDK 26.2, 45 portable PASS lines, arm64 Release, raster simulator smoke. IPA artifact 17277764276 and Diagnostics 17278413621 under C:/Users/muhdn/medalightRT/build/50415293376. Local verify.ps1 matched CI SHA256 1da34afc7d3528e3cd0d989e96ee546d3d61f31cc3afa4cd720879a46ecc930c.

[Run 50415797458](https://github.com/medafeiz/medalightRT/actions/runs/50415797458) targets dcb81f0b91ecd9f82aaccfbc0598e40a8c2d92c9. Artifact 17278944874 saved in C:/Users/muhdn/medalightRT/build/50415797458/MedalightRT.ipa. Next verify Diagnostics and run verify.ps1 in that folder.

### Verified v1.1.2 iPhone Release · 19 December 2026

[Run 50415797458](https://github.com/medafeiz/medalightRT/actions/runs/50415797458) passed on dcb81f0b91ecd9f82aaccfbc0598e40a8c2d92c9. Job 155553369627. [IPA 17278944874](https://github.com/medafeiz/medalightRT/actions/runs/50415797458/artifacts/17278944874) and [Diagnostics 17279991264](https://github.com/medafeiz/medalightRT/actions/runs/50415797458/artifacts/17279991264) archived at C:/Users/muhdn/medalightRT/build/50415797458. Local verify.ps1 passed. MedalightRT.ipa 1058790 bytes, SHA256 7e1138bb9565d18e9c8b1b928099ee49084c665560719a657922ee12f7d6a898 matched CI. Unsigned arm64 iPhone family 1, iOS 18 minimum, com.medalightrt.app 1.1.2, MetalFX linked and eight shader names present. Xcode 26.3 SDK 26.2. AppIntents metadata skipped without dependency.

45 portable PASS lines. iPhone 16 Pro Simulator raster smoke passed with token E0CD43F3-5D92-421A-8958-9C80C22D7E9E. T03 output persistence, drawable retry, rollback and 720/1080 swaps, T04 synthetic history and pan, T06, T07 motion inputs, T10 through T13 subsets. Daylight capture has distinct sun and shade with visible stair steps on raster shadow edges. Simulator excludes Transport.metal and reports interpolation unsupported. Both deferred steps skipped.

Next preserve phone data independently, sign a copy and verify identity before testing. Compare fixed-camera and moving hybrid/path shots in the same room, night and sun angles on iPhone 16 Pro. Check two-bounce T04 logs, partial occlusion, colored bleed, mirror geometry, cloud shadows and shafts. Test paused slider interaction, saved looks after restart and T07 interpolation on iOS 26+. Record matched T08/T15 frame intervals, memory and heat. No physical image, performance or flicker conclusion. B03 stays open.

## v1.1.3 · iPhone 16 Pro

CP00. Worktree build/refine on codex/iphone-v1.1.3 from clean b2561dc47b38fc9e42eb9f66ce9b8ad35803efc2. git ls-remote and gh run list confirmed the source and last success above. git diff dcb81f0 b2561dc only changed this file. Local git rev-parse backup/iphone-v1.1.2-dcb81f0 matches the exact built SHA. From original checkout use git worktree add --detach build/restore112 backup/iphone-v1.1.2-dcb81f0 and run build/50415797458/verify.ps1 (passed again, archive outside version control). Preserve phone data separately as above.

Next CP01 Options, SettingsPanel, MetalView and Frame, Surface.h and portable tests. Guard paused preview against simulation, pending GPU work and thermal pressure. Then GI reconstruction, Transport glossy, cloud density, diagnostics and one build.yml dispatch. B03, reported dark reflections and thermal pacing open. Windows lacks Swift and Metal SDKs.

CP01 from dbbf693. Options, SettingsPanel, MedalightRTApp, MetalRenderer, Surface.h, Tests/main. Static git diff --check passed. Default 25% yields unity through the entire cycle, full night spans 0–4 times baseline. Unused atmosphere.w carries scale. No change to gain, flash events or emitter power. Paused preview reuses last active scene, resets reconstruction and coalesces GPU work, suppressed under memory pressure or critical heat. Added migration and curve checks for CI. Next CP02 retain unscaled history and migrate legacy intensity without dropping saved looks.

CP02 from f3a73e4. Options, Preferences, SettingsPanel, Transport, Reconstruction and Tests/main. Static limits.x audit and diff checks passed. Retain two cosine-weighted segments, emitter importance sampling, per-layer sparse budgets, camera and wind reprojection, actor exclusion and motion correction, edit invalidation, four-tap depth/key rejection, second moment, confidence and 3x3 edge-aware reconstruction. Existing 64 HDR bound is not statistical firefly removal. Gain previously changed moments and confidence thresholds. Keep them calibrated, scale only at composition including blur and transmission. No new filtering without measurements. Next CP03 audit hit lighting against through() and primary. B03 remains open.

CP03 from 02a85df. Transport.metal static call and diff checks passed. glossy previously stopped at lighting() for one-bounce mirrors, omitting diffuse sky, two-segment bounce lighting and dielectric transmission. This explains black results on unlit occluded hits without establishing the pictured material. Share secondary radiance with transmission. Keep GGX, Smith, Fresnel, material cutoff, shadow tests, emission suppression, range miss sky, sparse layer checks and common HDR postprocess. Added work and current-frame noise require device checks. Reflected transparent objects use the central wavelength. Next evaluate depth reuse before CP05.

CP04 on c7c05d2. MODULE_MAP documents the depth and HDR access audit against encode, transport and resolve. Static diff passed. No SSR implementation or timing claim. Hardware A/B blocked without device. Next CP05 vary volumetric density within the existing slab and sample budget.

CP05 from a64cce2. Surface.h, Reconstruction.verifySampling and MetalRenderer check. Local numerical sweep across 101 mass values kept the height envelope inside 137–175. git diff --check passed. Fixed-seed weather cells replace the finest detail octave, vary altitude and optical depth, reject empty heights before 3D sampling and share the profile with shadow rays. Keep the original solar disk, voxel mode, 12 view samples, directional extinction, wind, early termination and cloud-free GI. No additional weather override or temporal buffers. GPU cost and motion unverified. Next CP06 protect zero-contribution paths and check pacing.

CP06 from 308275b. MetalRenderer, Surface.h, Transport. git diff --check and RenderPolicy/FrameMetrics audit passed. Skip zero-energy glossy and cloud paths and opaque first photon material reads. Relight paused settings at most 20 times/s with at most one in flight. Normal RT, FG, scaling, AS and heat policy unchanged. The notice is a cap. Serious or critical heat establishes a 12 s hold, critical pauses for at least 5 s, automatic fair heat caps at 30 and user/display limits still apply. It does not identify a bottleneck. Next CP07 extend simulator settings tests, version package and dispatch CI.

CP07 WIP on 304529c. SimulatorCheck, MedalightRTApp, project.yml, Scripts/package.sh. git diff --check dcb81f0 passed. Last successful build 50415797458. Next git push -u origin codex/iphone-v1.1.3 and gh workflow run build.yml --ref codex/iphone-v1.1.3. Verify portable suite, SDK compilation, package, iPhone smoke and archived hash. Primary risks are secondary ray cost, paused preview state, motion noise and cloud shadows. No physical results.

[Run 50423345695](https://github.com/medafeiz/medalightRT/actions/runs/50423345695) dispatched on 8f8ebe9f54fab8618ea808d4fd4051b0d767709d. Confirmed matching head. Archive under C:/Users/muhdn/medalightRT/build/50423345695. Compare the SHA256 in Diagnostics/validation.log using the version-adjusted verify.ps1 there.

### Physical validation matrix

- Scenarios 1–4, 15. Match dcb81f0 in the same indoor room and outdoor sun angle at 25% environment, 100% GI. Repeat at midnight with clear weather, 0% sky and no lamps, then add/remove exposed colored emitters near neutral walls. Pan past corners, compare disocclusion, planar noise, saturation and bleed at 0/100/300% GI.
- 5–8. Pan mirrors across on-screen and off-screen blocks, lit and shadowed walls, large emitters, metals of differing roughness, glass and water. Check hit visibility and stability at sparse settings. Scenario 6 has no SSR transition in this build. Benchmark remains open.
- 9–11. Compare clear and cloudy climates in volumetric mode, thick bases, small clusters, gaps, horizon, wind and camera movement. Check cloud shadows and disk against the reference.
- 12–14. Back up phone data first. Test live drag, Apply, restart and custom looks on an existing world copy. Check RT, two bounces, temporal and spatial MetalFX, generated frames where supported, output controls, saves and recovery. Run matched T15 as described in MODULE_MAP. Rendered, presented, generated FPS, CPU, scene GPU, reflection, GI, cloud, scaling and interpolation times, Metal memory and thermal state are all pending for both builds.

Verified iPhone 1.1.3 build 4. Source 8f8ebe9f54fab8618ea808d4fd4051b0d767709d. [Workflow run 50423345695](https://github.com/medafeiz/medalightRT/actions/runs/50423345695) job 155578788209 passed. [IPA 17282183163](https://github.com/medafeiz/medalightRT/actions/runs/50423345695/artifacts/17282183163) and [Diagnostics 17283171194](https://github.com/medafeiz/medalightRT/actions/runs/50423345695/artifacts/17283171194) downloaded. build/50423345695/verify.ps1 matched CI SHA256 d7cf41acfbb968b07771d9bc50c48ed65acebda1ff3856723702585175661c9d for MedalightRT.ipa (1070797 bytes). Unsigned arm64, iOS 18 minimum, iphoneos26.2 SDK, com.medalightrt.app, MetalFX linked and eight shader names. AppIntents metadata skipped without dependency.

45 portable PASS lines including legacy options and named looks, fixed depth, saves and thermal policy. Simulator raster smoke CAD0B87F-60B9-4D52-B502-EBB1E7796221 passed settings persistence including night and GI, rollback, 720/1080/720, drawable retry, material and cloud assertions, GGX, motion vectors, history and photo. T04 synthetic 16-frame pan input variance 0.00104167 and resolved 0.00006057 matched 50415797458. This does not measure gameplay noise or speed. Device-only Transport compiled for Release. Neither actual hardware rays nor frame interpolation were demonstrated by simulator. Deferred steps skipped.

Next run the physical matrix above on a signed copy after data backup. B02–B05 remain open. No SSR benchmark, physical performance delta or final visual acceptance.

## v1.1.4 CP00 · iPhone 16 Pro
Isolated build/clouds at 28b51f9f2ac4f4269d54919064dabc3c2cb810c7. Only CHECKPOINT and MODULE_MAP differ from 8f8ebe9. Local tag recovery/iphone-v1.1.3-50423345695 points to that Release source. gh run list -L 3 and ../50423345695/verify.ps1 passed against the archive above. Recover with git worktree add --detach ../restore113 recovery/iphone-v1.1.3-50423345695 from build/clouds and use the verified sibling IPA. Back up device data separately.
Next CP01–03 replace the 137–175 envelope in Surface.h, clip against Transport and raster hits and check Reconstruction probes. Risk of grazing undersampling. CP04–06 address missing outer blockers and sky fill. No new API or resource planned.

CP01–03 on 28b51f9. Surface.h, Transport.metal and Reconstruction.metal share the new 120–248 field, height-varying cells, directed optical depth, distance erosion fade and clipped camera segment. Local scalar sweep passed 101 profile bounds and 2,271 intersecting segments including horizontal rays. git diff --check passed. Keep 12 volume samples and existing internal resolution. No dedicated history or extra surfaces. Pending SDK, grazing and thermal checks. Next use the existing horizon mesh for directional visibility.

CP04–05 on f60369da33aa4f204331ee5c371687769b9368be. Geometry draws both rings but distant is excluded from the AS. A ray miss returned full visibility and the sun map was skipped with RT and fog off. MetalRenderer now draws both into the existing snapped map. Surface.h and Transport compare beyond the conservative resident interval, preserve RT distance, clear-media testing and blocked rays, and defer terminal haze from 63% to 81% of horizon. Exposure and tone do not classify shadows. Direct shadows are current-frame, GI history is separate. Static binding and depth scale review and git diff --check passed. Extra raster cost, bias, PCF overlap and streaming need device tests. Next CP06 tune daylight sky fill only.

CP06–07 WIP on f8a023b61968a6889c9a9cf788b8bf8a411f509b. Options, SettingsPanel, MedalightRTApp, MetalRenderer, Surface.h, Tests/main.swift, SimulatorCheck, project.yml, Scripts/package.sh. Artistic Shadow Strength defaults to 80%, targets daylight sky on diffuse paths only. Existing settings retain cloud choice. New Medium and High select Volumetric. Static preview propagation, version and diff checks passed. Last verified build 50423345695. Next push codex/iphone-v1.1.4 and gh workflow run build.yml --ref codex/iphone-v1.1.4. Verify saved looks, raster smoke and Release IPA hash. A18 performance and visual gates pending.

### CP08–09 · iPhone 16 Pro validation procedure
Release candidate 9070febb31a129c7e5ad72bea011d9a11fdff942. Local source checks only pending CI. Back up saves, use signed copies on the same phone and restore the same snapshot before each run. Compare against run 50423345695. Lock time, position, view, coverage, elapsed wind, render size, RT, GI, scaling, cap, display brightness, battery and ambient conditions. Record any effective settings changes.

- T01–07. Choose Volumetric explicitly in both builds. With coverage 0.63 and elapsed 0 start near X/Z 320/320, cross from 110 through 180 to 260 and back. Look level and down, strafe and reverse. Compare 512/-32 and clear weather. Check gaps, relative motion, extinction against terrain, base shadow, overlapping towers and sun rim at noon, sunset and midnight. These are search anchors from a local scalar approximation, not guaranteed device coordinates. On a 16-unit grid over ±512 with 2-unit vertical spacing, 1,578 of 4,225 columns had no samples above density 0.1. The 320/320 column had 56 samples spanning 124–234, 512/-32 had eight spanning 162–176. Metal arithmetic may differ.
- T08–11. Repeat a slow pan under trees and roofs, across a ridge and along the 4/7/14 chunk bands, noon and low sun. Check for bands, leaks, self-shadow acne and temporal trails. Run the T04 baffled room seed 404 with colored lamps on and off and two diffuse bounces.
- T12–15. Sweep strength 0/80/100 while paused. Test Apply, rollback, relaunch, named looks and v1.1.3 world copies. Compare mirrors, glass, water, sun disk, shafts, GI and night sliders. Check spatial and temporal MetalFX and FG on/off with capability and actual presented counts.
- T16. Repeat T15 Observatory seed 1 and coastal 170450, 60 s stationary then moving loops for 15 min per build after cooling to nominal. The built-in probe resets Options to Voxel. Also repeat the saved Volumetric flight manually for cloud cost. Alternate build order. Record native submitted, presented and generated FPS separately, frame p50/p95/p99, CPU, GPU scene, scale, FG, peak Metal bytes, thermal changes and seconds under pacing. Use matching Metal captures for shadow map and fused lighting attribution. Report cloud, GI and RT shadow times as unavailable if inseparable. No physical comparison yet.

### CP09 · verified v1.1.4 build 5
Source 9070febb31a129c7e5ad72bea011d9a11fdff942. [Run 50428682493](https://github.com/medafeiz/medalightRT/actions/runs/50428682493) job 155596481332 passed. [IPA 17285765175](https://github.com/medafeiz/medalightRT/actions/runs/50428682493/artifacts/17285765175) and [Diagnostics 17284962370](https://github.com/medafeiz/medalightRT/actions/runs/50428682493/artifacts/17284962370) archived via gh run download in build/50428682493 under the original checkout. verify.ps1 matched CI SHA256 0e5a9ad2a7f28bc88dc8eb39ec430a03c94661b021350079bbe287a9e354ce3d for MedalightRT.ipa (1,077,358 bytes). Unsigned arm64, iOS 18 minimum, SDK iphoneos26.2, MetalFX linked and eight shader names verified.
45 portable PASS lines. iPhone simulator raster smoke 0FD63215-C71B-4727-B95D-147906490080 passed profile assertions, settings persistence including strength, injected rollback, 720/1080/720 swaps, shadow media and cutouts, GGX, motion, photo and save failure recovery. Release compiled device transport. No physical RT, MetalFX FG, visual or sustained performance results. Next sign a copy after backup and run the CP08–09 matrix above. B02–05 remain open.

## v1.1.5 CP00–01
Clean codex/iphone-v1.1.5 at 32756054db73677a4e3cd3d657137bbd8807f616 in build/recovery. git ls-remote matched v1.1.4, Get-FileHash matched 50428682493 above. Restore via separate worktree at 9070feb or preserved IPA. Public dev-r026 already renamed, description cleared via gh api, homepage/topics empty, Pages off. Update active README remote examples. No changes to saved data.
Owner phone evidence 10 rendered / 21 presented / 10 generated per second, scene 87.3 ms, scale 5.1, interpolation 9.4. Draw wall 71.8 includes drawable, queue and scheduling delays. Pending actual presentation and skipped ticks are outside that interval. Next instrument MetalRenderer, FrameMetrics, World and Geometry and test separate clocks. Optimize only equivalent shader paths. Risks include shadow coverage, actor identity and temporal stability. Windows lacks Apple SDK.

### CP02–10 build candidate
4a21447 adds thread CPU vs wall, worker and queue diagnostics, labels and exact actor batch reuse. WIP App/{Transport.metal,Surface.h,Reconstruction.metal}, project.yml and Scripts/package.sh. Skip zero distant sunlight, blocked BRDF, air extinction, inactive glossy guide reads and saturated cloud noise. Preserve two diffuse segments, angular samples, interface budget, motion, jitter, buffer depth, thermal policy and all options. No new frame queues. Last pass 50428682493. git diff --check and scalar V8 comparisons passed for 375291 cloud cases and 108 shadow cases. These checks exclude hardware execution. Extra depth reads on locally blocked paths may offset savings. Next push isolated ref, gh workflow run build.yml --ref codex/iphone-v1.1.5, verify IPA and smoke, then matched phone A/B. B02–05 open.

### CP08–10 local validation
503a8db and Tests/main.swift locked configuration regression, MODULE_MAP.md timing definitions. git diff --check passed. New Swift tests, SDK build, simulator and hardware pending. Automatic review blocked source publication to the public repository. Await specific permission before push and dispatch. Preserve original checkout and build/clouds.
