# Builders Reference

MATLAB APIs that turn specs into Simulink models. Each builder handles a different class of system:

| Builder | System type | Output |
|---------|------------|--------|
| `odeBuilder` | Continuous ODEs, algebraic equations, events/resets, single-mode dynamics | Flat Simulink model with auto-wired blocks |
| `odeBuilder_cps` | Hybrid/CPS systems with distinct operating modes and discrete transitions | Stateflow chart with Simulink-based states |
| `lookupTableBuilder` | Empirical data, engine maps, tire curves, efficiency maps | 1-D/2-D/n-D Lookup Table blocks |
| `blocksetBuilder` | Standard engineering components (tires, batteries, motors, etc.) | Validated built-in domain blocks (Simscape, VDX, Aero, etc.) |
| `simscapeBuilder` | Physical networks (circuits, mechanisms, thermal, hydraulic) | Simscape model with bidirectional energy ports |

---

## odeBuilder — Flat Model Builder

### Function Signature

```matlab
[c, m, cellEq] = odeBuilder(eqStr, modelName)
[c, m, cellEq] = odeBuilder(eqStr, modelName, 'Params', params, 'IC', ic, ...)
```

### Inputs
| Parameter | Type | Description |
|-----------|------|-------------|
| `eqStr` | char array | Equations separated by double quotes |
| `modelName` | char array | Name for the Simulink model |
| `'Params'` | struct (optional) | Parameter name-value pairs (auto-assigns to workspace, sets Constants) |
| `'IC'` | struct (optional) | Initial conditions keyed by state name |
| `'Logging'` | logical (optional) | Enable signal logging (default: true) |
| `'Arrange'` | logical (optional) | Auto-arrange layout (default: true) |

### Outputs
| Output | Description |
|--------|-------------|
| `c` | Computational graph object |
| `m` | Model metadata (varNode map, block info) |
| `cellEq` | Cell array of individual equation strings |

### What odeBuilder handles internally (no post-build fixes needed)
- Constant block values set to workspace variable names (not '1')
- Unary-minus decomposition (uses 0, not 1, for placeholder)
- pow blocks replaced with Product(u*u) for integer powers
- Algebraic outputs wired to ODE consumers
- Integrator ICs set from the IC struct
- Event/reset logic (zero-crossing + integrator reset)
- Layout arrangement (when Arrange=true)

---

## Equation String Format

All equations are wrapped in double quotes and concatenated into a single char array:

```matlab
str = '"equation1" "equation2" "equation3"';
```

### CRITICAL: Use Single Backslash for LaTeX Commands

odeBuilder uses **LaTeX notation** for derivatives and symbols. In MATLAB char arrays, use **single backslash** `\dot{x}`, NOT double backslash `\\dot{x}`.

| Correct | Wrong | What happens |
|---------|-------|-------------|
| `'\dot{x} = -a*x'` | `'\\dot{x} = -a*x'` | Double backslash creates an **Outport** for the derivative instead of an **Integrator** with feedback. The model will not have closed-loop state dynamics. |

### Supported LaTeX Notation

| Notation | Meaning | Example |
|----------|---------|---------|
| `\dot{x}` | dx/dt (creates Integrator) | `"\dot{x} = -a*x + u"` |
| `\ddot{x}` | d^2x/dt^2 (creates 2 Integrators) | `"\ddot{x} = -k*x"` |
| `\sin(x)`, `\cos(x)`, `\tan(x)` | Trigonometric functions | `"\dot{x} = \sin(\theta)"` |
| `\exp(x)` | Exponential | `"y = \exp(-a*t)"` |
| `\log(x)` | Natural logarithm | `"y = \log(x)"` |
| `\abs(x)` | Absolute value | `"y = \abs(x)"` |
| `\theta`, `\omega`, `\tau`, `\psi` etc. | Greek letter variable names | `"\dot{\omega} = \tau/I"` |
| `t` | Time (independent variable) | `"\dot{x} = \sin(t)"` |
| `+`, `-`, `*`, `/`, `^` | Standard arithmetic | `"\dot{x} = -k*x^2"` |

