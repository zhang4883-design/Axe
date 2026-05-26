# xToSimV2 Skill — Comprehensive Audit Report (Revised)

**Date:** 2026-05-15  
**Revision:** 2 (corrected workflow understanding)  
**Scope:** 70 files (~24,000 LOC + ~4,000 lines docs)  
**Method:** Re-audited after reading all workflow paths: Single-builder ODE, Multi-subsystem ODE, Pure Simscape, Mixed-builder (executePlan/composeModel), and CPS/Hybrid.

---

## WORKFLOW MAP (context for findings)

Every file in this skill serves at least one documented workflow:

| Workflow | When | Key files (Stage D) |
|----------|------|-------------------|
| **Simple ODE** | 1 equation block, no hierarchy | Skip Stage D |
| **Multi-subsystem ODE** | Paper shows block diagram, same builder | createHierarchy → cleanupHierarchy → verifyConnections → promoteInputConstants → addProgrammaticBlocks → layoutSignalFlow |
| **Pure Simscape** | Physical network (topology IS model) | Skip Stage D (built in Stage C) |
| **Mixed-builder** | Components from different builders | executePlan → (each builder) → composeModel → bundleIntoBuses; System Composer review via generateArchitecture → verifyArchitecture |
| **CPS/Hybrid** | Mode switching with different ODEs per mode | odeBuilder_cps → (controllers) → validateCPSTransitions |

### File → Workflow Assignment (compose/ — 17 files)

| File | Workflow(s) | Role |
|------|-------------|------|
| `composeModel.m` | Mixed-builder (M5) | Top-level composer: copies subsystems, wires, inserts converters |
| `executePlan.m` | Mixed-builder (M4-M5) | Automated orchestrator: dispatches to all builders, calls composeModel |
| `generateArchitecture.m` | Mixed-builder (B4) | System Composer visualization before build (user review) |
| `verifyArchitecture.m` | Mixed-builder (post-M5) | Conformance check: built model matches architecture |
| `createXToSimProfile.m` | Mixed-builder | System Composer profile (stereotypes for each builder type) |
| `bundleIntoBuses.m` | Mixed-builder (M5) | Post-wiring: bundles 3+ signals into typed Bus Objects. Called by composeModel when BusMode != 'none' |
| `createHierarchy.m` | Multi-subsystem ODE | Reorganizes flat odeBuilder model into subsystems |
| `cleanupHierarchy.m` | Multi-subsystem ODE | Post-hierarchy: dedup inports, remove unused outports, ghost lines |
| `deduplicateInports.m` | Multi-subsystem ODE | Helper for cleanupHierarchy (merges same-source inports) |
| `internalizeSubsystemFeedback.m` | Multi-subsystem ODE | Helper for cleanupHierarchy (output→input loops) |
| `promoteInputConstants.m` | Multi-subsystem ODE | Moves input Constants from subsystems to top-level visible blocks |
| `addProgrammaticBlocks.m` | Both ODE + Mixed | Adds controllers, sources, sinks (Phase 8) |
| `verifyConnections.m` | Both ODE + Mixed | All ports connected check |
| `verifyOutportCompleteness.m` | Both ODE + Mixed | All states + scenario signals accessible |
| `insertAlgebraicConstraints.m` | Both ODE + Mixed | Resolves algebraic loops between subsystems |
| `layoutSignalFlow.m` | Both ODE + Mixed | Positions subsystems left-to-right |
| `annotateSubsystems.m` | All (Stage F) | Adds equation annotations; auto-called by saveModelScreenshots |

---

## CRITICAL FINDINGS (11)

### Builders (4)

| ID | File | Lines | Issue | Impact |
|----|------|-------|-------|--------|
| C1 | `simscapeBuilder.m` | 231-282 | **Connection Label bug** — single label per node, but Simscape requires one label per connection. Models built without errors but physical network disconnected. | **FIXED 2026-05-15** |
| C2 | `simeventsBuilder.m` | 639-694 | **signal_outputs port bug** — SimEvents blocks have statistics ports DISABLED by default. Must set `NumberEntitiesInBlock='on'` etc. before output port exists. Builder wires to nonexistent port. | Crash on any signal_outputs spec |
| C3 | `simeventsBuilder.m` | 646, 735 | **Output naming mismatch** — `outputNames` populated in wiring loop but discarded; `buildSimeventsInterface` regenerates from spec, causing port index mismatches with multiple outputs. | Wrong port wiring in composed models |
| C4 | `odeBuilder.m` | 1265-1332 | **Redundant algebraic wiring pass** — second pass re-processes already-handled edges. `m.outputVar` only tracks algebraic equations, not all variables needing re-wiring. | Spurious warnings, potential ghost wires |

