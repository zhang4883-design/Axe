# Changelog

## v2.2.1 — SimEvents Hybrid DES-Continuous Mode (2026-05-15)

### New Capabilities
- **Hybrid DES-continuous models** — `simeventsBuilder` now supports mixed discrete-event and continuous-time systems (like the MathWorks tank-filling example):
  - `spec.simulink_functions` — callable Simulink Functions (entity actions invoke them to exchange data between domains)
  - `spec.continuous_dynamics` — integrators, gains, sums, etc. running alongside DES
  - `spec.continuous_wiring` — wires continuous blocks, with `DataStoreRead:/DataStoreWrite:` syntax for cross-domain bridging
  - `spec.hit_crossings` — threshold event detectors (continuous → DES event bridge via Message Send)
  - `spec.data_stores` — shared state between entity actions and continuous dynamics
- Auto-selects `ode45` solver when hybrid fields are present (vs `VariableStepDiscrete` for pure DES)
- Simulink Function body wiring with `arg:` / `ret:` reference syntax
- Default `u->y` line inside Simulink Functions auto-deleted before custom wiring

---

## v2.2 — Stateflow & SimEvents Builders (2026-05-15)

### New Builders
- `stateflowBuilder.m` — pure discrete state machines (FSMs, mode managers, supervisory control, protocol controllers). Supports hierarchical states, transition guards/actions, events, typed I/O, and auto-wired Inport/Outport blocks. Distinct from `odeBuilder_cps` (no ODEs per state — pure logic only).
- `simeventsBuilder.m` — discrete-event simulation models (queuing networks, manufacturing lines, resource allocation). Supports 17+ block types: generators, queues, servers, switches, gates, resource pools, batch processing. Signal I/O bridging via Message Send/Receive.

### Integration
- `executePlan.m` — added `'stateflowBuilder'` and `'simeventsBuilder'` dispatches
- `generateArchitecture.m` — maps new builders to System Composer stereotypes

---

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
