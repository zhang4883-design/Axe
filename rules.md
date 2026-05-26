# Hard Rules — Always/Never (Read after any context compaction)

These rules override any improvised approach. If in doubt, follow this file.

## Data Logging
- `executePlan` automatically calls `addSignalLogging(mdl, spec)` — do NOT call it manually
- **NEVER** add To Workspace blocks manually — they clutter the diagram
- Access data via `simOut.logsout.get('signal_name')`
- odeBuilder with `'Logging', true` adds signal logging at build time (flat models)
- `executePlan` adds hierarchical logging after compose (multi-subsystem models)

## Plotting
- **ALWAYS** `autoPlotValidation(mdl, simOut, spec, figDir)` for comprehensive signal coverage (Category 2)
- **ALWAYS** generate paper figure reproductions (Category 1) for every `spec.validation_figures` entry
- **ALWAYS** `plotWithReference(simData, refData, opts)` for every `spec.reference_data` entry (overlay plots)
- **ALWAYS** match the paper's exact axis orientation and units — read the figure before plotting. If paper plots Y_lateral on X-axis and X_longitudinal on Y-axis, do the same. Never swap or rotate axes.
- **ALWAYS** mark start + target on XY trajectory plots (green triangle for start, red asterisk for target with coordinates in legend). Interpolate sparse paper data with `pchip` to show as smooth line — two smooth curves are directly comparable.
- **ALWAYS** hand-craft Category 1 plots for readability — these are presentation deliverables, not checkboxes. Use smooth interpolated lines for paper reference data (not dots), solid line for simulation, zoom to relevant region.
- Paper figure reproductions appear FIRST in the report, signal coverage SECOND
- Overlay plots (plotWithReference) count as Category 1 — they ARE the paper figure reproductions

## Standalone Reproducibility
- **ALWAYS** `writeValidationScript(outputDir, mdl, testConfigs, spec)` in Phase 12 (or Phase 10m)
- The standalone script must reproduce ALL validation tests without Claude
- Model must be playable with just the Play button (InitFcn loads all params)

## Eigenvalue Verification (OPTIONAL — only when needed)
- **ONLY IF** paper explicitly states eigenvalues/poles/time constants AND validation shows issues
- **SKIP** if all tests PASS and model behavior matches paper figures
- Convert time constants to eigenvalues: λ = -1/τ
- Convert natural frequencies: λ = -ζωn ± ωn√(ζ²-1)
- Results feed `rpt.subsystem_validation` in the report

## Sensitivity Analysis (OPTIONAL — only when needed)
- **ONLY IF** validation shows CLOSE or FAIL results and root cause is unclear
- **SKIP** if all tests PASS — sensitivity adds time without value
- Run on the 3-5 most uncertain parameters
- Results feed `rpt.sensitivity` + `rpt.sensitivity_meta` in the report
- **NEVER** run as a default step — it re-simulates N×2 times which is expensive

## Report
- **ALWAYS** save ALL figures to `fullfile(outputDir, 'figures')` — NOT `docs/figures` or any other path. `fillReport` emits `<img src="figures/...">` relative to `outputDir/report.html`.
- **ALWAYS** use `fillReport(outputDir, rpt)` for the primary HTML report
- **ALWAYS** run `[pass, issues] = validateReport(rpt)` before delivery — fix any issues
- **ALWAYS** include ≥3 tests, (≥1 comparison table OR ≥1 paper figure reference), ≥1 non-circular test
- **NEVER** deliver a report that `validateReport` rejects
- **OPTIONALLY** use `generateReport(outputDir, rpt)` for PDF output (in addition to fillReport)
- **NEVER** use `generateReport` as the only report — it produces generic output

## Paper Fidelity (Document Mode)
- **ALWAYS** use the paper's formulation: reference frame, coordinate system, equation form, and model architecture as presented in the source document
- **ALWAYS** use the paper's EXACT equation at the referenced number — do not rewrite into an "equivalent" form that uses different variables. If the paper's torque equation uses currents (iqs, idr), use currents — not a mathematically-equivalent flux-linkage form. Equivalent forms introduce different variables, different denominators, and different numerical sensitivities.
- **ALWAYS** store the paper's original equation numbers in `spec.components(i).eq_numbers` and `plan.components(i).eq_numbers` during intake — these are used for model annotations
- **ALWAYS** run full Phase 1-3 extraction (never manually construct a minimal spec — it misses `equations_raw_latex` and other fields that downstream phases depend on)
- **ALWAYS** identify ALL artifacts in the source (equations, tables, code, figures, algorithms) — not just equations
- **ALWAYS** extract parameter values from code listings when present — code output > table > prose > inferred
- **NEVER** substitute an alternative formulation (e.g., stationary frame when paper uses synchronous frame) based on personal preference or prior experience — even if both are mathematically equivalent
- **NEVER** rewrite an equation into a different variable set (e.g., replacing currents with flux linkages via the inverse inductance matrix) — even if the result is algebraically identical. Different forms have different inputs, different numerical conditioning, and different wiring requirements.
- **NEVER** skip the spec pipeline in a test run — it validates report completeness
- **NEVER** ignore code appendices/listings — they often contain the only correct parameter values