### Compose (4)

| ID | File | Lines | Issue | Impact |
|----|------|-------|-------|--------|
| C5 | `addProgrammaticBlocks.m` | 177-179 | **Fcn/Mux struct mutation bug** — Pass 2 adds `mux_name` to local copy of blocks(i), but Pass 3 reads from original array (struct passed by value). Fcn inputs wire to wrong port. | Fcn blocks with multiple inputs fail |
| C6 | `executePlan.m` | 339-340 vs 406-410 | **validatePlan whitelist incomplete** — `validBuilders` list has 5 entries but `buildComponent` switch handles 7 (adds 'stateflowBuilder', 'simeventsBuilder'). Plans with those builders rejected by validator. | Cannot use executePlan for stateflow/simevents components (must bypass validation or call composeModel directly) |
| C7 | `createHierarchy.m` | 281-284 | **Multi-owner parameter loss** — Constants duplicated into groups(2:end) only. If group(1) subsystem deleted/replaced later, parameter disappears. | Silent parameter loss in multi-subsystem models |
| C8 | `cleanupHierarchy.m` | 113-119 | **Algebraic output protection uses loose `contains()`** — "Te" matches "Teout", "Te_calc", "Rte". An unrelated output whose name happens to contain an algebraic name substring gets incorrectly protected from deletion. | Over-preserved outports, cluttered models |

### Validate/Package (3)

| ID | File | Lines | Issue | Impact |
|----|------|-------|-------|--------|
| C9 | `stitchCPSOutputs.m` | 139 | **Unsafe eval()** — `eval(sprintf('%s = %g;', paramNames{i}, ...))` clobbers MATLAB builtins if param named `pi`, `eps`, `inf`, etc. | Wrong simulation results, hard to diagnose |
| C10 | `buildRptStruct.m` | 1589 | **Division by zero** — When `exp=0`, returns `abs(sim)*100` instead of proper handling (Inf or threshold comparison like evaluateTests does). | Incorrect error percentages in reports |
| C11 | `fillReport.m` vs `generateReport.m` | headers | **API confusion** — Different struct field expectations. `buildRptStruct` returns `.model_structure` (compatible with generateReport) but fillReport expects `.subsystems`. No SKILL.md guidance on which to use. | Pipeline crash if wrong function called |

---

## DOCUMENTATION FINDINGS (3)

| ID | Location | Issue | Impact |
|----|----------|-------|--------|
| D1 | SKILL.md file layout (line 500+) | **Incomplete file listing** — Only 9 of 17 compose/ files shown. Missing: executePlan, generateArchitecture, verifyArchitecture, createXToSimProfile, bundleIntoBuses, promoteInputConstants, annotateSubsystems, insertAlgebraicConstraints. | LLM may not discover these tools; user gets incomplete picture of skill |
| D2 | SKILL.md + phase_06_07.md + phase_11.md | **Phase 7b insertion point ambiguous** — Is it after Phase 7 but before 11? During Phase 7? In Phase 11 context? Three docs give different impressions. | Agent misordering (plant validation skipped or misplaced) |
| D3 | rules.md vs phase_06_07.md | **Signal logging timing contradiction** — rules.md: "ALWAYS in Phase 7c". phase_06_07.md: "odeBuilder already does it with Logging=true". | Duplicate signal names breaking validation |

---

## IMPORTANT FINDINGS (13)

