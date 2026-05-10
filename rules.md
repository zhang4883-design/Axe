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
- **ALWAYS** `autoPlotValidation(mdl, simOut, spec, figDir)` in Phase 10c
- **NEVER** manually create plots with raw `figure`/`plot` calls

## Report
- **ALWAYS** `buildRptStruct(mdl, spec, tests, figDir, 'figures', figFiles, ...)` then `generateReport(outputDir, rpt)` — pass `figFiles` from `autoPlotValidation` to prevent stale figures
- **ALWAYS** set `rpt.equations_latex` and `rpt.equations_html` explicitly after `buildRptStruct` (it does NOT auto-populate these — Section 2 will be blank otherwise)
- **NEVER** hand-build HTML or LaTeX

## Paper Fidelity (Document Mode)
- **ALWAYS** use the paper's formulation: reference frame, coordinate system, equation form, and model architecture as presented in the source document
- **ALWAYS** run full Phase 1-3 extraction (never manually construct a minimal spec — it misses `equations_raw_latex` and other fields that downstream phases depend on)
- **NEVER** substitute an alternative formulation (e.g., stationary frame when paper uses synchronous frame) based on personal preference or prior experience — even if both are mathematically equivalent
- **NEVER** skip the spec pipeline in a test run — it validates report completeness

## Building
- **ALWAYS** use `odeBuilder` as the default builder (auto-sorts algebraics, sets Constants, writes InitFcn, wires algebraics)
- **NEVER** close the model between build and createHierarchy (stale handles)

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

## Phase Boundary Rule
- **ALWAYS** `Read` the phase file BEFORE starting that phase
- **ALWAYS** re-read current phase file after context compaction
- **ALWAYS** re-read THIS file (`rules.md`) after context compaction