**Unsupported functions:** `sqrt`, `atan2`, `sign`, `max`, `min`, `tanh`, `sinh`, `cosh`, `mod`, `floor`, `ceil` — handle during Phase 4 normalization:
- **If an algebraic equivalent exists**: `sqrt(x)` → `(x)^(0.5)`, `sinh(x)` → `(\exp(x)-\exp(-x))/2`
- **If no equivalent exists**: extract as named variable, replace with Simulink Fcn block in Phase 8

### Equation Types

| Type | Syntax | odeBuilder generates | Example |
|------|--------|---------------------|---------|
| **ODE** | `"\dot{x} = f(x,u)"` | Integrator + computational graph + auto-wired feedback | `"\dot{x} = -2*x + b*u"` |
| **Output** | `"y = g(x)"` (y on LHS only) | Outport block + computational graph | `"y = x1 + x2"` |
| **Algebraic** | `"y = f(y, ...)"` (y on both sides) | Algebraic Constraint block | `"y = 0.5*y + 3"` |
| **Event** | `"x >= 0"` | Compare To Zero + zero-crossing detection | `"x >= 0"` |
| **Reset** | `"v = -0.8*v, x = 0"` | Integrator reset via state port + Gain + IC block | `"v = -0.8*v, x = 0"` |

### Verified Examples

```matlab
% Spring-mass-damper
odeBuilder('"\dot{x} = v" "\dot{v} = (-k*x - c*v)/m"', 'smd', ...
    'Params', struct('k',10,'c',2,'m',1), 'IC', struct('x',1,'v',0));

% Lorenz attractor
odeBuilder('"\dot{x} = sigma*(y-x)" "\dot{y} = x*(rho-z)-y" "\dot{z} = x*y-beta*z"', ...
    'lorenz', 'Params', struct('sigma',10,'rho',28,'beta',8/3), ...
    'IC', struct('x',1,'y',1,'z',1));

% Bouncing ball (events + resets)
odeBuilder('"\dot{v} = -9.81" "\dot{h} = v" "h >= 0" "v = -0.8*v, h = 0"', ...
    'bouncing_ball', 'IC', struct('h',10,'v',0));

% Algebraic output
odeBuilder('"\dot{x} = -a*x" "y = b*x"', 'alg_test', ...
    'Params', struct('a',1,'b',2), 'IC', struct('x',5));
```

---

## Variable Naming Rules

### Avoid MATLAB built-in function names

| Collision | Fix |
|-----------|-----|
| `cd` | Rename to `cda`, `Cd`, or `c_d` |
| `mean` | Rename to `mu` or `avg` |
| `length` | Rename to `len` or `L` |
| `i`, `j` | Use `ii`, `jj` or descriptive names |

**Check before building:** `which('varname')` — if it returns a path, the name is taken.

### Variable names in equation strings

- Use short, simple names: `V`, `x1`, `Ft`, `omega`
- LaTeX Greek: `\theta`, `\omega`, `\psi` etc. are valid variable names
- Avoid multi-word underscored names (`motor_speed`) — may cause parsing issues
- The same variable name in multiple equations tells odeBuilder to auto-wire them

---

## odeBuilder_cps — CPS/Hybrid Model Builder

`odeBuilder_cps` builds Stateflow charts with Simulink-based states for cyber-physical / hybrid systems. Each operating mode gets its own SimulinkBasedState whose internal dynamics are built by `odeBuilder`. Transitions with guards and reset actions connect the modes.

### Function Signature

```matlab
[modelName, chartObj] = odeBuilder_cps(modes, transitions, params, outputs, modelName, opts)
```

### Inputs

| Parameter | Type | Description |
|-----------|------|-------------|
| `modes` | struct array | One entry per operating mode (see below) |
| `transitions` | struct array | One entry per transition (see below) |
| `params` | struct | Parameter name-value pairs (assigned to base workspace) |
| `outputs` | cell array of strings | State names to log as chart outputs |
| `modelName` | string | Name for the Simulink model |
| `opts` | struct (optional) | Options: `solver` (default `'ode45'`), `stopTime` (default `'10'`), `maxStep` (default `'auto'`), `chartName` (default = modelName), `inputs` (cell array of variable names) |

### Outputs

| Output | Description |
|--------|-------------|
| `modelName` | string, model name (same as input) |
| `chartObj` | Stateflow.Chart object handle |

### Mode Struct