| ID | File | Issue | Workflow affected |
|----|------|-------|-------------------|
| I1 | `cleanupHierarchy.m` L113-123 | Algebraic output protection uses loose `contains()` — "Te" matches "Teout", "Te_calc", "Rte" | Multi-subsystem ODE |
| I2 | `internalizeSubsystemFeedback.m` L162 | Hardcoded port '/1' — fails if integrator has multiple outputs | Multi-subsystem ODE |
| I3 | `layoutSignalFlow.m` L58-61 | `validateHandles` result `r` never checked — continues with incomplete layout | Both |
| I4 | `blocksetBuilder.m` L156-180 | License fallback doesn't close empty model — next call fails ("already loaded") | Mixed-builder |
| I5 | `odeBuilder_cps.m` L130-154 | 'from_transition' IC mode: `modes(i).ic = struct()` loses original flag | CPS |
| I6 | `autoPlotValidation.m` L292-309 | `logsout.get(name)` returning Dataset with 0 elements → `elem.get(n)` crashes when n=0 | All (Stage E) |
| I7 | `validateReport.m` L117-136 | `hasFigure` computed but never added to issues — check 9 silently skipped | All (Stage F) |
| I8 | `compileLaTeX.m` L27-31 | No cross-platform PATH handling for MiKTeX on Windows | Stage F (Windows) |
| I9 | `composeModel.m` L251-258 | Solver connection uses string 'RConn1' in add_line — wrong port spec type for physical connections | Mixed-builder |
| I10 | `promoteInputConstants.m` L208 | `contains(nm, varName)` false positives — "V" matches "Vi", "Voltage" | Multi-subsystem ODE |
| I11 | `insertAlgebraicConstraints.m` L127-131 | No bounds checking on midpoint position — AC block can go off-canvas | Both |
| I12 | builders.md L52-66 | `normalizeUnsupported` → `addProgrammaticBlocks` struct conversion undocumented | Multi-subsystem ODE |
| I13 | phase_08_09.md L17 | `addProgrammaticBlocks` `.inputs` struct format incomplete (valid `.source` values?) | Both |

---

## MINOR FINDINGS (9)

| ID | Issue | Workflow |
|----|-------|----------|
| M1 | `verifyConnections.m` return value never checked by callers | Both |
| M2 | `generateArchitecture.m` — no idempotency check, creates duplicates if run twice | Mixed-builder |
| M3 | `annotateSubsystems.m` — regex `\b` fails with non-ASCII characters | Stage F |
| M4 | `getBlockInfo.m` — port label eval() extraction fails for multi-line MaskDisplay | Stage B |
| M5 | `findBlock.m` / `getBlockInfo.m` — no persistent cache, expensive on repeated calls | Stage B |
| M6 | `buildInterface.m` — empty conserving port array accepted without domain validation | Mixed-builder |
| M7 | No `phase_stateflow.md` or `phase_simevents.md` exist (stateflowBuilder/simeventsBuilder have no dedicated phase doc) | Mixed-builder |
| M8 | `normalizeUnsupported.m` — Category A sinh/cosh/tanh rewrites are optional quality improvement (odeBuilder handles them natively via Fcn blocks); no indication to LLM that skipping is OK | Multi-subsystem ODE |
| M9 | `validateCPSTransitions.m` — retrieves specs from base workspace via evalin, fragile if workspace cleared between build and validate | CPS |

---

## RETRACTED: "DEAD CODE" (from Revision 1)

The previous audit incorrectly labeled 8 files as "dead code" based on testing only the single-builder odeBuilder path. **All files serve documented workflow paths:**

| File | Previously labeled | Actual role |
|------|-------------------|-------------|
| `validateCPSTransitions.m` | "Never called" | CPS path: Stage E validation of energy conservation at transitions. Called via odeBuilder_cps verify specs. |
| `validateHandles.m` | "Only warnings" | Utility guard function for compose/ helpers. Guards against stale handles after model reloads. |
| `validateExtraction.m` | "Manual-only" | Stage A quality gate (Phase 3): detects LLM hallucination patterns in extracted equations. |
| `executePlan.m` (stateflow/simevents cases) | "Unreachable" | **Bug in validatePlan whitelist** (C6), not dead code. Dispatch functions at L697/L723 work correctly. |
| `normalizeUnsupported.m` (sinh/cosh/tanh) | "Parser doesn't support" | **Wrong.** odeBuilder DOES support sinh/cosh/tanh (L1145, creates Fcn blocks). normalizeUnsupported rewrites them to exp() combinations for CLEANER models. Documented as mandatory in phase_04_05.md. |
| `bundleIntoBuses.m` | "Unreferenced" | Called by composeModel.m (L328) when BusMode parameter != 'none'. Part of mixed-builder path. |
| `generateArchitecture.m` | "Unreferenced" | Mixed-builder Stage B4: System Composer architecture review before committing to build. Documented in design/system_plan_design.md. |
| `createXToSimProfile.m` | "Unreferenced" | Infrastructure for generateArchitecture (loads/creates stereotype XML). |

