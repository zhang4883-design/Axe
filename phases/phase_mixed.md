# Mixed-Builder Pipeline: Multi-Builder Model Construction

**When to use:** The system has components that naturally map to different builders — e.g., the vehicle body uses odeBuilder (custom equations), the tire uses blocksetBuilder (built-in block), the engine uses lookupTableBuilder (torque map), and the drivetrain uses simscapeBuilder (physical network).

**Key difference from other pipelines:** No single builder owns the whole model. Each subsystem is built by the most appropriate builder, then a top-level composer wires them together.

**Execution order:** M1 -> M2 -> M3 -> M4 -> M5 -> M6

---

## Pipeline Comparison

| Single-Builder Path | Mixed-Builder Path | What changes |
|--------------------|--------------------|-------------|
| Phase 1-3: Extract all | **M1**: Extract all (same) | No change |
| Phase 4: Normalize all | **M2**: Classify + route each component | Per-component builder assignment |
| Phase 5: Translate to one format | **M3**: Normalize only ODE-targeted equations | Only equations going to odeBuilder are normalized |
| Phase 6-7: Build with one builder | **M4**: Build each component with its builder | Multiple builders in parallel |
| Phase 11: createHierarchy | **M5**: composeModel (top-level wiring) | Bottom-up composition, not hierarchy from flat |
| Phase 10/12: Validate + Package | **M6**: Same validation + package | No change |

---

## M1: Extract (same as Phase 1-3)

Read the source document. Extract all equations, parameter tables, block diagrams, data curves, and component descriptions. Produce the spec.

No changes from standard Phase 1-3. Read `phase_01_03.md`.

---

## M2: Classify and Route

**Input:** spec with extracted equations and component descriptions
**Output:** spec with `implementation_plan` — each component assigned to a builder

### M2a: Identify components

For each equation group or subsystem identified in the source, determine:
1. What physical component does it represent?
2. Is it a standard engineering component (tire, motor, battery, suspension, etc.)?
3. What is the source of truth — equations, data tables, or block diagrams?

### M2b: Classify each component

Apply this decision tree per component:

```text
Component identified
    |
    v
Is it empirical data (tables, curves, measured maps)?
    |-- yes --> lookupTableBuilder
    |
    no
    |
    v
Is it a physical network (bidirectional energy, circuit, mechanism)?
    |-- yes --> simscapeBuilder
    |
    no
    |
    v
Is it a standard engineering component with a validated Simscape/blockset block?
    |-- yes --> Does the user require exact equation reproduction?
    |              |-- yes --> odeBuilder
    |              |-- no  --> blocksetBuilder
    |
    no
    |
    v
Is the equation system ODE/algebraic with supported math?
    |-- yes --> odeBuilder
    |
    no
    |
    v
Does it need conditional logic (if/else, mode switching)?
    |-- yes --> MATLAB Function block or odeBuilder_cps
    |
    no
    |
    v
odeBuilder (default fallback)
```

### M2c: Present classification to user for confirmation

**This is an interactive checkpoint.** Present the proposed routing table:

```
=== Component Classification ===
| Component          | Builder           | Reason                                    |
|--------------------|-------------------|-------------------------------------------|
| Vehicle body       | odeBuilder        | Custom 3-DOF equations from paper         |
| Tire (front/rear)  | blocksetBuilder   | Pacejka model, VDynBlks has Magic Formula |
| Engine             | lookupTableBuilder| Torque map provided as data table         |
| Drivetrain         | simscapeBuilder   | Gear train, bidirectional torque flow      |
| Brake hydraulics   | simscapeBuilder   | Pressure-flow network                     |
| ABS controller     | odeBuilder_cps    | Mode switching logic                      |

Change any? (or confirm to proceed)
```

The user can override any assignment. Common overrides:
- "Use equations for the tire" → switch to odeBuilder
- "Use Simscape for everything" → switch all to simscapeBuilder
- "Keep it simple" → odeBuilder for all

### M2d: Record implementation decisions (traceability)

For each component, record:

```matlab
spec.components(i).implementation = struct( ...
    'builder', 'blocksetBuilder', ...           % which builder
    'reason', 'Pacejka Magic Formula tire, validated block available', ...
    'source_equations', {{'Fy = D*sin(C*atan(B*alpha - E*(B*alpha - atan(B*alpha))))'}}, ...
    'recognized_model', 'Pacejka Magic Formula', ...
    'parameter_mapping', struct('B','stiffness_factor', 'C','shape_factor', ...
                                'D','peak_value', 'E','curvature_factor'), ...
    'alternative', 'odeBuilder with MATLAB Function block', ...
    'confidence', 0.9);
```