| Field | Type | Description |
|-------|------|-------------|
| `.name` | string | Mode name (e.g., `'FreeFall'`, `'Slipping'`) — must be valid MATLAB identifier |
| `.equations` | string | odeBuilder equation string for this mode's dynamics. Empty `''` = no dynamics (static mode). |
| `.ic` | struct | Initial conditions keyed by state name, e.g., `struct('v', 0, 'y', 10)` |

### Transition Struct

| Field | Type | Description |
|-------|------|-------------|
| `.source` | string | Source mode name. Empty `''` = default transition (initial mode) |
| `.destination` | string | Destination mode name |
| `.guard` | string | Stateflow guard expression (without `[]`). Uses `ModeName.varName` for remote state access |
| `.action` | string | Stateflow action expression (without `{}`). Can set states via `ModeName.varName = expr` |

### opts.inputs — Chart-Level Input Signals

By default, `odeBuilder_cps` treats all variables that aren't states or outputs as **chart parameters**. When a variable should be a **time-varying input signal**, list it in `opts.inputs`:

```matlab
opts.inputs = {'F', 'Te'};
[modelName, chartObj] = odeBuilder_cps(modes, transitions, params, outputs, 'my_model', opts);
```

**After build**, wire external signal sources to the chart's input ports:
```matlab
F_ts = timeseries([0; 0; 1300; 1300], [0; 1; 6; 15]);
assignin('base', 'F_ts', F_ts);
add_block('simulink/Sources/From Workspace', [mdl '/F_input'], ...
    'VariableName', 'F_ts', 'SampleTime', '0', 'Interpolate', 'on');
add_line(mdl, 'F_input/1', 'chartName/1', 'autorouting', 'smart');
```

### CPS Topology Classification

Two fundamental patterns exist. The LLM must identify which one applies:

| Aspect | Shared-state | Disjoint-state |
|--------|-------------|----------------|
| State vector | Same across all modes | Different per mode |
| Example | PLL (3 modes, same [vi,vp1,vp,φv,φref]) | Pole vaulter (Run_up:[px,py,vx,vy], Take_off:[r,θ,...]) |
| Outputs | Plot any state directly (always meaningful) | Stale after mode exit; need common-frame transform |
| Transition action | Simple reset (φ = φ-1) | Coordinate transform (Cartesian→polar) |
| Validation | Check non-reset states are continuous | Check physical invariants (energy conservation) |

**Disjoint-state pitfalls:**
- Logged outputs hold stale values after mode exit (flat line)
- Must stitch signals in a common coordinate frame for plotting
- Transition actions are effectively inverse kinematics — silent bugs if wrong

### Local Variable Detection in Transition Actions

The builder auto-classifies symbols in transition guards/actions:
- **Parameters:** symbols that exist in the `params` struct → `Scope = 'Parameter'`
- **Locals:** symbols that appear on the LHS of `var = expr` in actions AND are NOT in params → `Scope = 'Local'`
- **State accessors:** `ModeName.state` patterns → already handled by Stateflow

Example: `'L = Take_off.r + Pole; Fly.xf = L*cos(th)'` → `L` is Local (temporary), `Pole` is Parameter.

### CSA Initialization (Critical)

Stateflow has **two** IC mechanisms for ContinuousStateAttributes states:
1. Integrator IC block value (set by odeBuilder)
2. Chart-level `Stateflow.Data` `Props.InitialValue`

The builder now sets **both** from `modes(i).ic`. It also clears `slprj/` cache before build to prevent stale IC contamination from previously loaded models with the same name.

### Disjoint-State Post-Simulation Workflow

For `opts.state_topology = 'disjoint'`, outputs are stitched after simulation:

```matlab
% After simulation:
cps_derived = evalin('base', 'cps_derived_outputs');
stitched = stitchCPSOutputs(cps_derived, params);
plot(stitched.x_pos.Time, stitched.x_pos.Data);

% Transition verification (energy/continuity checks):
% Requires mode_id_log in workspace (inferred from state activity)
results = validateCPSTransitions(mdl, simOut);
```

**Why post-simulation?** SimulinkBasedStates do not support `entry`/`during` actions, so `mode_id` cannot be reliably output from within the chart. Mode identity is inferred from which states are actively changing.

### Internal Phases

`odeBuilder_cps` runs these phases internally:

