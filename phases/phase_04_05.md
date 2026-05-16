# Phases 4-5: Normalize Equations and Convert to Build-Tool Format

**Inputs:** spec JSON with `equations_raw_latex` (status: `extracted`)
**Outputs:** spec JSON with `equations_builder` populated, pipeline variant locked (status: `translated`)
**Next phase:** Phase 6 (if multi-section) or Phase 7 (Read `phase_06_07.md`)

---

## Phase 4: Normalize Equations

Normalize equations before conversion to build-tool format. See [builders.md](../builders.md) for full normalization rules.

### Key rules

1. **Convert higher-order to first-order form** -- introduce state variables (x1, x2, ...) for each derivative
2. **Explicitly name states** -- use canonical names, maintain mapping to source symbols
3. **Separate categories** -- keep state equations, output equations, algebraic constraints, and events/resets separate
4. **Preserve events** -- condition and reset as separate entries
5. **Do not fabricate equations** -- record ambiguities instead

6. **Handle unsupported math functions** -- odeBuilder supports: `\sin`, `\cos`, `\tan`, `\exp`, `\log`, `\abs`, and arithmetic (`+`, `-`, `*`, `/`, `^`). Any other function is treated as a variable name, creating a dead Constant block.

   **Use `normalizeUnsupported` (MANDATORY at Phase 5d, before building):**
   ```matlab
   [cleanEq, fcnBlocks] = normalizeUnsupported(eqStr);
   % cleanEq: all Category A rewritten, Category B replaced with placeholder vars
   % fcnBlocks: struct array of Fcn block specs for Phase 8
   ```
   This function programmatically handles both categories -- no manual rewriting needed.

   **Category A -- auto-rewritten by `normalizeUnsupported`:**
   | Function | Rewrite |
   |----------|---------|
   | `\sqrt{expr}` | `(expr)^(0.5)` |
   | `\sinh{expr}` | `(\exp(expr) - \exp(-expr))/2` |
   | `\cosh{expr}` | `(\exp(expr) + \exp(-expr))/2` |
   | `\tanh{expr}` | exponential ratio |
   | `x^(a/b)` (any root) | Use `^` with fractional exponent directly |

   **Category B -- extracted to Fcn blocks by `normalizeUnsupported`:**
   | Function | Placeholder variable | Phase 8: Fcn block |
   |----------|---------------------|-------------------|
   | `atan2(y, x)` | `fcn_atan2_y_x` | `atan2(u(1), u(2))` + Mux |
   | `sign(x)` | `fcn_sign_x` | `sign(u(1))` |
   | `max(x, y)` | `fcn_max_x_y` | `max(u(1), u(2))` + Mux |
   | `min(x, y)` | `fcn_min_x_y` | `min(u(1), u(2))` + Mux |
   | `mod(x, y)` | `fcn_mod_x_y` | `mod(u(1), u(2))` + Mux |
   | `sat(x, lo, hi)` | `fcn_sat_x_lo_hi` | `min(max(u(1),u(2)),u(3))` + Mux |

   For Category B, `normalizeUnsupported` replaces the function call in the equation with a placeholder variable name. The builder creates a Constant block for it. In Phase 8, use `addProgrammaticBlocks` with type `'Fcn'` and `replace_constant:<varname>` to swap the Constant for the real Fcn block. Multi-input Fcn blocks get an auto-created Mux.

   **Phase 8 integration:**
   ```matlab
   % Convert fcnBlocks output to addProgrammaticBlocks format
   for i = 1:numel(fcnBlocks)
       pb(i).name = fcnBlocks(i).name;
       pb(i).type = 'Fcn';
       pb(i).value = fcnBlocks(i).value;
       pb(i).inputs = struct('signal', fcnBlocks(i).inputs, ...
           'source', repmat({'constant'}, 1, numel(fcnBlocks(i).inputs)));
       pb(i).outputs = struct('port', 1, ...
           'target', ['replace_constant:' fcnBlocks(i).replaces], 'target_port', 1);
   end
   addProgrammaticBlocks(mdl, pb);
   ```
   If the input signals exist as blocks in the model (e.g., integrator outputs), change `source` from `'constant'` to `'block'`.