## Building — ONE CALL: `executePlan(plan, 'Spec', spec, 'OutputDir', dir)`
- **ALWAYS** use `executePlan(plan, ...)` as the SINGLE entry point for Stages C-F
- **ALWAYS** use `odeBuilder` as the default builder (auto-sorts algebraics, sets Constants, writes InitFcn, wires algebraics)
- **ALWAYS** include `decision_path` for every component in the plan — `validatePlan` rejects plans without it
- **ALWAYS** call `findBlock` before claiming no standard block exists — the decision tree requires evidence, not assumption
- **NEVER** use MATLAB Function blocks UNLESS the decision tree legitimately routes there — the tree is the authority on when MF blocks are appropriate. The legitimate path is: `is_standard_block == false` AND `has_tightly_coupled_conditionals == true` (3+ coupled equations with if/else that cannot decompose). Every other path leads to a proper builder.
- **NEVER** use add_block/add_line to hand-build a component that a builder can construct — if you find yourself writing `add_block(...)`, STOP. You are bypassing the pipeline.
- **NEVER** use Mux→MATLABFunction→Demux as a substitute for proper Simulink signal flow — this pattern is the #1 sign of builder bypass
- **NEVER** use persistent variables in MATLAB Function blocks for state/mode logic — use Stateflow (stateflowBuilder) or Integrators (odeBuilder) instead
- **NEVER** close the model between build and createHierarchy (stale handles)
- **NEVER** put physical parameters in `buildInterface` ports — interface ports are for signals that flow between components at runtime. Physical parameters (m, Cd, Kp, R, L, etc.) stay as internal Constants driven by InitFcn. However, **operating conditions** (supply frequency, input voltage, load torque, reference commands) that the paper shows as system-level inputs on its block diagram ARE interface signals — expose them as top-level blocks even if they happen to be constant during a particular simulation. The test: does the paper's block diagram show it as an arrow entering the system? If yes → top-level input. If it only appears in a parameter table → internal Constant.
- **NEVER** skip the decision tree — jumping to odeBuilder or MATLAB Function without traversing branches 1-6 first is a plan violation that `validatePlan` will catch

## Stage C-F Enforcement — `executePlan` is the ONLY path
- **ONE CALL** runs the entire pipeline (C→D→E→F):
  ```matlab
  [topMdl, result] = executePlan(plan, 'Spec', spec, 'OutputDir', outputDir);
  % Runs: validatePlan → build → compose/hierarchy → auditModel → validate → report
  % Gates must pass. If any fails, it errors with diagnosis.
  ```
- **IF `executePlan` fails**: Read the error. Fix `plan.components(i).spec` or `plan.wiring`. Call `executePlan(plan, ...)` again.
- **NEVER** hand-build when `executePlan` fails — the correct response is fixing the plan input, not abandoning the pipeline
- **NEVER** call `add_block`, `add_line`, `new_system`, or write MATLAB Function block code during Stage C
- **NEVER** manually call post-build stages (addSignalLogging, evaluateTests, fillReport) — `executePlan` runs them automatically when `Spec` and `OutputDir` are provided
- **BANNED MATLAB patterns during Stage C** (if you type any of these, you are violating the pipeline):
  - `add_block(...)` 
  - `add_line(...)`
  - `new_system(...)`
  - `sfroot` / `chart.Script = ...`
  - `Simulink.BlockDiagram.copyContentsToSubSystem(...)`

## Hierarchy and Layout
- **ALWAYS** `createHierarchy` -> `cleanupHierarchy` -> port naming -> `layoutSignalFlow`
- **ALWAYS** call `layoutSignalFlow` AGAIN after Phase 8 adds programmatic blocks (8e)
- **ALWAYS** call `layoutSignalFlow` BEFORE `saveModelScreenshots` — screenshots without layout are unacceptable
- **ALWAYS** include `equation_ref` in plan components/hierarchy when building from a paper — use the IMPLEMENTED equation numbers (not the original form if a substituted version is used)
- **NEVER** use `arrangeSystem` for top-level layout (only inside subsystems)
- **NEVER** merge subsystems that the paper shows as separate blocks
- **NEVER** take screenshots or deliver a model without `layoutSignalFlow` having been called

## InitFcn
- **ALWAYS** `writeInitFcn(mdl, params, ics, model_id)` — model must run with just Play button
- **ALWAYS** include Phase 8 programmatic block parameters in InitFcn

## Subsystem Validation (Phase 7b)
- Phase 7b runs **after Stage C build, before Stage D compose** (between build and hierarchy/controllers)
- `executePlan` runs Phase 7b automatically when `spec.incremental_validation == true`
- **ALWAYS** fix subsystem test failures BEFORE proceeding to compose/controllers
- **NEVER** proceed to controllers with a failing plant — controller tuning cannot fix broken physics
- **NEVER** invent subsystem validation targets analytically — only use what the paper provides