- **Phase 0a** — Validate `from_transition` modes (not initial, has incoming action)
- **Phase 0b** — Validate guard directions (warn if guard true at source mode ICs)
1. **Build per-mode dynamics** — calls `odeBuilder` for each mode with non-empty equations
2. **Create Simulink model and Stateflow chart** — clears `slprj` cache, `ChartUpdate = 'CONTINUOUS'`, `ActionLanguage = 'MATLAB'`
3. **Declare chart-level output data** — one `Stateflow.Data` with `Scope = 'Output'` per output name
3b. **Declare chart-level parameters and locals** — auto-detects symbols; classifies as Parameter (known value) or Local (action temporary)
4. **Create SimulinkBasedStates and copy dynamics** — sets `ContinuousStateAttributes` + `Props.InitialValue` on integrators; handles `from_transition` modes (CSA with IC=0)
5. **Add transitions** — creates `Stateflow.Transition` with guards and actions, auto-positions
6. **Add logging** — `ToWorkspace` blocks for each chart output
6b. **Disjoint-state metadata** — stores `cps_derived_outputs` in workspace (if `state_topology='disjoint'`)
7. **Configure solver, InitFcn, save** — solver/stopTime, `ReturnWorkspaceOutputs = 'off'`, stores verify specs

### Stateflow API Details

| API | Purpose |
|-----|---------|
| `Stateflow.SimulinkBasedState(chart)` | Create a Simulink-based state inside a chart |
| `set_param(integrator, 'ContinuousStateAttributes', '''varName''')` | Enable remote access as `ModeName.varName` |
| `Stateflow.Transition(chart)` | Create a transition |
| `t.LabelString` | Set label: `'[guard]{action}'` |
| `t.SourceOClock`, `t.DestinationOClock` | Position (0=top, 3=right, 6=bottom, 9=left) |
| `Stateflow.Data(chart)` | Create chart-level data |
| `chart.ChartUpdate = 'CONTINUOUS'` | Enable continuous-time dynamics |
| `chart.ActionLanguage = 'MATLAB'` | Use MATLAB (not C) action language |

### Zeno Avoidance Pattern

For systems with potentially infinite events (bouncing ball → rest):

1. **Active mode** — has full dynamics
2. **Terminal mode** — no dynamics (empty equations), acts as a sink
3. **Self-transition** with energy threshold: `[abs(ModeName.v) >= threshold]`
4. **Exit transition** with opposite condition: `[abs(ModeName.v) < threshold]`

### Example: Bouncing Ball

```matlab
modes(1).name = 'FreeFall';
modes(1).equations = '"\dot{v} = -g" "\dot{y} = v"';
modes(1).ic = struct('v', 0, 'y', 10);

modes(2).name = 'Rest';
modes(2).equations = '';
modes(2).ic = struct();

transitions(1) = struct('source','', 'destination','FreeFall', 'guard','', 'action','');
transitions(2) = struct('source','FreeFall', 'destination','FreeFall', ...
    'guard','FreeFall.y <= 0 && abs(FreeFall.v) >= 0.5', ...
    'action','FreeFall.v = -0.8 * FreeFall.v; FreeFall.y = abs(FreeFall.y);');
transitions(3) = struct('source','FreeFall', 'destination','Rest', ...
    'guard','FreeFall.y <= 0 && abs(FreeFall.v) < 0.5', 'action','');

params = struct('g', 9.81);
outputs = {'v', 'y'};
[mdl, ch] = odeBuilder_cps(modes, transitions, params, outputs, 'bouncing_ball');
```

---

## Per-Section Verification Patterns

### Pattern 1: Steady-State Check
```matlab
set_param(modelName, 'StopTime', '200');
simOut = sim(modelName);
% Check final value converged
```

### Pattern 2: Eigenvalue / Time Constant Check
```matlab
A = [a11 a12; a21 a22];
eigenvalues = eig(A);
tauSlow = -1/min(abs(real(eigenvalues)));
```

### Pattern 3: Step Response — does a positive step produce the physically expected response?

### Pattern 4: Unit Consistency — are outputs in expected units?

---

## Normalization Rules

Normalize equations **before** building.

### Rule 1: Convert higher-order to first-order form

```latex
m\ddot{x} + c\dot{x} + kx = u  →  \dot{x1} = x2,  \dot{x2} = (u - c*x2 - k*x1)/m
```