---

## M3: Normalize (selective)

Only equations assigned to **odeBuilder** need Phase 4-5 normalization (first-order form, state naming, algebraic sorting, `normalizeUnsupported`).

Components assigned to other builders skip normalization:
- `blocksetBuilder` → needs parameter mapping only
- `lookupTableBuilder` → needs data extraction only
- `simscapeBuilder` → needs topology/netlist only (see `phase_simscape.md` S1-S2)
- MATLAB Function → needs the function code written

### M3a: Normalize ODE-targeted equations

Standard Phase 4-5 normalization for each odeBuilder component. Read `phase_04_05.md`.

### M3b: Prepare blockset component specs

For each blocksetBuilder component:
```matlab
blkSpec(i).name = 'FrontTire';
blkSpec(i).library = 'vdynblks/Tires/Magic Formula Tire';
blkSpec(i).parameters = struct('B',10.5, 'C',1.3, 'D',4500, 'E',-0.5);
blkSpec(i).inputs = {'slip_angle', 'normal_load', 'friction_coeff'};
blkSpec(i).outputs = {'Fy', 'Mz'};
```

### M3c: Prepare lookup table data

For each lookupTableBuilder component:
```matlab
ltSpec(i).name = 'EngineMap';
ltSpec(i).breakpoints = {rpm_vector, throttle_vector};
ltSpec(i).table_data = torque_matrix;
ltSpec(i).inputs = {'engine_rpm', 'throttle'};
ltSpec(i).outputs = {'engine_torque'};
```

### M3d: Prepare Simscape netlists

For each simscapeBuilder component, follow `phase_simscape.md` S1-S2 to produce the spec struct.

---

## M4: Build Each Component

Build each component independently using its assigned builder. Components are built as **standalone subsystem models** (not one flat model).

### M4a: Build order

Build in dependency order where possible. Independent components build in parallel.

```matlab
% Each builder produces a standalone model
[mdl_body, meta_body] = odeBuilder(bodyEqs, 'VehicleBody', 'Params', bodyParams, 'IC', bodyICs);
[mdl_tire, meta_tire] = blocksetBuilder(tireSpec, 'FrontTire');
[mdl_engine, meta_engine] = lookupTableBuilder(engineSpec, 'EngineMap');
[mdl_drivetrain, meta_drivetrain] = simscapeBuilder(driveSpec, 'Drivetrain');
```

### M4b: Verify each component in isolation

Each component model must simulate independently with constant inputs:
```matlab
set_param(mdl_i, 'StopTime', '1');
simOut = sim(mdl_i);  % should not error
% Check outputs are in expected range
```

### M4c: Define port contracts

Each component exposes:
- **Inputs:** named inports with expected signal names, units, and ranges
- **Outputs:** named outports with signal names, units, and ranges

Port contracts are the interface specification for composition:

```matlab
contract(i).name = 'VehicleBody';
contract(i).inputs = struct('name',{'Fx_tire','Fy_tire','Mz_tire'}, ...
    'unit',{'N','N','N*m'}, 'source',{'FrontTire','FrontTire','FrontTire'});
contract(i).outputs = struct('name',{'vx','vy','r','slip_angle'}, ...
    'unit',{'m/s','m/s','rad/s','rad'}, 'dest',{'FrontTire','FrontTire','FrontTire','FrontTire'});
```

---

## M5: Compose Top-Level Model

**This is NOT `createHierarchy`.** `createHierarchy` reorganizes a flat odeBuilder model into subsystems. Here we compose independently-built components into a new top-level model.

### M5a: Create top-level model

```matlab
topModel = 'full_vehicle';
new_system(topModel);
open_system(topModel);
```

### M5b: Copy each component as a subsystem

```matlab
% For each component model:
add_block('built-in/SubSystem', [topModel '/' compName]);
Simulink.BlockDiagram.copyContentsToSubSystem(mdl_i, [topModel '/' compName]);
```

### M5c: Wire subsystems together

Use port contracts to wire outputs to inputs:

```matlab
% For each connection in the contract:
add_line(topModel, [srcSubsys '/' srcPort], [dstSubsys '/' dstPort], 'autorouting', 'smart');
```

**Algebraic loop handling:** If subsystem A's output feeds B's input, and B's output feeds A's input in the same timestep, insert a unit delay or Algebraic Constraint block at the loop boundary. Use `insertAlgebraicConstraints` where applicable.