## Controller Fidelity (Phase 8)
- **ALWAYS** replicate the paper's exact controller structure when `spec.controller_strategy == 'replicate'`
- **NEVER** substitute a static gain for a first-order lag (or any structural change)
- **NEVER** add invented damping terms (Kr, Kd) not in the paper to "fix" stability
- **NEVER** negate parameter signs without diagnosing the root cause first
- If the system is unstable with the paper's controller AND paper's parameters, the BUG is in your implementation — not in the paper

## Primary Scenario (Phases 1-3, 8, 10)
- **ALWAYS** extract `primary_scenario` in Phase 1-3 (the paper's main demo/result)
- **ALWAYS** extract `scenario_signals` (signals needed for feedback and plotting)
- **ALWAYS** build command/reference generation in Phase 8 if `primary_scenario.requires` includes it
- **ALWAYS** run the primary scenario as one of the ≥3 tests in Phase 10
- **NEVER** skip the primary scenario because "it's complex" — implement a simplified version

## Outport Completeness (Phase 11)
- **ALWAYS** run `verifyOutportCompleteness(mdl, spec)` after hierarchy creation
- **ALWAYS** add outports for all states and all `scenario_signals` before Phase 8
- **NEVER** leave integrator states trapped inside subsystems with no outport

## Validation Integrity (Phase 10)
- **ALWAYS** include at least one open-loop test (no controller) to independently validate plant
- **ALWAYS** use `evaluateTests(tests, 'Setpoints', setpoints)` to detect circular tests
- **NEVER** validate against setpoints your own controller targets (circular validation)
- **NEVER** count circular tests toward the minimum 3 tests
- **NEVER** mark PASS for timing/shape without comparing against the paper's figure
- **ALWAYS** report honest mismatches: "Slower", "Higher overshoot" is more valuable than fake PASS

## API Usage
- **ALWAYS** read the phase file for calling conventions BEFORE using odeBuilder, fillReport, or any helper
- **NEVER** guess argument format — check the function header or phase file examples
- **ALWAYS** inspect odeBuilder output after build: check block names, signal names, port handles
- **ALWAYS** use bare function syntax `exp(...)` OR LaTeX `\exp{...}` — both work in odeBuilder
- **ALWAYS** pass raw LaTeX in `rpt.subsystems(i).equations` — fillReport auto-converts to HTML
- **ALWAYS** populate `rpt.sim_setup` (solver, duration, ICs, notes) — fillReport renders it
- **ALWAYS** provide `rpt.overview_image` and `rpt.schematic` if the model has them

## Report Delivery Gate
- **ALWAYS** read the FULL report.html after generation and verify:
  1. Every section heading has content below it (no empty sections)
  2. Every `<img src="...">` file exists in figures/ (cross-check with Glob)
  3. Equations render as readable math (not raw LaTeX backslashes)
  4. Parameter tables have data rows
  5. Validation figures match test descriptions
- **NEVER** declare "done" without this verification pass
- **NEVER** assume fillReport handled something — verify the output

## Interactive Mode — Skip Policy

In interactive mode (user is present, giving live feedback), phases are judgment calls. Gates are not.

**Gates: NEVER skip (cheap, high-value, prevent wasted build time)**
- Schema validation (specSchema, validateBuilderSchema) — 5ms
- `validatePlan` before build — catches broken refs immediately
- Post-build compile check — 2 seconds
- `diagnoseFailure` after any FAIL — points you at the right artifact

**Phases: Skip when clearly unnecessary (explain in one sentence)**

| Phase | Skip condition | One-sentence justification |
|-------|---------------|---------------------------|
| A (full extraction) | User provides equations/spec directly | "User is the source — no document to extract from." |
| B (decision tree checkpoint) | Single obvious component, user already said which builder | "Only one component, builder obvious, no ambiguity." |
| B (decision_path struct) | User explicitly assigns builder | "User override — tree traversal proof not needed." |
| D (compose) | Single component | "Nothing to wire." |
| E (full ≥3 test suite) | User says "just build it" or prototype mode | "User accepts unvalidated model for iteration." |
| E (sensitivity analysis) | All tests PASS | "No failures to diagnose." |
| F (report/package) | User just wants the model open | "Deliverable is the .slx, not a report." |
| F (standalone script) | Quick prototype, user will iterate | "User owns the model from here." |

**NEVER skip even in interactive mode:**
- Builder schema validation before `executePlan` — a wrong spec format wastes 30+ seconds of build time; catching it in 5ms is always worth it
- `diagnoseFailure` after test failures — without it you iterate blind
- Post-build compile check — a disconnected port caught at compose-time saves the entire re-sim cycle

**The principle:** Gates are free insurance. Phases are work. In interactive mode, do the free insurance, skip the work when the user's presence makes it redundant.

## Phase Boundary Rule
- **ALWAYS** `Read` the phase file BEFORE starting that phase
- **ALWAYS** re-read current phase file after context compaction
- **ALWAYS** re-read THIS file (`rules.md`) after context compaction
