# MedalightRT v1.1 R01

The local owner bundle lives in `Docs/MedalightRT_v1.1_R01/`. Follow its AGENTS.md here and throughout this branch. Use 00_MASTER_SPEC.md as the sole product spec, 01 through 05 as engineering guidance, decisions and gates. Continue the same goal across CP00–CP09. Inspect CHECKPOINT.md, PROGRESS.md, VALIDATION.md, the bug tracker, git status and CI before resuming. Preserve owner instructions, working IPA, saves, original art and branches. No unrelated changes, force pushes, paid extras, secret disclosure or publishing private packs.

Prioritize P0 and a usable build. Make small, tested commits on the isolated development branch. Before risky changes or long builds update the checkpoint with SHA, files, last passing build, commands, results, risks and exact next action. Maintain progress, validation and bug status per increment. Verify Apple APIs using official references and SDK compilation. Never present simulated GPU behavior, stubs, estimates or targets as measured results.

Use the existing macOS Actions workflow for unsigned arm64 Release builds. Keep artifacts by run ID. Report exact build links and paths, pending gates and unsupported states. Distinguish portable checks, simulator smoke and physical tests. Continue feasible work while external evidence is pending.
