# Layout, Information Structure, and Editorial Critique

> **Visual = Information Structure (Layout) + Visual Expression (Theme/Style) + Preflight Critique**

A diagram should **argue**, not merely display boxes and arrows. Before placing shapes, match the spatial pattern to the concept, pair it with a restrained visual language, and run a two-stage critique: **deterministic geometry preflight first, independent editorial judgment second**.

---

## 1. Choose the Right Information Structure (Not Everything Is a Flowchart)

Do not default every request to `build_diagram` with a top-down flowchart. Match the content's shape to a structural pattern and the Dottie primitives that express it:

| Content shape | Best pattern | Dottie primitives |
| --- | --- | --- |
| Sequential steps, pipelines, request flows | **Layered flowchart / DAG** (`TB` or `LR`) | `build_diagram` or `auto_layout` (`mode: "layered"`) with generous `rank_gap` / `node_gap` |
| System boundaries, services, data stores | **Tiers / Swimlanes** | `add_container` (with `lanes: "rows"` or `"columns"`), `build_diagram` `clusters`, container-aware `auto_layout` |
| Chronology, milestones, release roadmap | **Timeline / Row** | `auto_layout` (`mode: "row"` or `"column"`), `arrange` (`distribute_horizontal` with fixed `gap`) |
| A vs B, pros/cons, before/after, 2×2 matrix | **Binary or Quadrant Comparison** | `auto_layout` (`mode: "comparison"` or `"grid"`, `columns: 2`), `arrange` (`match_size`) |
| One-to-many broadcast, gateway, central concept | **Hub-and-Spoke / Radial** | `auto_layout` (`mode: "radial"`) |
| Feature cards, service catalog, legend, checklist | **Uniform Grid** | `auto_layout` (`mode: "grid"`, `columns`), or `set_repeat` (`layout: "grid"`) |
| Quantitative metrics, capacity, benchmarks | **Data Dashboard** | `set_data` + `add_gauge` (`bar`, `dial`, `slots`, `line`, `area`) + `set_repeat` |
| Deep subsystem detail | **Multi-level Progressive Disclosure** | `drill_in` to keep each page at one abstraction level (System → Service → Internal Flow) |

**Section-by-section construction:** For large diagrams, build and lay out one container or logical section at a time (`auto_layout` with `container_id` or `ids`) rather than dumping 30+ elements onto one flat canvas and hoping a global re-rank fixes everything.

---

## 2. Visual Expression & Palette Discipline

- **Pick one theme & preset up front:** Use `set_theme` (`studio`, `modern`, `clean`, or `sketchy`) before adding shapes so palette colors (`accent`, `muted`, `info`, `success`, `warning`, `danger`) stay cohesive.
- **Semantic color, never decoration:** Every color should encode a real category (e.g., *compute vs storage*, *sync vs async*, *new vs existing*, *healthy vs degraded*). Limit to 1–2 accents plus neutral structure. If two colors have no distinct meaning, merge them.
- **Hierarchy by scale and weight:** Primary entry points and orchestrators should read first via larger size, stronger border/fill, or bold `font_weight`; secondary utilities and annotations stay quieter (`muted`, dashed strokes, smaller text).
- **Monochrome test:** Structure, grouping, and reading order should still be obvious in grayscale. Never rely on hue alone to separate roles.

---

## 3. Two-Stage Critique Workflow

### Stage A: Deterministic Geometry & Contrast Preflight (`check_layout`)

LLMs are strong at editorial meaning and weak at measuring subtle pixel geometry. Let `DottieKit` measure geometry deterministically first:

1. Call `check_layout` with `annotate: true` (and `profile: "general"`, `"flowchart"`, or `"architecture"`):
   - **`general`** (default): diagram-agnostic checks — text overflow, WCAG text contrast, shape overlaps, tight gaps, near-alignment, connectors cutting through shapes, label collisions, crossings without hops, almost-bound endpoints, unparented shapes inside containers.
   - **`flowchart`**: tighter connected-node spacing, stronger crossing warnings, and peer-node size drift checks.
   - **`architecture`**: emphasizes container hygiene, obstacle clearance, and page-density / `drill_in` guidance.
2. **Use independent judgment on every finding.** Not every geometric observation is a bug:
   - *Almost always fix*: `text_overflow`, `connector_through_shape`, `label_overlap`, `almost_bound`, `low_contrast`, accidental partial `shape_overlap`.
   - *Judge in context*: a small badge overlapping a card corner (`shape_overlap` ≥ 85%), intentional tight grouping in an infographic card, or asymmetric placement in a freeform sketch.
3. **Apply deterministic fixes selectively:**
   - Use **`fix_layout`** with explicit `findings: ["F1", "F3", ...]` (or specific `fixes: ["fit_text", "avoid_obstacles", "enable_hops", "snap_align", "deoverlap", "increase_spacing", "rebind", "reconcile_containers", "fix_contrast"]`). It preserves your manual layout with minimal displacement in one undo step.
   - Use **`arrange`** (`align_*`, `distribute_*`, `match_*`, `fit_text`, `reroute`) for surgical polish on specific `ids`.
   - Use **`auto_layout`** (`layered`, `tidy`, `grid`, `row`, `column`, `comparison`, `radial`) only when you want a full or container-scoped structural arrangement.

### Stage B: Editorial Visual Review (`export_png`)

Once deterministic geometry is clean, inspect `export_png` as a human reader and apply five editorial tests:

1. **Layout first, meaning second:** Does whitespace frame logical groups cleanly, or do boxes crowd borders and fight for attention?
2. **The Isomorphism Test:** If you erased all text labels, would the spatial arrangement alone still convey the flow, hierarchy, or comparison?
3. **The 10-Second Test:** Can a reader identify the entry point, primary path, and key outcome/store within 10 seconds?
4. **The Education / Specificity Test:** Do labels teach concrete details (real endpoints, payloads, protocols, capacities, decisions) instead of generic placeholders ("Service A", "Database", "Process")?
5. **Abstraction-Level & Legend Audit:**
   - Are two abstraction levels mixed on one page (e.g., org-wide context + low-level DB tables)? Split deeper detail into a `drill_in` sub-page.
   - Are external systems visually distinct from internal components?
   - Are there orphan shapes or unexplained line styles/colors that need a concise legend (`add_legend`)?
   - Will text sizes and line weights remain legible when exported or embedded in docs/slides?

---

## 4. Command Reference

| Task | MCP Tool | CLI | Script (`dottie.*`) |
| --- | --- | --- | --- |
| Preflight critique + highlight PNG | `check_layout` (`annotate: true`) | `dottie check file.dottie --annotate review.png` | `dottie.checkLayout({profile})` |
| Deterministic selective auto-fix | `fix_layout` (`findings` / `fixes`) | `dottie check file.dottie --fix` | `dottie.fixLayout({findings, fixes})` |
| Surgical align / distribute / match / reroute | `arrange` (`op`, `ids`, `gap`) | — | `dottie.arrange(op, ids, {gap})` |
| Full or scoped layout (7 modes) | `auto_layout` (`mode`, `rank_gap`, `node_gap`, `ids`, `container_id`) | `dottie layout file.dottie --mode ...` | `dottie.layout({mode, ...})` |
