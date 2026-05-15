# Design Doc: System-Level Planning for xToSimV2

**Status:** Implemented (core)  
**Date:** 2026-05-14 (design), 2026-05-15 (implementation)  
**Author:** Claude + fzhang

---

## 0. Implementation Status

| Feature | Status | File |
|---------|--------|------|
| Plan validation + execution | Done | `compose/executePlan.m` |
| Builder dispatch (all 5) | Done | `compose/executePlan.m` (local functions) |
| Interface extraction | Done | `util/buildOdeInterface.m`, `util/buildCpsInterface.m`, `builders/simscapeBuilder.m` |
| Cross-builder composition | Done | `compose/composeModel.m` |
| System Composer profile | Done | `xToSimV2_profile.xml`, `compose/createXToSimProfile.m` |
| Architecture generation | Done | `compose/generateArchitecture.m` |
| Architecture verification | Done | `compose/verifyArchitecture.m` |
| Auto-trigger threshold | Done | 4+ components, cross-domain wiring, 3+ builder types, or hierarchy |
| User review gate (interactive) | Deferred | LLM pauses in conversation; no code gate needed |
| `readArchitecture` (visual edit → plan) | Deferred | LLM edits plan struct directly on user feedback |
| Hierarchy from plan | Deferred | `createArchitectureSubsystem` call exists but untested |
| Validation strategy from plan | Deferred | `evaluateTests` exists; not yet wired into executePlan |

---

## 1. Problem Statement

xToSimV2 has five specialized builders (odeBuilder, odeBuilder_cps, lookupTableBuilder, blocksetBuilder, simscapeBuilder) but no structured way to:

1. **Decide which builder to use for each component** before building starts
2. **Present the architecture to the user** for review/override
3. **Wire components from different builders together** reliably

Current failure modes:
- LLM silently picks builder assignments at Phase 4, user discovers problems at Phase 8
- Cross-builder wiring (especially signal↔Simscape boundaries) eats 5-10 iterations
- Missing information (no parameter values, ambiguous topology) discovered mid-build forces backtracking
- User has no leverage to say "I want this component done differently" until after it's built wrong

---

## 2. Proposed Solution: System Plan

Insert an explicit **System Plan** phase between source extraction (Phases 1-3) and equation normalization (Phase 4-5). The plan is:

- A **structured document** the skill produces
- **Presented to the user** for review
- **Executable** — downstream phases read it and follow it literally
- **The single source of truth** for builder selection, component boundaries, and wiring

---

## 3. Pipeline — Before vs After

### Before (current)

```
User input → Extract (1-3) → LLM silently decides (4) → Build → Wire (fragile) → Validate
```

### After (proposed)

```
User input → Extract (1-3) → System Plan (new) → User approves → Build per plan → Compose per plan → Validate
                                    ↑                    |
                                    └── User modifies ───┘
```

---

## 4. System Plan Structure