### M5d: Add cross-subsystem signals

Some signals needed for composition don't exist as outports yet. Add them:
- Inports replacing Constant blocks (cross-subsystem inputs)
- Outports for states needed by other subsystems
- Gain blocks for unit conversion between subsystems
- Mux/Demux for vector signals

### M5e: Add sources and sinks

Add top-level input sources (step, ramp, sine, from-workspace) and output sinks (scopes, ToWorkspace, outports) for the primary scenario.

### M5f: Write InitFcn

Combine all subsystem parameters into a single InitFcn:
```matlab
writeInitFcn(topModel, allParams, allICs, modelId);
```

### M5g: Layout

```matlab
layoutSignalFlow(topModel, subsystemChain, sourceBlocks);
```

---

## M6: Validate and Package (same as Phase 10 + 12)

Standard validation and packaging. Read `phase_10.md` and `phase_12.md`.

- Minimum 3 tests, at least 1 open-loop
- `evaluateTests` for scoring
- `autoPlotValidation` for signal plots
- `fillReport` for HTML report
- `writeValidationScript` for standalone reproducibility

**Additional for mixed-builder models:**
- Report must include the classification table (which builder for which component)
- Report must include per-component traceability (source equation → recognized model → implementation → parameter mapping)
- Report should show component isolation test results (from M4b)

---

## Gate Checklist: Mixed-Builder Model Complete

```
- [ ] All components classified and user confirmed (M2c)
- [ ] Implementation decisions recorded in spec (M2d)
- [ ] Each component built and verified in isolation (M4b)
- [ ] Port contracts defined for all inter-subsystem signals (M4c)
- [ ] Top-level model wired and simulates without error (M5)
- [ ] No unconnected ports (programmatic audit)
- [ ] InitFcn covers all parameters (standalone play-button works)
- [ ] At least 3 validation tests, 1 open-loop (M6)
- [ ] Classification table in report
- [ ] Per-component traceability in report
- [ ] run_validation.m reproduces all tests standalone
```

---

## When NOT to Use Mixed-Builder Pipeline

- **Single-domain ODE system** (one equation block, same builder everywhere) → use Simple or Full pipeline
- **Pure Simscape model** (entire system is a physical network) → use Simscape pipeline
- **Small model** (< 6 equations, one subsystem) → overkill, use Simple pipeline
- **Exact paper reproduction** where the paper presents all equations uniformly → use Full pipeline with odeBuilder

## When TO Use Mixed-Builder Pipeline

- **Full vehicle models** (body dynamics + tire blocks + engine maps + drivetrain)
- **Mechatronic systems** (controller equations + motor Simscape + mechanical linkage)
- **Power systems** (grid Simscape + custom generator equations + lookup-table loads)
- **Any system where components naturally span multiple modeling paradigms**
- **Large models (10+ subsystems)** where different fidelity levels coexist
- **Production models** that mix validated blocks with custom research components

---

## Composition Patterns

### Pattern 1: Signal-Flow Composition (most common)

Subsystems exchange Simulink signals (forces, velocities, angles, etc.):
```
odeBuilder subsystem ←→ blocksetBuilder subsystem ←→ lookupTableBuilder subsystem
     (via Inport/Outport signal connections)
```

All subsystems live in the same Simulink model, connected by signal lines. This is the default pattern for vehicle dynamics, robotics, aerospace.

### Pattern 2: Physical Network Composition

Some subsystems connect via Simscape conserving ports:
```
simscapeBuilder subsystem ←→ simscapeBuilder subsystem
     (via physical connection lines — across/through variables)
```

Simscape subsystems connect to signal-flow subsystems via **PS-Simulink** and **Simulink-PS** converters at the boundary.

### Pattern 3: Hybrid Composition

Mix of signal-flow and physical network:
```
odeBuilder (controller) → Simulink-PS → simscapeBuilder (plant) → PS-Simulink → odeBuilder (observer)
```

The boundary between signal-flow and physical-network domains requires explicit converter blocks.

---

## Role of createHierarchy in Mixed Pipeline

`createHierarchy` is used **within** a single odeBuilder component to organize its internal structure:

```
M4: odeBuilder builds flat "VehicleBody" model (12 states)
    → createHierarchy groups into: PositionDynamics, VelocityDynamics, AngularDynamics
    → This is INTERNAL to the VehicleBody subsystem
    → The composed top-level model sees "VehicleBody" as one subsystem
```

It is NOT used for top-level composition of heterogeneous subsystems. That's composeModel's job.
