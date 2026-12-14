# Phase 1 engineering record

Target an offline landscape creative sandbox for A18 Pro, with one shared world and surface mesh for raster and Metal ray tracing. Keep the default branch intact. Deliver unsigned arm64 Release packages from medalightRT-phase1.

1. Establish the generated plist, SDK checks, device build and package validation.
2. Implement deterministic streaming, player interaction, persistence and native tests.
3. Integrate reusable chunk geometry, raster fallback, hardware transport, history and presentation.
4. Integrate controls, audio, graphics options, diagnostics and material import. Rebuild and check the artifact.

Initial audit found a static grid, a single diffuse shader and no physical device test harness. Physical rendering, thermals and frame pacing require a phone.