```json
{
  "model_name": "EV_Powertrain",
  "description": "Permanent magnet motor with FOC drive and battery",
  "source": "paper.pdf (Sections 2-5)",

  "components": [
    {
      "id": "motor",
      "name": "PMSM_Motor",
      "builder": "odeBuilder",
      "reason": "6 coupled ODEs with sin/cos, native odeBuilder territory",
      "equations_ref": "Eq. 1-6 (Section 2)",
      "states": ["id", "iq", "wr", "theta_e"],
      "inputs": ["vd", "vq", "TL"],
      "outputs": ["id", "iq", "wr", "theta_e", "Te"],
      "parameters_ref": "Table 1"
    },
    {
      "id": "battery",
      "name": "BatteryPack",
      "builder": "simscapeBuilder",
      "reason": "Equivalent circuit with bidirectional energy flow, natural Simscape fit",
      "topology": {
        "domain": "electrical",
        "components": ["R_int", "OCV_source"],
        "sensors": ["V_terminal", "I_pack"]
      },
      "outputs": ["V_dc", "I_battery", "SOC"],
      "parameters_ref": "Table 2"
    },
    {
      "id": "inverter",
      "name": "Inverter_FOC",
      "builder": "programmatic",
      "type": "MATLABFunction",
      "reason": "Conditional logic (sector switching, deadtime compensation) — structural MATLAB Function reason",
      "inputs": ["theta_e", "iq_ref", "id_ref", "V_dc"],
      "outputs": ["vd", "vq"]
    },
    {
      "id": "efficiency_map",
      "name": "MotorEfficiency",
      "builder": "lookupTableBuilder",
      "reason": "2D empirical data from Fig. 7, no analytic expression",
      "dimensions": "2D",
      "breakpoints": ["speed_rpm", "torque_Nm"],
      "output": "efficiency",
      "data_source": "Fig. 7 (digitized)"
    },
    {
      "id": "speed_ctrl",
      "name": "SpeedController",
      "builder": "programmatic",
      "type": "PI",
      "reason": "Paper specifies PI with anti-windup (Section 4.2)",
      "inputs": ["wr_ref", "wr"],
      "outputs": ["iq_ref"],
      "parameters_ref": "Table 3 (Kp=2.5, Ki=50)"
    }
  ],

  "connections": [
    {"from": "battery/V_dc",      "to": "inverter/V_dc",      "boundary": "physical_to_signal"},
    {"from": "inverter/vd",       "to": "motor/vd",           "boundary": "signal"},
    {"from": "inverter/vq",       "to": "motor/vq",           "boundary": "signal"},
    {"from": "motor/wr",          "to": "speed_ctrl/wr",      "boundary": "signal"},
    {"from": "motor/wr",          "to": "efficiency_map/speed_rpm", "boundary": "signal"},
    {"from": "motor/Te",          "to": "efficiency_map/torque_Nm", "boundary": "signal"},
    {"from": "speed_ctrl/iq_ref", "to": "inverter/iq_ref",    "boundary": "signal"},
    {"from": "motor/I_total",     "to": "battery/I_load",     "boundary": "signal_to_physical"}
  ],

  "boundary_converters": [
    {
      "connection": "battery/V_dc → inverter/V_dc",
      "type": "PS-Simulink Converter",
      "note": "Simscape electrical → signal domain"
    },
    {
      "connection": "motor/I_total → battery/I_load",
      "type": "Simulink-PS Converter",
      "note": "Signal → Simscape controlled current source"
    }
  ],

  "hierarchy": {
    "style": "paper_block_diagram",
    "reference": "Fig. 1",
    "subsystems": [
      {"name": "Electrical", "contains": ["battery", "inverter"]},
      {"name": "Motor", "contains": ["motor"]},
      {"name": "Control", "contains": ["speed_ctrl"]},
      {"name": "Monitoring", "contains": ["efficiency_map"]}
    ]
  },

  "validation_strategy": {
    "tests": [
      {
        "name": "Step speed response",
        "scenario": "wr_ref step 0→100 rad/s at t=0.5s, TL=0",
        "expected": "Rise time < 0.2s, no overshoot > 5%",
        "reference": "Fig. 9"
      },
      {
        "name": "Load rejection",
        "scenario": "TL step 5 Nm at t=2s, wr_ref=100",
        "expected": "Speed recovery < 0.5s",
        "reference": "Fig. 10"
      }
    ],
    "subsystem_tests": [
      {
        "component": "motor",
        "test": "Open-loop: apply vd=0, vq=100V step, TL=0",
        "expected": "wr ramps up, iq settles"
      }
    ]
  },

  "missing_info": [
    {
      "item": "Battery internal resistance",
      "context": "Not in Table 2, only rated capacity given",
      "proposal": "Assume R_int = 0.01 Ohm (typical for 48V pack)",
      "action": "ask_user"
    },
    {
      "item": "Efficiency map data points",
      "context": "Fig. 7 is low resolution, only ~20 points visible",
      "proposal": "Digitize visible points, interpolate 2D grid",
      "action": "proceed_with_assumption"
    }
  ],

  "pipeline_decisions": {
    "variant": "full",
    "incremental_validation": true,
    "controller_strategy": "replicate",
    "execution_order": ["motor", "battery", "efficiency_map", "inverter", "speed_ctrl"]
  }
}
```

---

## 5. User Interaction at System Plan

### Presentation format (what user sees)

```
=== System Architecture Plan: EV_Powertrain ===

Components (5):
  1. PMSM_Motor         → odeBuilder       (6 ODEs, Eq 1-6)
  2. BatteryPack        → simscapeBuilder  (equivalent circuit, Table 2)
  3. Inverter_FOC       → MATLAB Function  (sector switching, conditional)
  4. MotorEfficiency    → lookupTable 2D   (Fig. 7 digitized)
  5. SpeedController    → programmatic PI  (Kp=2.5, Ki=50)

Signal Flow:
  Battery ──V_dc──> Inverter ──[vd,vq]──> Motor ──wr──> SpeedCtrl
                         ↑                    |              |
                         └────iq_ref──────────┘←─────────────┘
                                              |
                                         Motor ──[wr,Te]──> EfficiencyMap

Boundary conversions: 2 (Battery↔signal domain)

Missing info (need your input):
  ? Battery internal resistance — assume 0.01 Ohm?

Validation: 2 system tests (Fig 9, 10) + 1 subsystem test

───────────────────────────────────────────────
Approve? Or tell me what to change.
  Examples:
  - "Use odeBuilder for battery, I want to see the OCV equation"
  - "Skip efficiency map, not needed"
  - "Add a torque limiter after the controller"
  - "Looks good, go"
```

