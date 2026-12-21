# MedalightRT v1.2 Phase 00

Only Phase00 is compiled for this experiment. The v1.1 map remains at 024f82c.

- World.swift owns fixed-seed scenes, external faces, triangle expansion and two occupancy levels. Reference.swift owns CPU rectangle queries and fixtures.
- Trace.metal owns shared camera, raster primary, intersections, visibility and diffuse transport. The world-space direct and indirect terms can later be sampled at entity positions with explicit source and occlusion policies. No persistent light field.
- GPU.swift owns Metal resources, validation, submissions and timing. Benchmark.swift schedules workloads and exports measurements. App.swift owns controls and lifecycle.
- Phase00/project.yml and .github/workflows/build.yml isolate iPhone packaging. Checks/main.swift exercises portable geometry and reference behavior.
