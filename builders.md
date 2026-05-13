# Builders Reference

MATLAB APIs that turn specs into Simulink models. Each builder handles a different class of system:

| Builder | System type | Output |
|---------|------------|--------|
| `odeBuilder` | Continuous ODEs, algebraic equations, events/resets, single-mode dynamics | Flat Simulink model with auto-wired blocks |
| `odeBuilder_cps` | Hybrid/CPS systems with distinct operating modes and discrete transitions | Stateflow chart with Simulink-based states |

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