### What the user can change

| User says | Skill does |
|-----------|-----------|
| "Use odeBuilder for battery" | Change builder assignment, re-derive connections |
| "Skip component X" | Remove from plan, rewire around it |
| "Add a component" | Add to plan with LLM-selected builder, re-present |
| "Change this connection" | Update wiring, check boundary types |
| "Assume 0.01 Ohm" | Move from missing_info to parameters, proceed |
| "Looks good" / "Go" | Lock plan, begin execution |
| "Make it simpler" | Collapse components, reduce scope |

### Iteration protocol

- Skill presents plan
- User modifies (0 or more times)
- User approves
- Plan is **locked** — written to `spec.system_plan` in the spec JSON
- All downstream phases read from this locked plan, never re-decide

---

## 6. Execution After Plan Approval

### Build order (from plan)

The plan's `execution_order` determines build sequence:

```
for each component in plan.execution_order:
    switch component.builder:
        case 'odeBuilder':
            [c, m, cellEq] = odeBuilder(eqStr, mdl, ...)
            results(id).c = c; results(id).m = m;
        case 'simscapeBuilder':
            [mdl, meta] = simscapeBuilder(spec, modelName, ...)
            results(id).meta = meta;
        case 'lookupTableBuilder':
            [blkPath, meta] = lookupTableBuilder(spec, mdl, ...)
            results(id).meta = meta;
        case 'blocksetBuilder':
            [blkPath, meta] = blocksetBuilder(spec, mdl, ...)
            results(id).meta = meta;
        case 'programmatic':
            % deferred to Phase 8 (addProgrammaticBlocks)
            results(id).deferred = true;
    end
end
```

### Composition (from plan)

After all non-deferred components are built:

```matlab
composeModels(mdl, results, plan.connections, plan.boundary_converters)
```

This function:
1. Reads `plan.connections` — exact `{from, to}` port pairs
2. For `boundary: "signal"` → direct `add_line`
3. For `boundary: "physical_to_signal"` → insert PS-Simulink Converter, then `add_line`
4. For `boundary: "signal_to_physical"` → insert Simulink-PS Converter, then `add_line`
5. Returns success/failure report for each connection

### Then existing phases continue

- Phase 8: `addProgrammaticBlocks` for deferred components (controllers, MFcn)
- Phase 10: Validation per `plan.validation_strategy`
- Phase 11: `createHierarchy` per `plan.hierarchy`
- Phase 12: Report + package

---

## 7. How This Handles Different User Inputs

| User input | System Plan behavior |
|------------|---------------------|
| Research paper (PDF) | Extract → propose architecture from paper's block diagram |
| System description ("build a DC motor") | Derive → propose standard architecture |
| Partial spec ("motor with FOC, use Simscape for battery") | Honor user's builder choices, fill gaps |
| Existing model + "add X" | Analyze model → plan only the addition + rewiring |
| "Build exactly what the paper shows" | Replicate paper's block diagram 1:1 |
| "Build this but production-quality" | Use blockset/Simscape where available, odeBuilder as fallback |

### Two modes for builder selection:

1. **Reproduction mode** (default for papers): Use odeBuilder for everything the paper derives. Matches paper exactly.
2. **Production mode** (user requests): Use blockset/Simscape where better implementations exist. Inform user of deviations.

The system plan makes this explicit — user sees "odeBuilder" vs "blocksetBuilder" and can override.

---

## 8. `composeModels` Function Spec

