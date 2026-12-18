# v1.1.1 Light R02 · iPhone 16 Pro

## CP0 recovery

Original checkout `~/medalightRT`, branch `medalightRT-v1.1`, local and fetched origin at `aa18ac357903596355fa6d40646d31f6e757af39`. Only untracked Docs present. Verified local tag `backup/v1.1-pre-maintenance-aa18ac3`. Work in `~/medalightRT-maintenance-R02` on `codex/medalightRT-v1.1.1-maintenance`. Use `git status -sb` and `git log -4 --oneline` to identify the current checkpoint commit.

Backup root `~/MedalightRT-recovery-aa18ac3-R02/` outside Git. Get-FileHash SHA256 matched both originals and copies.

- `build/49783415500/MedalightRT.ipa` — `5fbb9a31ac937b004092fde63af1cb5a07034f9f200281e77e4f2ffc24c69f64`. [Run 49783415500](https://github.com/medafeiz/medalightRT/actions/runs/49783415500) success, [artifact 16991353258](https://github.com/medafeiz/medalightRT/actions/runs/49783415500/artifacts/16991353258). R01 records 43 portable PASS lines, unsigned arm64 Release and iPhone simulator smoke.
- Original root `MedalightRT.ipa` — `299fb58d6ad1526f6668c0572808d2afb35abbcd77ab82822c18cd6f683a28bb`. Separate historical binary. Installed IPA unknown.

For rollback use the original checkout or create a fresh worktree at the tag. Verify the chosen IPA hash. Back up phone worlds, preferences and packs independently before testing. Check signing, bundle identity and data compatibility before any in-place installation or downgrade. Never uninstall to test.

## Progress and validation

CP1 based on aa18ac3. See [map](MODULE_MAP.md), [rules](AGENTS.md), [scope](DEFERRED_PLATFORMS.md) and this checkpoint. Tracked paths and key symbols checked. Run staged diff and link checks before commit. No build inputs changed.

R01 feature work paused. See original local `Docs/MedalightRT_v1.1_R01/` PROGRESS.md, VALIDATION.md, 02_BUG_TRACKER.md and 04_ACCEPTANCE_TESTS.md. No bug closure. Lag, noise, blur, heat and physical T01–T16 remain open, including private T09 fixtures. No phone backup confirmed.

CP1 14f3d6b passed staged diff, link and path checks. CP2 moves the unchanged Soundscape class from App/Game.swift to App/Soundscape.swift. Foundation provides math and logging. AVFoundation moves with audio. Game owns the same instance and callbacks. Reconstruction check passed ignoring checkout line endings. project.yml includes App. MODULE_MAP.md and CHECKPOINT.md updated.

CP3 review only. Pipelines loads rasterLight from Reconstruction.metal. Keep smoke, primary visibility, unsupported-device fallback and recovery separate from supported hardware RT gameplay. No proven dead code. Keep renderer passes, shader ABI, GI, MetalFX and policy unchanged.

Next push only this branch, check for existing CI on HEAD, dispatch once with gh workflow run build.yml --ref codex/medalightRT-v1.1.1-maintenance and validate the new IPA and iPhone smoke. Last passing source remains aa18ac3. Audio behavior requires device checks.