### Rules 2–6 (concise)
2. **Name states** canonically unless paper symbols are simple. 3. **Preserve mapping**. 4. **Separate** ODEs, outputs, algebraics, events. 5. **Preserve events**. 6. **Do not fabricate** — record ambiguities.

### Rule 7: Intermediate variables consumed by ODEs

odeBuilder auto-sorts algebraic equations before ODEs. However, **do NOT blindly inline** algebraic variables into ODEs — inlining kills intermediate signals and makes subsystems dead. Only inline when the intermediate is trivial with no other consumers.

---

## Pipeline Execution Order

**Phase 11 (hierarchy creation) runs BEFORE Phase 8 (programmatic blocks)**:

1. `odeBuilder` builds the flat model (Phase 7) → returns `c`, `m`, `cellEq`
2. `createHierarchy` partitions into subsystems (Phase 11) — uses `c`, `m`, `cellEq`
3. `cleanupHierarchy` cleans ports (Phase 11c-fix)
4. Programmatic blocks added to hierarchical model (Phase 8)

**Why?** `createHierarchy` uses metadata from the build. Adding blocks first would make metadata stale.

**Port naming:** After `cleanupHierarchy`, the LLM names ports using physics knowledge.

**Prefer keeping intermediates** when they serve as subsystem boundaries (Te, ids, iqs, etc.).

---

## lookupTableBuilder — Empirical Data Builder

### Function Signature

```matlab
[blkPath, meta, info] = lookupTableBuilder(spec, mdl)
[blkPath, meta, info] = lookupTableBuilder(spec, mdl, 'DataSource', 'workspace', 'VarPrefix', 'eng')
info = lookupTableBuilder('info')
```

### Spec Struct Fields

| Field | Required | Description |
|-------|----------|-------------|
| `.name` | Yes | Block name |
| `.breakpoints` | Yes | Cell array of breakpoint vectors: `{bp1}`, `{bp1, bp2}`, etc. |
| `.tableData` | Yes | Numeric array matching breakpoint dimensions |
| `.inputNames` | No | Cell array of input signal names |
| `.outputName` | No | Output signal name |
| `.outputUnit` | No | Unit string for annotation |
| `.interpMethod` | No | `'Linear'` (default), `'Nearest'`, `'Cubic spline'` |
| `.extrapMethod` | No | `'Clip'` (default), `'Linear'` |
| `.subsystem` | No | Target subsystem path |
| `.source_equation` | No | Traceability: original equation/curve reference |
| `.recognized_model` | No | Traceability: classified model type |

### Name-Value Options

| Option | Default | Description |
|--------|---------|-------------|
| `'DataSource'` | `'inline'` | `'inline'` embeds data in block; `'workspace'` uses workspace variables |
| `'VarPrefix'` | `spec.name` | Prefix for workspace variable names |
| `'Position'` | auto | Block position `[l t r b]` |
| `'Connect'` | `struct()` | Auto-wiring: `.inputs` cell, `.output` string |

### Outputs

| Output | Description |
|--------|-------------|
| `blkPath` | Full Simulink path to created block |
| `meta` | Struct: `.block_path`, `.dimensions`, `.breakpoints`, `.table_size`, `.input_ports`, `.output_ports`, `.parameters` (if workspace), `.traceability` |
| `info` | Struct: `.elapsed_s`, `.warnings`, `.dimensions`, `.data_source` |

### When to Use

- Source provides data tables or measured curves
- Engine torque maps, tire force data, efficiency maps
- Battery OCV vs SOC
- Aerodynamic coefficients vs speed/angle
- Any empirical relationship without a clean closed-form equation

### Example

```matlab
spec.name = 'EngineTorqueMap';
spec.breakpoints = {1000:500:6000, 0:0.2:1};
spec.tableData = torqueMatrix;  % [11 x 6]
spec.inputNames = {'engine_rpm', 'throttle'};
spec.outputName = 'torque_Nm';
[blk, meta] = lookupTableBuilder(spec, 'engine_model', 'DataSource', 'workspace');
```

---

## blocksetBuilder — Domain Block Builder

### Function Signature

