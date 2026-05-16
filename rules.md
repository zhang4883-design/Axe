# Hard Rules — Always/Never (Read after any context compaction)

These rules override any improvised approach. If in doubt, follow this file.

## Data Logging
- **ALWAYS** `addSignalLogging(mdl, spec, 'flat')` in Phase 7c
- **ALWAYS** `addSignalLogging(mdl, spec, 'hierarchical')` after Phase 11
- **ALWAYS** verify outport names before calling `addSignalLogging('hierarchical')`:
  ```matlab
  for i = 1:numel(spec.physical_subsystems)
      outs = find_system([mdl '/' spec.physical_subsystems(i).name], 'SearchDepth',1,'BlockType','Outport');
      fprintf('%s: %s\n', spec.physical_subsystems(i).name, strjoin(cellfun(@(b)get_param(b,'Name'),outs,'Uni',false),', '));
  end
  ```
- **ALWAYS** verify flat-stage logging worked after calling `addSignalLogging(mdl, spec, 'flat')`:
  ```matlab
  simOut = sim(mdl); assert(simOut.logsout.numElements > 0, 'No signals logged');
  ```
- **NEVER** add To Workspace blocks manually — they clutter the diagram
- Access data via `simOut.logsout.get('signal_name')`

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
- **OPTIONALLY** use `buildRptStruct` + `generateReport` for PDF (legacy path)
- **NEVER** use `generateReport` as the only report — it produces generic output

## Paper Fidelity (Document Mode)
- **ALWAYS** use the paper's formulation: reference frame, coordinate system, equation form, and model architecture as presented in the source document
- **ALWAYS** run full Phase 1-3 extraction (never manually construct a minimal spec — it misses `equations_raw_latex` and other fields that downstream phases depend on)
- **ALWAYS** identify ALL artifacts in the source (equations, tables, code, figures, algorithms) — not just equations
- **ALWAYS** extract parameter values from code listings when present — code output > table > prose > inferred
- **NEVER** substitute an alternative formulation (e.g., stationary frame when paper uses synchronous frame) based on personal preference or prior experience — even if both are mathematically equivalent
- **NEVER** skip the spec pipeline in a test run — it validates report completeness
- **NEVER** ignore code appendices/listings — they often contain the only correct parameter values

## Building
- **ALWAYS** use `odeBuilder` as the default builder (auto-sorts algebraics, sets Constants, writes InitFcn, wires algebraics)
- **NEVER** close the model between build and createHierarchy (stale handles)
- **NEVER** put parameters in `buildInterface` ports — interface ports are ONLY for signals that flow between components at runtime. Parameters (m, Cd, Kp, R, L, etc.) stay as internal Constants driven by InitFcn. If it's set once and doesn't change during simulation, it's not an interface port.

## Hierarchy and Layout
- **ALWAYS** `createHierarchy` -> `cleanupHierarchy` -> port naming -> `layoutSignalFlow`
- **ALWAYS** call `layoutSignalFlow` AGAIN after Phase 8 adds programmatic blocks (8e)
- **ALWAYS** call `layoutSignalFlow` BEFORE `saveModelScreenshots` — screenshots without layout are unacceptable
- **NEVER** use `arrangeSystem` for top-level layout (only inside subsystems)
- **NEVER** merge subsystems that the paper shows as separate blocks
- **NEVER** take screenshots or deliver a model without `layoutSignalFlow` having been called

## InitFcn
- **ALWAYS** `writeInitFcn(mdl, params, ics, model_id)` — model must run with just Play button
- **ALWAYS** include Phase 8 programmatic block parameters in InitFcn

## Subsystem Validation (Phase 7b)
- **ALWAYS** run `validateSubsystems(mdl, spec)` when `spec.incremental_validation == true`
- **ALWAYS** fix subsystem test failures BEFORE proceeding to Phase 11/8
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

## Phase Boundary Rule
- **ALWAYS** `Read` the phase file BEFORE starting that phase
- **ALWAYS** re-read current phase file after context compaction
- **ALWAYS** re-read THIS file (`rules.md`) after context compaction