7. **Choose equations to prevent dead signals (CRITICAL)** -- This is the primary defense against dead subsystems, unused outputs, and duplicate ports. These problems originate at equation selection, not at hierarchy creation.
   - **Before choosing equation forms, trace the signal chain.** For each planned subsystem, ask: "Does every output of this subsystem feed a downstream consumer?"
   - **Lumped/substituted forms for ODEs** when they reduce input count (fewer Constant blocks, simpler wiring).
   - **Original forms for algebraic outputs** when they keep intermediate variables active as subsystem boundary signals.
   - **Original forms for downstream consumers** when the downstream equation references the intermediate variable.
   - **Never inline away a variable that a planned subsystem needs as an output.** If Fslf is a boundary signal between Suspension and Handling, keep `Fslf = kf*(Zwlf - Zs)` as a separate algebraic equation even if it could be substituted into the ODE.
   - **Rule of thumb:** If inlining removes an intermediate variable from the signal path (making a subsystem dead), use the original form. If inlining reduces external inputs without killing a subsystem, use the lumped form.
   - **Verify the full chain before building:** Write out the planned signal flow and confirm every arrow represents a real variable dependency.
   - Never fabricate new equation forms not present in the source.

8. **Check variable names against MATLAB built-ins:**
   ```matlab
   names = {'cd', 'Rs', 'Lm', 'wr', 'mean', 'length'};
   for i = 1:numel(names)
       w = which(names{i});
       if ~isempty(w) && ~contains(w, 'variable')
           fprintf('WARNING: "%s" collides with %s -- rename it\n', names{i}, w);
       end
   end
   ```
   Common collisions: `cd`, `mean`, `length`, `alpha`, `beta`, `gamma`, `i`, `j`. See builders.md "Variable Naming Rules" for the full collision list.

### Nondimensional and polynomial model pitfalls

These apply to **any** system where coefficients are nondimensionalized by a state variable that can approach zero (ships/U, aircraft/V, machines/omega, reactors/concentration).

1. **Check the nondimensionalization basis per parameter.** Different tables in the same paper may use different references (draft vs length, rated vs instantaneous, phase vs line voltage). Always verify what each coefficient is divided by. Using the wrong basis causes orders-of-magnitude errors.

2. **State-variable denominators create singularities.** If equations normalize by a state (e.g., `u' = u/U`, `U = sqrt(u^2+v^2)`), add a floor for nondimensionalization only: `Und = max(U, 0.45*U0)`. Apply it to the normalization denominator, not to the state itself.

3. **Clamp selectively, not globally.** When polynomial terms diverge at extreme nondimensional values, find which terms create positive feedback (diverge) vs which are self-damping (stabilize). Only clamp the divergent terms. Blanket saturation kills the physics -- the model will run but give wrong results.

4. **Perturbation derivatives != absolute values.** A coefficient from linearization (d2F/dx2) is not the same as the full nonlinear term at equilibrium. For resistance/drag terms, compute the equilibrium force balance at the design operating point.

Record any nondimensionalization assumptions in `spec.assumptions`.

Update `equations_normalized_latex` in the spec JSON. Do NOT write a separate `equations.tex` file.

Update spec status to `normalized`.

### Phase 4 exit: Pipeline decisions (LLM-driven)

At this point you have read the entire paper, extracted all equations, parameters, block diagrams, and validation data. You make the pipeline decisions based on what you learned. Record each decision with a one-line justification in `spec.pipeline_decisions`.

**Decision 1: Pipeline variant** (record in `spec.pipeline`):

- `'simple'` -- if ALL 6 criteria are met (<=5 states, 0 algebraic, 0 programmatic, 1 section, not CPS, 0 external feedback loops)
- `'full'` -- otherwise (including CPS/hybrid, which is always full)

**Decision 2: Subsystem validation** (record in `spec.incremental_validation`):

- `true` -- DEFAULT when `spec.subsystem_tests` is non-empty (paper provides intermediate data)
- `false` -- when `spec.subsystem_tests` is empty (paper provides no intermediate data)