```matlab
[blkPath, meta, info] = blocksetBuilder(spec, mdl)
[blkPath, meta, info] = blocksetBuilder(spec, mdl, 'CheckLicense', true, 'Validate', true)
info = blocksetBuilder('info')
```

### Spec Struct Fields

| Field | Required | Description |
|-------|----------|-------------|
| `.name` | Yes | Block instance name |
| `.library` | Yes | Full Simulink library path (use `findBlock()` to discover) |
| `.parameters` | No | Struct of block dialog parameter name-value pairs (use `getBlockInfo()` to discover) |
| `.paramMapping` | No | Struct array mapping source params to block params |
| `.inputNames` | No | Cell array of input port signal names |
| `.outputNames` | No | Cell array of output port signal names |
| `.subsystem` | No | Target subsystem path |
| `.source_equation` | No | Traceability: original equation from paper |
| `.recognized_model` | No | Traceability: classified model type |
| `.reason` | No | Traceability: why built-in block was chosen |
| `.alternative` | No | Traceability: what to use for exact reproduction |

### Name-Value Options

| Option | Default | Description |
|--------|---------|-------------|
| `'CheckLicense'` | `true` | Verify toolbox license before adding |
| `'Validate'` | `true` | Run `validateBlock` before adding |
| `'Position'` | auto | Block position `[l t r b]` |
| `'Connect'` | `struct()` | Auto-wiring: `.inputs` cell, `.output` string |

### Outputs

| Output | Description |
|--------|-------------|
| `blkPath` | Full Simulink path to created block |
| `meta` | Struct: `.block_path`, `.block_type`, `.library`, `.input_ports`, `.output_ports`, `.is_simscape`, `.physical_ports`, `.parameters`, `.param_mapping`, `.traceability` |
| `info` | Struct: `.elapsed_s`, `.warnings`, `.n_inputs`, `.n_outputs`, `.license_name`, `.params_set`, `.params_failed` |

### Workflow

1. **Discover** — `findBlock('tire')` to find library paths
2. **Inspect** — `getBlockInfo('vdynblks/Tires/...')` to get ports and parameters
3. **Validate** — `validateBlock(libPath, params)` to pre-check (done automatically)
4. **Build** — `blocksetBuilder(spec, mdl)` to add and configure

### License Detection

The builder auto-detects required toolbox from library path prefix:

| Prefix | Toolbox |
|--------|---------|
| `vdynblks/`, `autoblks/` | Vehicle Dynamics Blockset |
| `ee_lib/`, `powerlib/` | Simscape Electrical |
| `fl_lib/` | Simscape Fluids |
| `simscape/`, `nesl_utility/` | Simscape |
| `sm_lib/` | Simscape Multibody |
| `sdl_lib/` | Simscape Driveline |
| `aerolibatmos/`, `aerolibguidance/` | Aerospace Blockset |
| `ptblks/` | Powertrain Blockset |
| `simulink/` | Simulink (always available) |

### When to Use

- Equation represents a standard engineering component (tire, motor, battery, etc.)
- User wants production-quality model (not paper reproduction)
- Validated behavior and parameter tuning matter
- Block needs to integrate with other physical components
- Code generation or HIL testing planned

### When NOT to Use

- Exact textbook/paper equation reproduction required
- Custom or research-specific formulation
- Teaching model where all intermediate variables must be visible
- No suitable built-in block matches the equation
- Required toolbox is not installed

### Example

```matlab
spec.name = 'SpeedController';
spec.library = 'simulink/Continuous/PID Controller';
spec.parameters = struct('P', '10', 'I', '5', 'D', '0.1');
spec.source_equation = 'u = Kp*e + Ki*int(e) + Kd*de/dt';
spec.recognized_model = 'PID controller';
spec.reason = 'Standard PID; built-in has anti-windup + code generation';
spec.alternative = 'Equation-based: Gain+Integrator+Derivative blocks';
[blk, meta] = blocksetBuilder(spec, 'control_model');
```

---

## simscapeBuilder — Physical Network Builder

### Function Signature

```matlab
[mdl, meta, info] = simscapeBuilder(spec, modelName)
[mdl, meta, info] = simscapeBuilder(spec, modelName, 'Solver', 'ode23t', 'StopTime', '10')
info = simscapeBuilder('info')
```

### How Simscape Differs from Signal-Flow