**Root cause of error:** Auditing "what gets called in tests" instead of "what the architecture documents as valid paths." The mixed-builder pipeline (phase_mixed.md) and CPS pipeline are fully designed and implemented but had not been exercised in the test campaign.

---

## TESTED vs UNTESTED WORKFLOWS

| Workflow | Tested? | Result |
|----------|---------|--------|
| Simple ODE (odeBuilder) | Yes (7/7 unit + integration) | All pass |
| Multi-subsystem ODE (createHierarchy path) | Yes (multiple papers) | Works, known bug C5/C7 |
| Pure Simscape (simscapeBuilder) | Yes (this session) | Bug C1 fixed, 5/5 physics tests pass |
| Mixed-builder (executePlan → composeModel) | Partially (test_multibuilder_robotarm.m builds components) | Full composition untested |
| CPS/Hybrid (odeBuilder_cps) | Yes (prior session) | Builds and simulates |
| CPS validation (validateCPSTransitions) | Not tested | — |

---

## PRIORITY FIX LIST

### Tier 1: Causes wrong results or crashes in active paths

1. **C5** — `addProgrammaticBlocks` Fcn/Mux struct mutation (both ODE + mixed paths)
2. **C6** — `executePlan` validatePlan whitelist missing stateflowBuilder/simeventsBuilder (mixed path)
3. **C2** — `simeventsBuilder` signal_outputs port enabling (mixed path)
4. **C10** — `buildRptStruct` division by zero (all paths, Stage F)
5. **C9** — `stitchCPSOutputs` unsafe eval() (CPS path)

### Tier 2: Would crash in less-common paths

6. **I4** — `blocksetBuilder` license fallback model cleanup
7. **I6** — `autoPlotValidation` empty Dataset guard
8. **I2** — `internalizeSubsystemFeedback` hardcoded port
9. **I9** — `composeModel` Solver connection port spec type
10. **I10** — `promoteInputConstants` loose contains() matching

### Tier 3: Documentation / consistency

11. **D1** — Complete SKILL.md file layout (add 8 missing compose/ files)
12. **D2** — Clarify Phase 7b position
13. **D3** — Reconcile signal logging guidance
14. **C11** — Choose one report generator, document which to use
15. **I13** — Complete addProgrammaticBlocks struct format docs
16. **M7** — Add phase_stateflow.md and phase_simevents.md

### Tier 4: Quality improvements

17. **I1/C8** — Replace loose `contains()` with exact matching (cleanupHierarchy)
18. **M2** — generateArchitecture idempotency check
19. Run full composition integration test (test_multibuilder_robotarm Phase 2+)

---

## ARCHITECTURAL OBSERVATIONS

1. **Two report generators** (fillReport + generateReport) with incompatible APIs — needs consolidation or clear guidance in SKILL.md
2. **SKILL.md file layout is a documentation debt** — 8 compose/ files implemented and referenced in phase docs but not listed in the skill's "File Layout" section. This creates a discoverability gap for the LLM.
3. **executePlan is 842 lines** and duplicates builder-call logic. It's the "System Plan Executor" (design/system_plan_design.md). Not dead code — it's the automated orchestrator for mixed-builder models. But its validatePlan function is out of sync with its buildComponent dispatcher (C6).
4. **No integration test exercises the full mixed-builder pipeline end-to-end.** test_multibuilder_robotarm builds all 6 component types but doesn't compose them into a single model (Phase 2 is truncated at "standalone validation").
5. **validateCPSTransitions retrieves specs from base workspace** — fragile design. Would be safer to store in model UserData (which odeBuilder_cps already does at L485).
