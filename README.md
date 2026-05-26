# xToSimV2 — Multi-Builder Simulink Model Construction

Automated pipeline that converts any source (research papers, system descriptions, equations, block diagrams) into professional Simulink models.

## What it does

Takes an input **x** (PDF, LaTeX, Word doc, image, text description, or existing code) and produces a validated Simulink model as output. The pipeline handles:

- Equation extraction and normalization
- Multi-builder decomposition (ODE, Simscape, Stateflow, SimEvents, blockset)
- Hierarchical model composition with typed bus interfaces
- Automated validation against source material
- Report generation with figures and metrics

## Architecture

```
A: INTAKE ─── What are we building? From what source?
     │
     v
B: PLAN ───── How to decompose? Which builder per part?
     │
     v
C: BUILD ──── Execute builders. Verify each component.
     │
     v
D: COMPOSE ── Wire components together.
     │
     v
E: VALIDATE ─ Run. Check physics. Score.
     │
     v
F: DELIVER ── Package. Report. Screenshots.
```

## Builders

| Builder | Domain | Input |
|---------|--------|-------|
| `odeBuilder` | Novel nonlinear ODEs | LaTeX equations |
| `odeBuilder_cps` | Hybrid/switched systems | Modes + transitions + ODEs |
| `simscapeBuilder` | Physical networks (circuits, mechanisms) | Component topology |
| `blocksetBuilder` | Standard library blocks (TF, PID, delays) | Block spec + params |
| `stateflowBuilder` | Finite state machines | States + transitions |
| `simeventsBuilder` | Discrete-event systems (queues, entities) | Entity flow spec |
| `lookupTableBuilder` | Empirical data / maps | Breakpoints + table data |

## Quick Start

```matlab
% Add xToSimV2 to path
run('setup.m');

% Single entry point: plan -> built model
[topMdl, result] = executePlan(plan, 'Spec', spec, 'OutputDir', outputDir);
```

## Directory Structure

```
xToSimV2/
├── setup.m                 % Path setup
├── SKILL.md                % Agent instructions (Claude Code skill)
├── rules.md                % Invariant rules
├── builders.md             % Builder API reference
├── bus.md                  % Bus interface conventions
├── builders/               % Builder implementations
│   ├── odeBuilder.m
│   ├── odeBuilder_cps.m
│   ├── simscapeBuilder.m
│   ├── blocksetBuilder.m
│   ├── stateflowBuilder.m
│   └── schemas/            % JSON schemas for builder specs
├── compose/                % Composition and wiring
│   ├── executePlan.m       % Single entry point (C->D->E->F)
│   ├── composeModel.m      % Multi-builder wiring
│   ├── createHierarchy.m   % Flat -> hierarchical
│   └── ...
├── validate/               % Model validation
├── package/                % Report generation
├── util/                   % Shared utilities
├── phases/                 % Per-stage instructions
│   ├── stage_A_intake.md
│   ├── stage_B_plan.md
│   ├── stage_C_build.md
│   ├── stage_C_simscape.md
│   ├── stage_C_stateflow.md
│   ├── stage_C_simevents.md
│   ├── stage_D_controllers.md
│   ├── stage_D_hierarchy.md
│   ├── stage_E_validate.md
│   └── stage_F_deliver.md
├── tests/                  % Acceptance tests
└── docs/                   % Architecture docs (PDF/TeX)
```

## Requirements

- MATLAB R2025a+ with Simulink
- Stateflow (for CPS/FSM builders)
- Simscape (for physical network builder)
- SimEvents (for discrete-event builder)
- System Composer (for architecture generation, optional)

## Usage with Claude Code

This repository is designed as a [Claude Code skill](https://docs.anthropic.com/en/docs/claude-code). When invoked via `/xToSimV2`, the agent reads the source, plans the decomposition, calls `executePlan`, and delivers a validated model with report.

## License

Internal MathWorks tool. Not for external distribution.
