# Beautifier Design: Simulink Model Aesthetics

> A good layout tells a story: "signal enters here, gets processed through this chain, produces this output, and this feedback path stabilizes it." That story has:
>
> - **Emphasis** — the main chain is prominent, auxiliaries are secondary
> - **Semantic grouping** — "these three blocks compute drag" is a visual cluster
> - **Convention** — engineers expect feedback below, references above, flow left-to-right
> - **Intent** — an unused port with a Terminator says "I know this exists and I'm ignoring it deliberately"
>
> *— Sparkles between Fu Zhang and Claude Code*

---

## Philosophy: Algorithms + Heuristics + Rules + Judgment

Beauty is not a problem an algorithm alone can solve. A layout can score perfectly on measurable metrics (minimum crossings, minimum wire length, minimum bounding box) and still look *wrong* to an engineer. Because beauty in Simulink models is about **communication**, not geometry.

No cost function captures "does this layout communicate the system's physics clearly?"

The right approach combines four layers:

| Layer | What it does | Example |
|-------|-------------|---------|
| **Algorithm** | Topological sort, overlap removal, line routing | `arrangeSystem` handles this |
| **Heuristics** | "Constants near consumers", "short branches cluster" | Post-processing passes |
| **Rules** | "Feedback goes below", "forward flow is L→R", "Terminators on unused ports" | The 11 principles below |
| **Judgment** | "This block is conceptually part of the controller, not the plant" | LLM decides (via `subsystemOrder`, `sources`) |

The bottom two layers (rules + judgment) are what separate a beautiful model from one that merely compiles. The algorithm does geometry; the heuristics fix common patterns; the rules enforce conventions; and for top-level layout, the LLM provides the semantic understanding that no algorithm can derive from connectivity alone.

---

## Architecture

```
layoutSignalFlow (top level: subsystem chain positioning)
  │  LLM provides: subsystemOrder, sources, semantic grouping
  │
  └── beautifyFlat (inside each subsystem — recursive)
        │  No LLM judgment available; relies on heuristics + rules
        │
        ├── 1. arrangeSystem(path)     ← algorithm baseline (80% of the work)
        ├── 2. Analyze against rules   ← detect violations
        └── 3. Apply corrective moves  ← targeted fixes only
              └── beautifyFlat (nested subsystems, if any)
```

**Key insight:** `arrangeSystem` is the initial layout. `beautifyFlat` is a post-processing pass that applies heuristic corrections. It is conservative — it only moves blocks when it is confident the move improves the layout. It does not reinvent layout from scratch.

**For `beautifyFlat` (inside subsystems), there is no LLM judgment.** So it relies on heuristics:
- Longest path from Inports to Outports = forward chain
- Blocks with no outgoing connections to the forward chain = auxiliary
- Block whose output feeds something to its left = feedback

These heuristics get it 90% right. The remaining 10% is where a human touch makes the difference. `beautifyFlat` is a starting point much better than `arrangeSystem` alone, but not a replacement for engineering judgment on the final model.

**The LLM can also call `beautifyFlat` and then make targeted corrections** based on visual inspection (read positions, decide "this should be lower", move it). The two-pass approach (heuristic auto + LLM correction) is the practical workflow.

---

## Principles

### 1. Forward flow is obvious

One clean left-to-right chain from input to output. No backtracking — the integrator (output state) is at the END of the forward chain, not wrapped around to the beginning.

### 2. Sources are local to their consumer

Constants, Steps, and References sit immediately adjacent to the port they feed — either directly above, below, or to the left at the same vertical position. A source block should never be 500+ pixels away from its consumer.

### 3. Feedback paths are visually distinct

Feedback signals route along a separate rail (bottom or top of the diagram), clearly separated from the forward chain. They should not cross forward lines or appear interleaved with the forward path.

### 4. Auxiliary computation branches are compact

Side computations form tight clusters near where their result injects into the main chain. They should not span the full diagram width.

### 5. No long diagonal lines

Every signal line should be mostly horizontal or mostly vertical. Smart autorouting handles this, but block placement must support it — blocks that exchange signals should be aligned on one axis.

### 6. Multiple inputs to a Sum arrive organized

All signals feeding a Sum block arrive from the same direction (typically from the left, stacked vertically) or follow textbook style (main signal from left, disturbances from top/bottom). Never from random scattered positions.

### 7. Use Bus when many signals share a path

When multiple signals travel between the same pair of subsystems or along the same route, bundle them into a Bus. This reduces visual clutter and makes the diagram readable at the top level.

### 8. Terminate unused ports

Every unused Outport or subsystem output must have a Terminator block. No dangling port handles. This makes it explicit that the signal is intentionally unused, not accidentally disconnected.

### 9. No unconnected lines

Zero tolerance for lines with no source or no destination. Every line must connect a source port to a destination port. Dangling lines are build artifacts that must be cleaned up before delivery.

### 10. Related blocks cluster spatially

Blocks that form a logical group (e.g., all forces contributing to a sum, all sensor outputs, all feedback gains) should be positioned close together, forming a recognizable visual cluster.

### 11. Merge close junction points

When a signal branches to multiple destinations, if two junction points (branch taps) are very close to each other, merge them into a single junction. Multiple closely-spaced taps on the same line look cluttered — one branch point that splits into two lines is cleaner.

---

## Quality Criteria (Scorecard)