```matlab
function report = composeModels(mdl, components, connections, converters)
%COMPOSEMODELS Wire builder outputs together per system plan.
%
%   Inputs:
%     mdl         — model name (already has built components)
%     components  — struct array with fields:
%         .id         — component identifier (matches plan)
%         .builder    — which builder was used
%         .meta       — builder output metadata (has .input_ports, .output_ports)
%         .block_path — root block path in model (or subsystem path)
%     connections — struct array with fields:
%         .from       — 'component_id/port_name'
%         .to         — 'component_id/port_name'
%         .boundary   — 'signal', 'physical_to_signal', 'signal_to_physical'
%     converters  — struct array (from plan.boundary_converters)
%
%   Algorithm:
%     1. Resolve port names to actual Simulink port handles
%        (using meta.input_ports/output_ports from each builder)
%     2. For signal→signal: add_line(parent, src, dst)
%     3. For physical↔signal: insert converter block, wire both sides
%     4. Verify each connection succeeded (get line handle, check ~= -1)
%
%   Outputs:
%     report.connected — cell array of successful connections
%     report.failed    — cell array of {connection, error_message}
%     report.converters_added — paths to auto-inserted converter blocks
```

### Port resolution logic

Each builder returns `meta` with port info:
- `odeBuilder`: `c.nodeList` maps variable names → block handles
- `lookupTableBuilder`: `meta.input_ports[i].name`, `meta.output_ports[i].name`
- `blocksetBuilder`: same port struct
- `simscapeBuilder`: `meta.sensors[i].output` (signal-domain outputs), `meta.sources[i].input` (signal-domain inputs)

`composeModels` uses a **port registry** built from all component metas:
```matlab
registry('motor/wr') → {handle: 42, port_idx: 3, type: 'signal_output'}
registry('battery/V_dc') → {handle: 87, port_idx: 1, type: 'physical_output', sensor: 'V_terminal'}
```

Then connection is just: `add_line(parent, registry(from).handle, registry(to).handle)`

---

## 9. What This Does NOT Change

- **odeBuilder itself** — still the core for ODE systems
- **createHierarchy** — still groups odeBuilder-internal blocks into subsystems
- **addProgrammaticBlocks** — still handles Phase 8 controllers
- **Phase 10 validation** — still runs tests
- **Phase 12 reporting** — still generates deliverables
- **Autonomous mode** — still available ("just build it"), but plan is still produced (just not paused for review unless missing_info)

---

## 10. Open Questions

### Q1: Where does the plan live in the spec JSON?

Option A: Top-level `spec.system_plan` (simple, one place)  
Option B: Distributed — builder assignments in `spec.components`, connections in `spec.connections` (more structured but spread out)

**Leaning:** Option A. One field, one object, easy to read/write/lock.

### Q2: Does `composeModels` live in `compose/` or become a new top-level function?

It orchestrates across builders, which makes it higher-level than `createHierarchy`. Maybe `orchestrate/composeModels.m`?

**Leaning:** Keep it in `compose/`. It's composition logic, just at a different granularity.

### Q3: How to handle Simscape subsystems within signal-flow models?

Option A: Simscape components become Referenced Subsystems (separate .slx)  
Option B: Simscape components are inline subsystems with converter blocks at boundaries  
Option C: Simscape gets its own model, composed via Model Reference

**Leaning:** Option B for simple cases (few physical components), Option C for complex ones (full thermal/hydraulic network).

### Q4: What if a builder fails mid-plan?

The plan says "battery → simscapeBuilder" but Simscape isn't licensed. Options:
- `composeModels` sees `meta.fallback = true` and re-routes to odeBuilder automatically
- Or: present updated plan to user: "Simscape unavailable, switching battery to odeBuilder — OK?"

**Leaning:** In interactive mode, ask. In autonomous mode, auto-fallback (builders already return fallback metadata).

### Q5: How much of the existing phase structure survives?

Current phases 1-12 are deeply embedded in the skill. Options:
- Keep phases 1-12, insert System Plan between 3 and 4
- Restructure into: Extract → Plan → Build → Compose → Validate → Package (6 stages)

**Leaning:** Keep phases 1-12 for now. Insert Plan as Phase 3.5 or rename Phase 4 to "System Plan + Normalize." Minimizes disruption to existing phase files that work.

---

## 11. Implementation Order

If we proceed:

1. **Design `composeModels.m`** — the mechanical wiring function (test with 2-component examples)
2. **Define system plan JSON schema** — formalize the structure above
3. **Build the plan-presentation logic** — format plan as readable text for user
4. **Modify Phase 4** — split into "generate plan" + "user review" + "lock plan"
5. **Wire `composeModels` into Phase 7** — after builders run, before hierarchy
6. **Test on existing campaign papers** — verify no regression on papers that already work

---

## 12. Success Criteria

- User sees architecture before any building starts
- User can override builder selection per component
- Cross-builder wiring succeeds in 1 attempt (no iteration)
- Simscape↔signal boundaries handled automatically
- Missing info identified before build, not during
- Existing single-builder papers (odeBuilder only) still work unchanged
- No increase in total execution time for simple models