If `true`, Phase 7b will run subsystem validation before hierarchy/controller build.

**Decision 3: Controller strategy** (record in `spec.controller_strategy`):

- `'replicate'` -- DEFAULT when paper provides block diagrams or explicit controller equations. Build the paper's exact structure (first-order lag, integrator chain, look-up table — whatever is shown).
- `'derive'` -- Only when paper describes control objectives but not implementation. You design the controller.

**Defaults apply unless you explicitly opt out with justification:**
- DEFAULT: If paper has block diagrams for controllers → `replicate`
- DEFAULT: If model has feedback (Phase 8 components) AND paper provides subsystem data → `incremental_validation: true`
- OPT-OUT: requires one-line justification recorded in `spec.pipeline_decisions`

Record all decisions in the spec JSON now. All subsequent gates depend on these fields.

---

## Phase 5: Convert to Build-Tool Format

### 5a: Builder selection — three-level block recognition

Before routing ANY equation or component to odeBuilder, apply this three-level recognition protocol. The goal: if a standard Simulink block exists for this dynamic, use `blocksetBuilder` — it's cleaner, more maintainable, and composes naturally.

#### Level 1: Static pattern match (no MATLAB call needed)

Check the **Block Recognition Table** in `builders.md`. If the equation pattern matches:
- `y(t) = u(t-τ)` → Transport Delay
- `Y(s)/U(s) = b(s)/a(s)` → Transfer Fcn
- `ẋ = Ax+Bu` → State-Space
- PID, saturation, dead zone, rate limiter, relay, unit delay, etc.

→ Route to `blocksetBuilder` immediately. No MATLAB call needed.

#### Level 2: Keyword/name discovery (one MATLAB call)

If the paper **names or describes** a component by keyword but it's not in the static table, call `findBlock`:

```matlab
results = findBlock('servo valve');         % paper says "servo-valve model"
results = findBlock('butterworth filter');  % paper says "Butterworth low-pass"
results = findBlock('smith predictor');     % paper says "Smith Predictor"
results = findBlock('rate limiter');        % paper says "output rate constrained"
```

If `findBlock` returns a valid library path:
```matlab
info = getBlockInfo(results{1});  % check ports, parameters, description
```

If the block matches what the paper describes → `blocksetBuilder` with that library path.

**When to invoke Level 2:**
- Paper names a specific technique, filter type, or component by name
- Paper describes behavior that sounds like a standard block but isn't in Level 1 table
- You're unsure whether a standard block exists for this function
- The equation involves something odeBuilder cannot express (delays, discrete dynamics, discontinuities with memory)

#### Level 3: Description/behavior matching (multiple MATLAB calls)

When the paper describes **behavior** without naming a specific block:
- "output cannot exceed ±25 V" → `findBlock('saturation')` → Saturation block
- "the signal is sampled at 1 kHz" → `findBlock('zero order hold')` → ZOH block  
- "velocity is limited to change no faster than 5 m/s²" → `findBlock('rate')` → Rate Limiter
- "backlash in the gear mechanism introduces 0.5° of play" → `findBlock('backlash')` → Backlash block

For Level 3, the flow is:
1. LLM interprets the behavior description
2. Generates candidate keywords
3. Calls `findBlock(keyword)` for each
4. Calls `getBlockInfo(path)` to verify the block matches
5. If confirmed → `blocksetBuilder`; if no match → `odeBuilder`

#### Builder routing (final priority order)

After applying the three levels above:
1. Empirical data (tables, curves) → `lookupTableBuilder`
2. **Recognized standard block** (Level 1/2/3 match) → `blocksetBuilder`
3. Physical network (bidirectional energy) → `simscapeBuilder`
4. Discrete-event (queues, entities) → `simeventsBuilder`
5. Pure discrete logic FSM → `stateflowBuilder`
6. Modes with different ODEs per mode → `odeBuilder_cps`
7. Novel nonlinear ODEs (no standard block equivalent) → `odeBuilder`

**The static table is a cache; `findBlock` is the authoritative lookup.** When unsure, query — don't guess.