Simscape uses **bidirectional energy ports** (across/through variables), not directed signals. Key differences:

- Physical connections are non-directional (conserving ports)
- Every network needs a **Solver Configuration** block and a **Reference** block (ground)
- Measurements require **Sensors** + **PS-Simulink Converters** to extract Simulink signals
- Inputs require **Simulink-PS Converters** to inject signals into the physical network
- Multiple elements on one node connect through a **Connection Label** (bus bar)

### Spec Struct Fields

| Field | Required | Description |
|-------|----------|-------------|
| `.domain` | Yes | `'electrical'`, `'rotational'`, `'translational'`, `'thermal'`, `'hydraulic'` |
| `.components` | Yes | Struct array: `.name`, `.library`, `.parameters`, `.nodes` |
| `.sources` | No | Struct array: `.name`, `.library`, `.parameters`, `.nodes`, `.input` |
| `.sensors` | No | Struct array: `.name`, `.library`, `.nodes`, `.output` |
| `.ground_node` | No | Node name for reference (default: `'gnd'`) |
| `.source_equations` | No | Cell array of original equations (traceability) |
| `.recognized_model` | No | Classified model type (traceability) |

### Node Convention

Each element's `.nodes` is a 2-element cell: `{'+_node', '-_node'}`.
- Elements sharing a node name are physically connected (same voltage/force/temperature)
- The ground node gets the Reference block + Solver Configuration

### Critical Simscape Wiring Rules (R2025b)

1. **Use name-based `add_line`**: `add_line(mdl, 'R1/LConn1', 'node_n1/LConn1')` — NOT port handles
2. **Connection Labels** are the hub for multi-element nodes (unlimited connections to one label)
3. **Two-terminal elements**: `LConn1`=positive, `RConn1`=negative
4. **Sensors**: `LConn1`=+, `RConn1`=measurement output (PS), `RConn2`=- terminal
5. **Parameter names are lowercase** in Simscape blocks (`v0` not `V0`, `R` not `Resistance`)
6. **`ReturnWorkspaceOutputs='off'`** required for ToWorkspace blocks
7. Solver Configuration and Reference MUST share a physical node

### Supported Domains

| Domain | Reference block | Typical elements |
|--------|----------------|-----------------|
| `electrical` | Electrical Reference | Resistor, Capacitor, Inductor, Voltage/Current Source |
| `rotational` | Mechanical Rotational Reference | Inertia, Rotational Spring/Damper, Torque Source |
| `translational` | Translational World (PB) | Mass, Translational Spring/Damper, Force Source |
| `thermal` | Thermal Reference | Thermal Resistance, Heat Capacity, Heat Source |
| `hydraulic` | Hydraulic Reference | Pipe, Orifice, Pump |

### When to Use

- The source equations represent a standard physical network (circuit, mechanism, thermal system)
- Energy conservation and bidirectional coupling matter
- The model needs physical domain accuracy (no causal assumptions)
- User wants production-style Simscape model (not equation-based approximation)

### When NOT to Use

- Equations are custom ODEs that don't map cleanly to physical network elements
- Teaching model where signal-flow is clearer
- Single-domain, simple dynamics (odeBuilder is simpler)
- No Simscape license available (falls back gracefully)

### Example

```matlab
spec.domain = 'electrical';
spec.components(1) = struct('name','R1', ...
    'library','fl_lib/Electrical/Electrical Elements/Resistor', ...
    'parameters',struct('R','100'), 'nodes',{{'n1','n2'}});
spec.components(2) = struct('name','C1', ...
    'library','fl_lib/Electrical/Electrical Elements/Capacitor', ...
    'parameters',struct('C','1e-6'), 'nodes',{{'n2','gnd'}});
spec.sources(1) = struct('name','Vs', ...
    'library','fl_lib/Electrical/Electrical Sources/DC Voltage Source', ...
    'parameters',struct('v0','12'), 'nodes',{{'n1','gnd'}}, 'input','');
spec.sensors(1) = struct('name','Vc_sense', ...
    'library','fl_lib/Electrical/Electrical Sensors/Voltage Sensor', ...
    'nodes',{{'n2','gnd'}}, 'output','Vc');
spec.ground_node = 'gnd';
[mdl, meta] = simscapeBuilder(spec, 'rc_circuit');
```