| Criterion | Description |
|-----------|-------------|
| Signal flow clarity | Main signals move left-to-right with minimal crossings |
| Functional grouping | Related blocks are grouped into meaningful regions |
| Hierarchy quality | Top level shows architecture, details are inside subsystems |
| Signal naming | Important signals have meaningful names and units |
| Interface cleanliness | Subsystems have clear inputs and outputs |
| Line routing | Lines are short, straight, and readable |
| Use of buses | Large structured signals are bundled cleanly |
| Use of domain blocks | Appropriate higher-level blocks are used when helpful |
| Debuggability | Important signals can be inspected easily |
| Visual consistency | Blocks are aligned, spaced, and annotated consistently |

---

## Layout Rules (Learned from Manual Corrections)

These rules were derived from iterative correction sessions — the user manually fixed layouts, and the corrections were encoded as code in `beautifyFlat.m`.

### Rule 1: Straight lines are always the goal

When two connected blocks have a small Y offset (5-50px), nudge the downstream block to eliminate the vertical jog. A straight horizontal line is always better than one with a small unnecessary bend.

### Rule 2: High-fanout signals use a two-level comb pattern

For 3+ destinations from one source port:
- **ONE visible junction** at the autorouter's first exit point (srcX+25, trunkY)
- **Above-trunk destinations** (Y < trunkY): branch UP from junction, then horizontal right
- **On-trunk destinations** (same Y): straight horizontal from junction
- **Below-trunk destinations** (Y > trunkY+30): share a SINGLE below-rail at the Y of the farthest-X below-trunk destination. One vertical drop from junction to rail, then horizontal rail serves all below-trunk dests via stubs.

**Below-rail Y selection:** Use the Y of the farthest-X below-trunk destination — that dest gets a straight horizontal from the rail drop; others get stubs up/down.

### Rule 3: All line segments must be orthogonal

Every segment is either perfectly horizontal or perfectly vertical. No diagonals. When post-processing line Points, always include the pinned branch-point and route through intermediate orthogonal waypoints.

**Simulink constraint:** `set_param(line, 'Points')` can change routing geometry but cannot restructure parent-child relationships in the line tree. The first point of a child segment is pinned to the branch point.

### Rule 4: Sum blocks — forward signal on middle port

For a 3-input Sum on the forward chain, reorder signs so the main (driving/positive) signal arrives at the middle port. The middle port's Y aligns with the outport Y, making the forward path a straight horizontal through-line. Auxiliary (negative) inputs arrive from top and bottom.

---

## `beautifyFlat` — Implemented Passes

Each pass is independent, incremental, and verifiable. Order matters — earlier passes establish positions that later passes refine.

### Pass 1: Baseline layout (optional, off by default)

```matlab
Simulink.BlockDiagram.arrangeSystem(path);
```

### Pass 1b: Reorder Sum block signs (Rule 4)

For 3-input Sums, detect which input is the forward-chain signal (smallest Y offset to outport) and swap it to the middle port. Updates the `Inputs` parameter and rewires lines.

### Pass 2: Move sources near consumers

For each Constant, Step, or FromWorkspace block that is >200px from its consumer, nudge it to sit just left of the destination port, aligned vertically.

### Pass 3: Position fan-out taps near source

When a signal fans out to many destinations, auxiliary tap blocks (single-input, not forward-chain) get positioned above/below the trunk line near an appropriate gap, avoiding overlaps.

### Pass 4: Move computation blocks near consumer

Single-input/single-output blocks (Gain, Math, Fcn) that are far from their downstream consumer get moved to sit just left of it. Only moves backward-placed or distant blocks.

### Pass 5: Insert Terminators on unused outputs

Scan all blocks for outports with no connected line. Add a Terminator block adjacent to each.

### Pass 6: Clean dangling lines

Delete any line with SrcPortHandle == -1 or DstPortHandle == -1.

### Pass 7: Align connected blocks (first pass)

Nudge single-connection block pairs to share Y when the offset is 5-50px (small misalignment worth fixing). Prefers moving the smaller block. Won't move if it causes overlap.

### Pass 8+9: Atomic reroute with comb pattern (Rules 2, 3)

Iterates over all block outports (not stale line handles). For each source port:
- **1 destination:** delete + reconnect with smart autorouting
- **2 destinations:** descending X order (farthest first = trunk)
- **3+ destinations:** two-level comb pattern — descending X add_line order, then post-process Points to enforce shared below-rail

**Post-processing steps for 3+ destinations:**
1. Shift vertical drop from source X to junction X (srcX+25)
2. Route below-trunk segments via shared below-rail Y
3. Fix child segments to maintain orthogonal routing through rail

### Pass 10: Final alignment for straight lines (Rule 1)

Runs AFTER routing to catch Y offsets introduced by earlier passes. For each single-dest line with 5-50px Y offset, nudge the downstream block to make the connection perfectly horizontal. Skips multi-inport blocks that span multiple Y levels.

---

## Scope Boundaries

**`beautifyFlat` SHOULD handle:**
- Signal-flow subsystem internals (Gains, Sums, Products, Integrators, Math blocks)
- Nested subsystems (recurse)

**`beautifyFlat` should NOT handle:**
- Simscape subsystem internals (physical network topology doesn't follow signal-flow rules — keep `arrangeSystem` for these)
- Stateflow chart internals (separate graphical paradigm)
- Top-level inter-subsystem layout (that's `layoutSignalFlow`'s job with LLM-provided ordering)

**Detection:** Check if a subsystem contains SimscapeBlock types. If yes, fall back to `arrangeSystem`. If no, apply `beautifyFlat`.
