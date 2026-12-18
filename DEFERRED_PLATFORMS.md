# Deferred platforms for MedalightRT v1.1 R01

The owner suspended iPad and Mac work on 16 December 2026. Resume only after explicit owner authorization. The active release is iPhone 16 Pro. Preserve the other targets without developing, optimizing, debugging or validating them. A defect found on another host affects release only if it is a genuine shared iPhone defect.

## Last verified cross-platform baseline

- CP09e `80a5dc43a8944d7c080fb5fe1d2818b6502ea149` added universal iOS packaging, the tablet smoke path and the Mac Catalyst arm64 build. [Run 49656632863](https://github.com/medafeiz/medalightRT/actions/runs/49656632863) completed successfully using Xcode 26.3. [Diagnostics 16936631831](https://github.com/medafeiz/medalightRT/actions/runs/49656632863/artifacts/16936631831) are preserved locally under `build/49656632863/Diagnostics/`. The [universal IPA 16934712881](https://github.com/medafeiz/medalightRT/actions/runs/49656632863/artifacts/16934712881) is `build/49656632863/MedalightRT.ipa`, SHA256 `2bb165599ce54baa96b7f7539f8399784d9ff1b34a2f8a0a76937146b115aa9c`.
- CP07d `2ddccd943453710124e568681d363c6a7311def5` added the shared physical keyboard responder and touch coexistence. CP01g `98376fc2217393f770607b320d844d5ca8d7a84b` added save failure and retry checks. [Run 49657348096](https://github.com/medafeiz/medalightRT/actions/runs/49657348096) completed iPhone smoke and Catalyst compilation. The tablet step was cancelled at suspension. Retain its partial results without counting it as a completed run.
- CP09f `6e4bd902e0eaf5e008e74b0a0c6ff316f4ec28f6` is the last pushed workflow before suspension. Its [unsigned IPA 16937197551](https://github.com/medafeiz/medalightRT/actions/runs/49660430555/artifacts/16937197551) is preserved at `build/49660430555/MedalightRT.ipa`, SHA256 `a5f41672065d153b25a7b1824fa934f89c0c35fb879dc85d387453471fbb4c3d`. CP07e `7cca2b07b84623aaad1b43b9dd1b5e6b3935c172` changed shared reticle and interaction math. Later shared changes require independent validation on each deferred platform.

## iPad continuation

- `project.yml` retains families 1 and 2 and landscape support. `Scripts/smoke.sh iPad` uses the shared Simulator build and writes separate logs and screenshots. The iPhone workflow now overrides the device family and skips this step.
- CP09e iPad Pro 11-inch (M4) Simulator 18.5 ran raster at 1044×720 and 1566×1080. T03 settings swaps and injected rollback, T04 sampling positions and depth, T11 budgets, T12 wind and T13 photo and orbit restoration passed. See `iPad/simulator.log` token `013D1632-D2E7-4A86-B3A2-C5E18623852A` and `iPad/{menu,observatory,photo}.png` under the diagnostics directory.
- Last launcher screenshot showed a missing Optical Lab glyph and excess empty space. After authorization, first check the current launcher and reticle on tablet sizes, then T02 simultaneous touch and keyboard, T03 missing drawable, T10 exit failure, T13 safe areas and photo. T16 requires physical hardware. RT, MetalFX, HDR, memory, thermal and performance checks T04–T08 and T15 are unverified on iPad.

## Mac continuation

- `project.yml` retains `SUPPORTS_MACCATALYST: YES`. The existing build step compiles the shared engine and verifies arm64, `default.metallib` and the MACCATALYST platform marker. CP09e evidence is in `catalyst.log`. This is compile evidence only.
- The linker reported a missing Metal toolchain Swift search path for maccatalyst and a macOS MetalFX.tbd linked into Catalyst. No host launch or device capability result exists. After authorization, first inspect the SDK linkage and launch the preserved configuration on an eligible Mac. Check T16 API availability and actual runtime load before testing keyboard focus, touch coexistence, pointer needs, window resizing, live settings, RT, MetalFX and display timing. Physical Mac access is required.

## Restoration after authorization

Compare the current workflow and scripts with `6e4bd90` using `git diff 6e4bd90 -- .github/workflows/build.yml Scripts/package.sh Scripts/smoke.sh project.yml`. Keep intervening iPhone fixes. For an authorized tablet build remove the two iPhone family overrides, restore family 2 alongside family 1 in package checks and restore the tablet step condition on phone success. For authorized Catalyst work restore the Catalyst condition on device package success. Both original conditions also require an uncancelled run. Retain evidence in separate run directories and report device results separately.

## Maintenance scope index

DEFERRED until the owner explicitly resumes work. Skip tablet smoke invocations in `Scripts/smoke.sh`, tablet and Catalyst jobs or steps in `.github/workflows/build.yml`, and their `iPad/` and `catalyst.log` evidence under run diagnostics. Keep shared inputs and `project.yml` intact. No dedicated platform source directory was identified in tracked names.
