---
status: accepted
---

# Data-driven scenarios, history charts, scene captions, focus, and crowd flows

> Amends [ADR 0003](0003-capacity-metrics-gauges.md), [ADR 0007](0007-expressions-and-click-logic.md) and [ADR 0008](0008-scenarios-that-unfold-with-time.md).

ADR 0008 let scenarios unfold with `time`, using math expressions for flow volumes and conditions. That covers synthetic
ramps, not recorded data (a 90-day rollout, a flash-sale traffic curve), cause-and-effect history charts alongside the
mechanism, narrative beats that state a claim and dim what doesn't matter, shapes that transition through states on
their own (a circuit breaker tripping and probing), or dense streams of small marks that convey scale.

All five stay inside Dottie's two rules: every frame is a pure function of `(page, t, state)` so scrubbing, exports and
`simulate` stay deterministic, and renderers stay dumb — charts, crowds and focus are expanded into plain elements and
paths in `web/src/measure.ts`, run by `SimulationEngine` in JavaScriptCore (ADR 0004).

## Decision

### 1. Data tables and `series` / `step` expressions

- **Page `data`** (`data: { name: { columns: [...], rows: [[...], ...] } }`): named numeric tables stored on a page.
  Column 0 is the lookup key (timeline seconds by default), and rows are sorted by column 0 on decode.
- **`series(table.col, x)` and `step(table.col, x)`** in the expression language (`Expression.swift`,
  `web/src/expression.ts`): look up `col` in `table` at `x` (omitting `x` uses `time`). `series` linearly interpolates
  between neighboring rows and clamps at the ends; `step` returns the last row with `row[0] <= x` (clamped to the first
  row). Unknown tables or columns evaluate to `NaN`, so comparisons fail and flow volumes read `0`.
- Conditions reading `series(...)` or `step(...)` count as time-dependent in `timeRegime` when their lookup depends on
  `time` (or omits `x`), and flows whose volume reads them are time-varying.

### 2. History charts (`line` and `area` gauges)

- **`Gauge.Style` gains `line` and `area`**, plotting a curve over `0...duration` with the drawn stroke up to `time`
  and a live cursor dot at `time` (colored green, amber at `warn`, red at `alarm`, with faint horizontal threshold
  guides when set).
- **Data-backed gauges:** `Gauge` may bind a data series (`series: "sale.rps"`) instead of a simulation metric
  (`metric` + `of`), so a chart or readout can plot recorded numbers directly beside the mechanism.
- Metric-backed `line`/`area` gauges sample the page's simulation over `0...duration` (cached per non-time state) and
  expand to plain `.path` and `.text` elements in `measure.ts`, just like `slots`.

### 3. Scenes as sentences and focus dimming

- **`Marker.caption`**: an optional sentence stating the beat's claim. Any text element containing `{caption}` shows the
  active scene's caption (`{scene}` shows its name), and `<dottie-player>` displays the caption in the scene label when
  present.
- **`Marker.focus`**: an optional list of element IDs that matter in this scene. While that scene is active (and not in
  the editor's `.all` mode), every element outside the focus set — excluding connectors joining focused elements,
  children of focused containers, and elements displaying `{caption}` — has its opacity multiplied by `0.2`.

### 4. Autonomous per-element state (`states`)

- **`Element.states`**: `{ initial: "closed", rules: [{ from?, to, when?, after? }] }`.
- Evaluated deterministically in `web/src/measure.ts` by stepping forward from `t = 0` in `0.1s` ticks (cached per
  `(page, non-time variables)`): on each tick, each stateful element takes the first rule matching its current state
  (`from` absent matches any state) whose `after` dwell time (`t - enteredAt >= after`) and `when` condition (reading
  variables, `time`, `series`, current metrics, and other elements' states) both hold.
- **`state(name)` and `state(target, name)`** in expressions return `true` when the element (own or `target` anchor/ID)
  is in `name`, and `{state}` / `{state(target)}` in labels substitute the current state name. Overrides keyed on
  `state(...)` may set `offline`, `cost`, `capacity`, `delay`, `reroute`, or looks, so a tripped circuit breaker
  genuinely reroutes or blocks traffic on subsequent ticks.

### 5. Crowd flows

- **`Flow.style`**: `"packets"` (default) or `"crowd"`, with optional `width` (ribbon spread in points, default `18`).
- A crowd flow emits dense small marks (up to 160 per flow, scaled with volume) with deterministic SplitMix64 lateral
  and speed jitter along its routes, and pools backlog marks inside `queue: true` shapes. All marks for a crowd flow
  are batched into a single compound `.path` element so the web player stays fast at 60 fps and every export matches.

### 6. Repeated shapes (`Element.repeat`)

- **`Element.repeat`**: `{ data?, count?, layout?: "row" | "column" | "grid", gap?, columns?, x?, y?, width?, height?, opacity?, when? }`.
- Repeats a single prototype shape either once per row of a page `data` table or `count` times (capped at 200), expanded
  during posing (left unexpanded in `.all` editor mode so the prototype stays editable as one shape).
- Each copy gets a deterministic ID (`Flow.packetID(id, i + 1)`), its own boiled seed, `{index}`, `{count}` and every
  row column in its label and frame expressions (`x`, `y`, `width`, `height`, `opacity`, `when`).
- Works on both animated pages (milestone dots appearing as `t <= time`, growing comparison bars) and still Design mode
  pages (fleets of N shards, worker pods, or regional replicas in a row/column/grid).

## Considered

- **String values in `Var`:** Rejected to keep `Expression` small and numeric/boolean. Dotted `table.col` in `series()`
  and bare identifiers in `state(target, name)` avoid adding string literals and string coercion rules.
- **Unbounded per-frame JS state machines:** Rejected for the same reason as ADR 0007 (breaks scrubbing, planning and
  exports). Deterministic 0.1s stepping in `measure.ts` is cached once per state change and makes seeking O(1).
