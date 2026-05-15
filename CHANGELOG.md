# Changelog

## v2.1 — Multi-Builder Composition & System Composer (2026-05-15)

### New Capabilities
- **System Plan Executor** (`executePlan.m`) — single entry point for heterogeneous builds. Takes a plan struct, dispatches to builders, composes, validates.
- **Cross-domain wiring** — signal-to-Simscape and Simscape-to-signal connections with auto-inserted converters (SL2PS/PS2SL).
- **System Composer integration** — architecture model generated pre-build for design review, with post-build conformance verification.
- **Bus bundling** (`bundleIntoBuses.m`) — groups 3+ signals from same producer into typed Bus Objects for readability.

### New Builders
- `simscapeBuilder.m` — physical network models (electrical, mechanical, thermal) using Simscape foundation library.
- `blocksetBuilder.m` — standard Simulink blockset components (tires, batteries, motors).
- `lookupTableBuilder.m` — empirical data as 1D/2D/nD lookup tables.

### New Utilities
- `buildInterface.m` — standardized port contract between all builders.
- `buildOdeInterface.m` — extracts interface from odeBuilder models (handles suffix conventions).
- `buildCpsInterface.m` — extracts interface from odeBuilder_cps models (Stateflow chart I/O).
- `composeModel.m` — wires independently-built components into a top-level model.
- `createXToSimProfile.m` — System Composer profile with builder stereotypes.
- `generateArchitecture.m` — plan struct to System Composer architecture model.
- `verifyArchitecture.m` — post-build conformance check (components, connections, ports).

### Improvements
- `odeBuilder_cps.m` — removes unconnected outports in SimulinkBasedStates (fixes composition).
- `getBlockInfo.m` — probes Simscape physical port domains via trial-connection.
- `simscapeBuilder.m` — uses `spec.name` for correct interface naming in composition.

## v2.0 — Initial Release

Single-builder pipeline: odeBuilder, odeBuilder_cps, createHierarchy, evaluateTests, report generation.
