# MedalightRT v1.2 Phase 00 — Voxel-Native Rendering Architecture

Isolated codex/v1.2-phase00-rt-benchmark at build/v12-phase00 from 024f82c76f4b9e8e5dccc672516b397895103f8a. Recovery via origin/codex/iphone-v1.1.8 and original build/50710344730/MedalightRT.ipa (SHA256 8966e8f87f482947588403453f06c8117e387882eba9ce01510635c818152021 verified). Last green v1.1 run 50710344730. External R02 backup hash checked. No phone backup confirmed.

Next check iPhone Metal query signatures and iPhone packaging in shared sources to avoid compiler regressions. Add standalone Phase00 target and dispatch-only benchmark job on experimental branch. Check git diff --check, local portable cases then one Release dispatch. Risks include edge ownership, thermal bias, no local Apple SDK. Preserve private Docs, releases and deferred code. B03 remains open.

## Preflight from c4010f3
Phase00/{App,Benchmark,GPU,Trace,project.yml}, Checks and branch-specific build.yml job ready. git diff --check, node Checks/portable.cjs (bindings, separate namespace, all mask addresses, 3180 analytic axis cases) and bash -n Checks/iphone.sh pass. Windows lacks Swift and Metal. No device results. Next commit, review changed paths against 024f82c, push only the isolated branch and dispatch build.yml once. Verify log, source.txt and SHA256SUMS.txt, preserve by run ID. Retry only confirmed infrastructure failure. No gameplay work.