For `odeBuilder_cps`, Phase 5c produces struct arrays instead of a single equation string.

### 5b: Build strategy -- builder first, then createSubsystem for hierarchy

**Build novel plant ODEs with odeBuilder, then group into subsystems with `Simulink.BlockDiagram.createSubsystem`.** odeBuilder natively supports `\sin`, `\cos`, `\tan`, `\exp`, `\log`, `\abs`, `*`, `/`, `+`, `-`, `^`. This covers most nonlinear ODE systems -- even 12+ state models with trig products and Coriolis cross-terms. However, if a subsystem is a **recognized dynamic element** (transport delay, transfer function, PID, saturation, state-space, etc.), use `blocksetBuilder` — it produces a cleaner, more maintainable model than trying to express standard blocks as raw ODEs.

| Goes into odeBuilder | Goes into blocksetBuilder | Goes into MATLAB Function (Phase 8) | Other Phase 8 blocks |
|---|---|---|---|
| Novel nonlinear ODEs (`\dot{x} = ...`) with trig, products, fractions | Transport delays `y=u(t-τ)` | Non-diagonal mass matrix `M\f` | Lookup tables, efficiency maps |
| Custom algebraic equations (`y = f(x)`) | Transfer functions `b(s)/a(s)` | State-dependent singularity protection | Switches, conditional logic |
| Non-standard output equations | State-space `ẋ=Ax+Bu` | >30 tightly coupled polynomial coefficients | External data (From Workspace) |
| 12+ state systems with sin/cos/products | PID controllers | Conditional logic (`if`/`else`) | Signal generators |
| Coriolis cross-terms (m22*v*r) | Saturation, rate limiters, dead zones | | |
| Coupling between sections | Discrete TF, unit delays, ZOH | | |
| Linear gains, sums, products | Relay, backlash, quantizer | | |

**Rule: odeBuilder is used for novel plant ODEs that don't map to any known Simulink block.** After building flat, use `Simulink.BlockDiagram.createSubsystem(blockHandles, 'Name', 'SubsysName')` to create visual hierarchy. A MATLAB Function block is only used when no builder **structurally can express** the equation -- not because it "looks complex." If the equation IS a known block (delay, TF, PID, saturation), use `blocksetBuilder` — it participates in composition just like odeBuilder does.

Structural reasons for MATLAB Function (exhaustive -- if not on this list, use the builder):
1. **Non-diagonal mass matrix** -- `M * xdot = f(x)` where M has off-diagonal terms requiring `M\f` or `inv(M)*f`
2. **State-dependent denominators with singularity** -- `u/U` where `U = sqrt(u^2+v^2)` needs floor/clamp logic
3. **Conditional logic** -- `if`/`else` for controllers, clamping, saturation, mode switching
4. **Dense polynomial coupling** -- 30+ coefficients that all reference the same intermediate variables

**NOT valid reasons for MATLAB Function block:**
- "Equations look complex" -- odeBuilder handles complexity
- "12+ states" -- quadrotor 6-DOF (12 ODEs with sin/cos) built perfectly with odeBuilder
- "Trig products like cos(phi)sin(theta)cos(psi)" -- native odeBuilder
- "Coriolis cross-terms like m22*v*r" -- Product blocks, native odeBuilder
- "Many algebraic outputs" -- odeBuilder auto-wires these

If none of the structural reasons apply, the equations go into odeBuilder even if they look complex.

**NEVER fall back to fully programmatic builds** -- see SKILL.md Global Execution Rules for the full rationale. The builder is always the core; MATLAB Function blocks only for structural reasons listed above.

### 5c: Builder failure recovery

| Error | Cause | Fix |
|---|---|---|
| Algebraic output key error | Algebraic output on ODE RHS, wrong ordering | **odeBuilder auto-sorts -- this should not happen** |
| Variable name collision | Multi-word names or MATLAB keywords | Use short, unique variable names |
| Build succeeds but no integrators | Used `\\dot{x}` instead of `\dot{x}` | **Use single backslash** |
| odeBuilder parse error | Unsupported LaTeX construct | Simplify: expand macros, use explicit `*` for multiplication |

