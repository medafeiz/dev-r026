# MedalightRT

An offline creative voxel sandbox for landscape iPhone, built in Swift, SwiftUI and Metal. Phase 1 is a development build. Read [verification and limitations](PHASE1.md) before testing. The performance target is 30 rendered and 60 presented frames per second at 1080p with Performance scaling and interpolation. Hardware measurements are still needed.

## Get the unsigned build

Open [device runs on codex/iphone-v1.1.5](https://github.com/medafeiz/dev-r026/actions/workflows/build.yml?query=branch%3Acodex/iphone-v1.1.5), choose a successful run at the desired commit, and download **MedalightRT-IPA**. GitHub may require sign-in. Extract the outer artifact zip once. Keep MedalightRT.ipa intact. Compare its SHA-256 with the value in the run's validation log. Run artifacts expire.

For Windows with GitHub CLI, use a new output directory for each run.

```powershell
gh run list -R medafeiz/dev-r026 -b codex/iphone-v1.1.5
gh run download RUN_ID -R medafeiz/dev-r026 -n MedalightRT-IPA -D build/RUN_ID
Get-FileHash -Algorithm SHA256 build/RUN_ID/MedalightRT.ipa
```

## Install on the test phone

1. Use an iPhone with iOS 18 or later. Target iPhone 16 Pro on iOS 26 or later for the newest effects. Back up any existing app data first. Keep the same signing identity and bundle ID across updates to retain access to the sandbox.
2. Install [Sideloadly](https://sideloadly.io/) and its required Windows Apple components from their official distributors. Connect the unlocked phone over USB and trust the computer.
3. Select the device, load MedalightRT.ipa, choose Apple ID signing and start. Handle authentication and two-factor challenges locally. Keep signing material out of the project.
4. Follow iOS prompts for profile trust under Settings → General → VPN & Device Management. If required, enable [Developer Mode](https://developer.apple.com/documentation/xcode/enabling-developer-mode-on-a-device) under Privacy & Security and confirm after restarting.
5. Refresh provisioning before it expires. Sideloadly describes a seven-day validity period for free accounts. Gameplay itself needs no account or connection.

## Play

Choose **Create world** for seeded islands or a flat build site. A blank seed generates a random number. **New lighting test scene** creates an independent Observatory save. Reopen it through the world list.

* Drag the stick to walk. Drag open space to look. The hare toggles sprint and the plane toggles flight. Hold the up arrow to jump, rise or swim. Hold down to crouch or descend.
* Aim at a surface within seven blocks. Minus removes it. Plus places the selected block against that face. Tap a hotbar slot, then the grid to replace it. Search by block name or category.
* The portrait icon switches cameras. Pause to save, change settings or leave. A settings change reloads the current world from the in-memory snapshot. Adjust field of view, handedness, sensitivity and control size in Settings.
* Medium is the initial profile. Choose Custom for individual rendering controls. Low uses shadow maps. Turn on the performance overlay to compare requested settings with the active backend and timings.

## Build from source

Use a clean checkout of codex/iphone-v1.1.5 on macOS. CI selects Xcode 26.3 on macos-15 with the iOS SDK, XcodeGen and the Apple Metal toolchain. Install XcodeGen with Homebrew. If `xcrun --sdk iphoneos metal -v` fails, run `xcodebuild -downloadComponent MetalToolchain`. The [device workflow](.github/workflows/build.yml) is the reference for automated tests and simulator capture.

```bash
mkdir -p Config
xcodegen generate
plutil -lint Config/Info.plist
xcodebuild -project MedalightRT.xcodeproj -scheme MedalightRT \
  -configuration Release -destination 'generic/platform=iOS' \
  -derivedDataPath build/DerivedData ARCHS=arm64 ONLY_ACTIVE_ARCH=NO \
  CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO CODE_SIGN_IDENTITY="" build
bash Scripts/package.sh
```

XcodeGen writes Config/Info.plist. Xcode compiles all Metal sources into default.metallib. Original textures and sounds are generated locally at runtime. The packaging script unpacks and verifies Payload/MedalightRT.app in a temporary directory. CI attaches build.log and validation.log under Diagnostics. Manual workflow dispatch depends on the workflow being present on the default branch. Dispatch build.yml manually with the codex/iphone-v1.1.5 ref.

## Imported materials

Use Materials → Import pack for a local .mcpack. Only import packs you have permission to use. User data stays on the device. **Restore originals** disables the installed pack. Only one installed pack is active at a time.

Supported ZIPs use stored or Deflate entries, without encryption, ZIP64 or archive comments. Limits are 24 MiB input, 4,096 entries, 2 MiB per entry and 40 MiB expanded in total. The parser rejects unsafe paths, malformed offsets, CRC mismatches on selected entries and excessive expansion. It reads entries in memory. It never runs scripts.

Recognized paths end in textures/blocks/NAME.png. The mapping in [Block.packKey](App/Core/Terrain.swift) includes grass_top, dirt, stone, sand, snow, log_oak, leaves_oak, tallgrass, flower_dandelion, water_still, glass, glass_orange, copper_block, iron_block, glowstone, concrete_red, concrete_blue, quartz_block_side and obsidian. Images must be single square PNGs up to 256 × 256. The texture array resamples layers to the largest active size, at least 16.

A NAME.texture_set.json may contain a minecraft:texture_set object with local, extensionless references for color, normal, heightmap and metalness_emissive_roughness. MER reads metalness from red, emission from green and roughness from blue, per [Microsoft's texture-set documentation](https://learn.microsoft.com/en-us/minecraft/creator/reference/content/texturesetsreference/texturesetsconcepts/texturesetsintroduction). Albedo alpha controls transmission for water and glass. Solid primary faces remain opaque. Height drives a single UV offset. Constant or nested references, animation strips, TGA, MERS, scripts, custom models, alternate terrain atlases, entity data and general cutout blending are outside this subset.

## Recovery and diagnostics

The private Library/Application Support/Worlds folder holds UUID-named, versioned saves. Each save uses atomic replacement with a previous valid copy. Reopening a damaged world tries that backup. Both copies remain in place if neither passes validation. Pause and exit cleanly before closing the app. A force-quit during active gameplay may trigger precautionary recovery.

After an unexpected exit during play, launch again. The app restores Low graphics, disables ray tracing and selects its original pack. Reopen your world, then enable advanced options one at a time. Recovery leaves the saved worlds intact. Do not uninstall the app as a recovery step. Installation removal can erase its sandbox.

Use Pause → Export log or the Materials log button when a log exists. The file is also accessible via Files → On My iPhone → MedalightRT → Medalight.log. Record the commit, phone, iOS version, preset, active backend, frame statistics, device temperature state and reproduction steps. Review local logs for private details before sharing. See the [physical validation sequence](PHASE1.md#iphone-validation).