---

## 13. Local RAG: Live Block Discovery via Domain Probing

**Contributor:** fzhang  
**Concept:** Instead of the LLM memorizing Simscape port layouts from training data (which is fragile, version-dependent, and incomplete), `getBlockInfo` acts as a **Local RAG** — Retrieval-Augmented Generation against the live MATLAB installation.

### The Problem

Simscape has hundreds of library blocks across 5+ physical domains. Each block has LConn/RConn ports whose domain (electrical, translational, rotational, thermal, hydraulic, or physical_signal) cannot be inferred from the port ID alone. Multi-domain blocks like the Translational EMC have ports in *different* domains on the *same side*. Controlled sources have a Physical Signal input that looks like a conserving port. The LLM would need to memorize all of these — and still fail on new or updated blocks.

### The Solution: Domain Probing

`getBlockInfo` instantiates any block in a temp model and probes each physical port by trial connection:

```matlab
info = getBlockInfo('fl_lib/Electrical/Electrical Elements/Translational Electromechanical Converter');
% Result:
%   LConn1  domain: electrical
%   LConn2  domain: translational
%   RConn1  domain: electrical
%   RConn2  domain: translational
```

**How it works:**
1. **Retrieval** — Add the unknown block + one reference per domain (Electrical Ref, Mech Trans Ref, Mech Rot Ref, Thermal Ref, Hydraulic Ref) + a PS-Simulink Converter
2. **Probe** — `add_line(mdl, 'blk/LConn1', 'ref_electrical/LConn1')` — if it succeeds, the port is electrical. If it throws, try next domain.
3. **Augment** — Return structured `info.physicalPorts` array with `{id, side, index, domain}` for each port
4. **Generate** — LLM writes correct `.ports` struct based on authoritative ground truth

### Why This is RAG

| RAG concept | Traditional (documents) | Local RAG (Simscape) |
|-------------|------------------------|---------------------|
| Knowledge base | Vector database of text chunks | Installed MATLAB/Simscape libraries |
| Query | Embedding similarity search | `add_line` + catch (domain enforcement) |
| Retrieval | Top-k relevant chunks | Port domain classification |
| Augmentation | Inject chunks into prompt | Structured `info.physicalPorts` in LLM context |
| Generation | LLM answers from retrieved context | LLM writes `.ports` from discovered domains |
| Authoritative? | Depends on corpus quality | **Yes** — Simscape itself enforces domain rules |

### Key Properties

- **Version-proof**: Works with any MATLAB release (block port layouts change between versions)
- **License-aware**: If a domain library isn't installed, that reference isn't added — won't false-match
- **Zero maintenance**: No static lookup tables to update when Simscape adds new blocks
- **Covers ALL blocks**: Works for fl_lib, ee_lib, sh_lib, sm_lib, simscape, any custom library
- **Physical Signal detection**: Probes PS-Simulink Converter to distinguish PS ports from conserving
- **Fast**: ~0.5s per block (one temp model, N trial connections)

### Integration with simscapeBuilder

When the LLM encounters an unfamiliar block:

```matlab
% Step 1: Discover ports via localRAG
info = getBlockInfo('fl_lib/Hydraulic/Hydraulic Elements/Variable Orifice');
% → LConn1: hydraulic, RConn1: hydraulic, RConn2: physical_signal

% Step 2: Write correct spec using discovered info
spec.components(k).ports = struct('LConn1','hyd_high', 'RConn1','hyd_low', 'RConn2','ctrl_signal');

% Step 3: simscapeBuilder wires correctly on first attempt
```

No hallucination, no memorization, no iteration — just query the live system.

### Validated Examples

| Block | Ports discovered | Correct? |
|-------|-----------------|----------|
| Translational EMC | LConn1=elec, LConn2=trans, RConn1=elec, RConn2=trans | ✓ |
| Controlled Voltage Source | LConn1=elec, RConn1=**physical_signal**, RConn2=elec | ✓ |
| Ideal Translational Motion Sensor | LConn1=trans, RConn1=trans, RConn2=**PS**, RConn3=**PS** | ✓ |
| Rotational EMC | LConn1=elec, LConn2=rot, RConn1=elec, RConn2=rot | ✓ |
| Conductive Heat Transfer | LConn1=thermal, RConn1=thermal | ✓ |

All discovered correctly on first probe, zero manual knowledge required.
