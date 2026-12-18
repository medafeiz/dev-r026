# MedalightRT v1.1 R01

Owner revision of 16 December 2026 applies immediately. Continue this same goal exclusively for iPhone 16 Pro. Preserve all original iPhone scope, quality and acceptance criteria. Prioritize critical defects, rendering performance, stability, MetalFX, regressions and the unsigned Release IPA. Suspend all iPad and Mac or Catalyst development, debugging, optimization and validation until the owner explicitly authorizes resumption. Preserve their code, settings, evidence and pending work in [DEFERRED_PLATFORMS.md](DEFERRED_PLATFORMS.md). A platform-specific issue may block the iPhone release only if it exposes a shared defect affecting iPhone. Continue using macOS runners for iPhone builds and portable tests.

The local owner bundle lives in `Docs/MedalightRT_v1.1_R01/`. Follow its AGENTS.md here and throughout this branch. Use 00_MASTER_SPEC.md as the sole product spec, 01 through 05 as engineering guidance, decisions and gates. Continue the same goal across CP00–CP09. Inspect CHECKPOINT.md, PROGRESS.md, VALIDATION.md, the bug tracker, git status and CI before resuming. Preserve owner instructions, working IPA, saves, original art and branches. No unrelated changes, force pushes, paid extras, secret disclosure or publishing private packs.

Prioritize P0 and a usable build. Make small, tested commits on the isolated development branch. Before risky changes or long builds update the checkpoint with SHA, files, last passing build, commands, results, risks and exact next action. Maintain progress, validation and bug status per increment. Verify Apple APIs using official references and SDK compilation. Never present simulated GPU behavior, stubs, estimates or targets as measured results.

Use the existing macOS Actions workflow for unsigned arm64 Release builds. Keep artifacts by run ID. Report exact build links and paths, pending gates and unsupported states. Distinguish portable checks, simulator smoke and physical tests. Continue feasible work while external evidence is pending.

## Active task · v1.1.1 Light R02

The CP00–CP09 feature roadmap above is inactive during maintenance. Resume from [CHECKPOINT.md](CHECKPOINT.md) and [MODULE_MAP.md](MODULE_MAP.md). Consult the original checkout’s local R01 bundle for product contracts and open issues. Keep owner files private.

- Use targeted searches and small, reversible changes. Expand only for concrete dependencies. Maintain one module map and update affected evidence. Reuse results only for matching inputs and behavior.
- Keep one native Swift and Metal app, one world and one rendering pipeline. Preserve save and pack compatibility, settings, identity, shader ABI and CI. Keep hot paths data-oriented and avoid extra allocation, dispatch or synchronization. Require measurements for optimizations. Avoid new frameworks, wrappers and unnecessary splits.
- Preserve hardware RT and at least two GI bounces in supported gameplay, approved effects, FG preference and thermal policy. No silent quality changes. Retain internal raster, smoke and recovery paths. Require separate proof before legacy removal.
- Skip deferred implementation, tests and evidence in searches and validation. Use [the deferred index](DEFERRED_PLATFORMS.md). Preserve shared dependencies and build settings. Record the iPhone reason before inspecting a shared platform boundary.
- Before risky work verify a recovery ref and IPA outside Git, isolate a branch and worktree and checkpoint the next action. Phone data needs independent backup. Check diffs and targeted tests first, then integration CI for source changes. Separate static, portable, simulator and device results. Report actual effort and unresolved gates.