**Try at most 3 restructurings** (rename variables, inline algebraics, simplify). If an error is unclear, check the builder source to understand the parsing logic before retrying. If all 3 fail:
1. **Split the equation set.** Build in two batches.
2. **If splitting still fails**, isolate the failing equation as a single programmatic block.
3. **Document the failure** in `spec.assumptions`.

### 5d: Convert equations to builder format

**For `odeBuilder` (v2 default):**
```matlab
eqStr = '"\dot{x1}=x2" "\dot{x2}=(u-c*x2-k*x1)/m" "y=x1"';
params = struct('c', 10, 'k', 100, 'm', 1, 'u', 0);
ics = struct('x1', 0.1, 'x2', 0);
% odeBuilder accepts char or string
% odeBuilder auto-sorts algebraics before ODEs — ordering doesn't matter
```

**For `odeBuilder_cps`:** Build struct arrays for modes, transitions, params, and outputs.

**Format rules:**
1. **Single backslash for derivatives:** `\dot{x}` not `\\dot{x}`. Double backslash creates an Outport instead of an Integrator.
2. **No MATLAB keywords as variable names:** Avoid `i`, `j`, `pi`, `inf`, `end`, `if`, etc.

**MANDATORY (even in autonomous mode):** Save the final `eqStr` into the spec JSON as `equations_builder`. The report generator (`buildRptStruct`) uses this field to populate the model structure table.

### 5e: Subsystem liveness check (full pipeline only)

**Skip for `pipeline: 'simple'` and CPS.** Only run for the **full continuous pipeline**.

For each subsystem in `physical_subsystems`:
1. List the variables it computes (LHS of its equations).
2. Check whether any of those appear on the RHS of another subsystem's equations.
3. If a subsystem has **zero** consumed outputs, **STOP** -- switch equation form.

Print the check:
```
Subsystem Liveness Check:
  FluxLinkages       -> lamdr, lamds, lamqr, lamqs, thetae -> consumed by: CurrentAlgebra, ElectromagneticTorque  ok
  CurrentAlgebra     -> ids, iqs, idr, iqr                 -> consumed by: ElectromagneticTorque  ok
  ElecTorque         -> Te                                  -> consumed by: MechanicalDynamics  ok
  MechanicalDynamics -> wr                                  -> consumed by: FluxLinkages  ok
```

### 5f: Verify spec completeness for deterministic hierarchy (full pipeline only)

**Phase 11 will read `physical_subsystems` from spec and execute it verbatim.** Verify now that the spec has all needed structural info:

```
Spec Hierarchy Completeness:
- [ ] physical_subsystems has N entries (matches paper's block count from Phase 2-3)
- [ ] Each entry has: name, equation_ref, equations[], inports[], outports[]
- [ ] Port names are physical signal names (not "In1", "Out1")
- [ ] Port ordering matches paper's figure (top-to-bottom) or alphabetical
- [ ] Every outport of subsystem S appears as an inport of at least one other subsystem
- [ ] Signal names are consistent across subsystems (same signal = same name everywhere)
```

If any field is missing, fill it now from the paper. **Do NOT leave port ordering to Phase 11 runtime decisions.**

Update spec status to `translated`.

**In interactive mode:** Present build-tool strings to user and confirm. **In autonomous mode:** Proceed directly.

---

## Gate: Ready for Phase 6/7

```
Phase Gate -- Equations normalized and converted?
- [ ] spec JSON updated with equations_normalized_latex
- [ ] Pipeline variant locked: pipeline = 'simple' or 'full' recorded in spec
- [ ] All variable names validated against MATLAB built-ins (no collisions)
- [ ] spec JSON has equations_builder populated
- [ ] spec JSON status: translated
- [ ] [Full pipeline only] Subsystem liveness check passed (5e)
- [ ] [Full pipeline only] Hierarchy completeness verified (5f):
      - physical_subsystems has name, equation_ref, equations, inports, outports
      - Port ordering is deterministic (from paper figure or alphabetical)
      - Signal names are consistent across subsystem boundaries
- [ ] User confirmed builder strings (interactive mode only)
```
