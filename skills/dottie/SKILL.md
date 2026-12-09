---
name: dottie
description: Draw, edit, animate and export diagrams with Dottie, the Mac app for sketchy or clean diagrams stored as .dottie files, through its MCP server, its `dottie` command-line tool or its JavaScript scripting. Use when asked to draw a diagram or flowchart in Dottie, change or animate a .dottie file, render one to PNG, SVG, PDF, GIF, MP4, Lottie or HTML, or put one on a web page.
---

# Drawing with Dottie

Dottie draws diagrams that look hand-drawn (sketchy) or precise (clean), stored as `.dottie` JSON files. Agents work
on them three ways:

- **The MCP server** (`dottie` tools: `build_diagram`, `export_png`, …) edits drawings, live in the app's window when
  the file is open there. This is the main way.
- **The `dottie` command** renders drawings and Mermaid flowcharts to images, animations and web pages.
- **Scripts**: one JavaScript program, run by the MCP tool `run_script`, makes many computed edits in one step.

## Connecting the MCP server

If the `dottie` MCP tools are already available, skip this. Otherwise Dottie must be installed
(`brew install --cask phin-tech/tap/dottie`, macOS 14 or later), and the server is the `dottie-mcp` inside the app:

```sh
claude mcp add dottie -- /Applications/Dottie.app/Contents/Helpers/dottie-mcp
```

Other MCP clients take the JSON snippet in Dottie ▸ Settings ▸ MCP. The client loads servers when it starts, so the
user restarts their session before the tools appear. Until then, the command line still renders (below).

## Drawing a diagram

1. **Pick the file.** Every tool takes an absolute `path` ending in `.dottie`. When the user wants to watch, call
   `open_document` first: each change then appears in the window and is undoable with ⌘Z. Without the app open,
   the tools edit the file directly.
2. **Choose the structure and lay it out.** Match the layout to the concept (not everything is a flowchart — see
   `references/layout-and-critique.md`): use `build_diagram` for ranked flowcharts/DAGs, `add_container` (with `lanes`)
   for architecture tiers/swimlanes, `auto_layout` (`mode: layered | tidy | grid | row | column | comparison | radial`,
   with `rank_gap`, `node_gap`, `ids`, or `container_id`) for structured or scoped arrangement, or `import_mermaid` for
   Mermaid flowcharts. `sketchy: false` gives the clean look.
3. **Run deterministic preflight first.** Call `check_layout` (`profile: "general" | "flowchart" | "architecture"`,
   `annotate: true`) to catch text overflow, WCAG contrast issues, shape overlaps, tight gaps, near-alignment, connectors
   cutting through shapes, label collisions, crossings without hops, almost-bound endpoints, and container hygiene —
   with exact pixel measurements and an optional highlighted PNG (`F1`/`F2` badges). Use independent judgment to
   separate real bugs from intentional placement (e.g. a corner badge), then cherry-pick deterministic fixes with
   `fix_layout` (`findings: ["F1", ...]`) or polish selections with `arrange` (`align_*`, `distribute_*`, `match_*`,
   `fit_text`, `reroute`).
4. **Inspect visually and refine.** Call `export_png` to review hierarchy, whitespace, and storytelling (isomorphism
   test, 10-second test, abstraction level — see `references/layout-and-critique.md`). For a quick look at a big page,
   `max_width: 800` keeps the image small and `elements: "compact"` the element map; `include_image: false` with an
   `out_path` saves the PNG and returns only its path, size and map. `list_elements` gives the ids that `update_element`,
   `delete_element` and `add_connector` take. An arrow that cuts through a shape can be routed around it with `waypoints`
   or `avoid: true` on an elbow connector, and `hops: true` puts a small arc where it crosses an arrow beneath it. The
   diagram is done when `check_layout` is clean on real issues and the latest PNG reads cleanly at a glance.

Loops, conditions and bulk edits (a grid of boxes, restyling everything labelled "TODO", a fan-out from one node)
go in one `run_script` program rather than many tool calls; it runs as one undo step and nothing applies if it
throws. `script_api` documents the `dottie` object it uses.

For handwritten text, pass `font` to `build_diagram`, `import_mermaid`, `add_shape`, `add_connector` or
`update_element` (with `font_size`, `font_weight`, `italic`, `letter_spacing`, `text_align`, `rich_text`): Inter (clean modern sans), JetBrains Mono (clean monospace), Caveat (quick pen; it runs small, so give it 22 or more), Patrick Hand (neat print) or
Architects Daughter (draftsman's caps). Those three travel with every export. Any other name is a font installed on
the Mac, which exports name but don't carry, so prefer the bundled ones for anything shared.

A label takes its shape's or arrow's `stroke` color unless you give it `text_color` (hex; `""` follows the stroke
again). Setting `stroke` on `update_element` recolors the label too, so pass both to color them apart.

More of the MCP tools, by purpose:

| For | Tools |
| --- | --- |
| Layout, preflight critique, and auto-fix | `check_layout` (geometry/contrast audit + `annotate: true` highlight PNG), `fix_layout` (selective deterministic fixes), `arrange` (`align_*`, `distribute_*`, `match_*`, `fit_text`, `reroute`), `auto_layout` (`layered`, `tidy`, `grid`, `row`, `column`, `comparison`, `radial`; container-aware & scopeable) |
| Pages, and drilling in from one to another | `list_pages`, `add_page`, `rename_page`, `drill_in` |
| Containers and swimlanes | `add_container` (a titled box that holds shapes and moves them; `lanes` for a swimlane), `parent` on `add_shape` / `update_element` |
| Theme and palette | `set_theme` (including `studio` theme and `preset: "modern"\|"clean"\|"sketchy"`); any color argument also takes a palette name (`accent`, `muted`, `danger`, `warning`, `success`, `info`, or the page's own), and shapes colored by name follow the palette when it changes |
| Modern styling | `corner_radius` (rounded rectangles & rounded elbow bends), `font_weight` (`regular`\|`medium`\|`semibold`\|`bold`), `italic`, `letter_spacing` (-4 to 24pt tracking), `text_align` (`left`\|`center`\|`right`), `shadow` (`subtle`\|`card`\|`lifted`), `rich_text: true` (`**bold**`, `*italic*`, `[text](color)`), and `mid_head` / `mid_head_position` (directional chevrons along connectors) |
| Stencils (flowchart symbols, icons, imported SVG sets) and pictures | `list_stencils`, `add_stencil`, `add_image` |
| Symbols, defined once and placed many times | `make_symbol`, `place_symbol` |
| Extension shapes and commands | `list_extensions`, `add_shape` with `extension`, `run_command` |
| Interactive pages: traffic, data and states | `add_flow`, `set_data`, `set_states`, `set_repeat`, `define_state`, `add_override`, `set_variable`, `add_gauge`; worked examples in `script_api` `example` |
| Controls for an interactive page | `add_button`, `add_choice`, `add_reset`, `add_legend` |
| Exports, and checking an interactive page | `export_svg`, `export_mermaid`, `export_animation`, `simulate` |
| Design mode comments (interactive Q&A and review) | `list_comments`, `reply_comment`, `resolve_comment`, `wait_for_comments` — see `skills/dottie-design/SKILL.md` for the full interactive system-design loop |

## Animating

Any page can move. Most animations come from a few tools:

- `animate_build`: the page builds itself in the order its arrows connect shapes.
- `add_transition`: an entrance, exit or emphasis for chosen shapes (pop, grow, wipe, draw, fade, pulse, …).
- `send_packet`: a dot, or a labelled pill such as `POST /orders`, travels along a connector.
- `set_camera` and `add_scene`: pan and zoom across a large diagram, and stop at named scenes; the HTML export then
  steps through the scenes like slides. `loop: true` makes a scene play round instead of stopping; `caption` states
  the beat's claim (`{caption}` in text) and `focus` highlights chosen elements while dimming the rest.
- `add_keyframe` and `set_timeline` for anything else, and `clear_animation` to start over.

### Showing how a system behaves

Dottie presents systems; it doesn't simulate them. A diagram that keeps looping and reacts to clicks ("take
us-east-1 down while traffic keeps flowing", "what happens to the queue in a traffic spike") is built from a few
pieces, each a picture of an idea rather than a forecast: pick numbers that make the story read clearly. The
quickest start is a worked example: `script_api` with `example` (`region-failover`, `queue-workers`, `aws-outage`),
or the resources `dottie://examples/<name>`. Run one with `run_script` on an empty page, then adapt it.

1. **Where traffic goes.** `add_flow` sends steady traffic from a shape to the first of its destinations it can reach
   (`to: [east, west]` fails over), routed afresh every frame over the connectors drawn. The route is the cheapest by
   connector `cost` (1 each, so fewest hops, unless set): give the main path a lower cost than a backup. To split
   traffic, add one flow per destination, each with its own `color`; with `spread: true`, a flow whose first
   destination is down shares its packets across the others, keeping its color so you can see where it went.
2. **How much.** `add_flow` `volume`, and `capacity` (and a shape's `delay`) on `update_element`. Flows fill their
   cheapest route in page order (earlier flows first); what doesn't fit takes the next route, and what fits nowhere is
   backlog, piled at the shape in front of the bottleneck (a queue in front of busy workers, a hub in front of a full
   lane), or at the nearest shape marked `queue: true` before it (SQS in front of workers and their table). The
   pile grows while the scenario lasts and drains, as packets, when there's room again. A flow's `overrides:
   [{when: "spike", volume: 12}]` changes its volume per scenario, so a spike is one flow; `style: "crowd"` (with optional
   `width`) draws dense jittered small marks batched into one path. `add_gauge` shows a metric (load, throughput, backlog, depth, transit, backup, …) or a `series: "table.col"` from `set_data` as a
   number, bar, dial, `slots` (a square per unit of capacity, in each flow's color), `line` or `area` history chart.
   `set_data` attaches numeric CSV or `{columns, rows}` tables read by `series(table.col, x?)` and `step(table.col, x?)`;
   `set_states` gives an element autonomous state transitions (`{initial, rules: [{from?, to, when?, after?}]}`) read by `state(name)`, `state(target, name)` and `{state}` in labels;
   `set_repeat` repeats one prototype shape from a `data` table or fixed `count` (in a `row`, `column`, `grid`, or by expressions over row columns, `index` and `time`).
   On a page with a timeline, conditions, flow volumes and `{…}` text can read `time`, the timeline's seconds, so a
   scenario unfolds by itself as the page plays: `volume: "clamp((time - 15) * 180, 0, 3400)"` ramps a flow,
   `{when: "time >= 20", volume: 900}` steps it, an override's `to` reroutes it (its queue drains there), and text
   `{clock(time * 20 + 13 * 3600)}` shows a time of day.
3. **States.** `define_state` describes one variable at once: what it takes `down` (faded, traffic goes round it),
   `hide`s, `show`s, `dim`s or `restyle`s (including `cost`, `capacity` and `delay`), connectors whose `send_packet`
   packets `reroute`, and which clicks flip it (`toggled_by`). `add_override` adds one change to one element under
   a condition; a condition can compare a metric by anchor, like `load(workers) >= 0.9`, or the element's own
   (`load >= 1`); `add_alarm` puts that on many elements at once, so whatever is saturated turns red. Capacity
   overrides holding together take the tightest.
4. **Controls.** `add_choice` for exclusive scenarios (one variable per option, named `<name>_<option>` with the
   option's capitals kept), `add_button` for one switch with a pressed look, `add_reset` to go back to the start, and
   `add_legend` to hide and show each flow. Controls take `after` (an element to sit right of) instead of x and y,
   gauges take `near` (right, left, above or below their target), and `add_group` frames a region or account. A row of choice buttons (1×, 2×, 3× traffic, each adding a flow with a
   `when`) stands in for a slider.
5. **Check it.** Edit tools end with **Warnings** when the wiring looks wrong: a condition reading a variable nothing
   sets (usually a typo; it suggests the right name), a metric comparison or gauge pointing at nothing.
   `list_elements` lists each variable with what reads it and which clicks change it. `simulate` with steps like
   `{"click": "spike"}`, `{"wait": 1}`, `{"metrics": true}` and `{"snapshot": true}` plays it as the player would.

Traps: `update_element`/`dottie.update` with `overrides` replaces the whole list (use `add_override` /
`dottie.addOverride` to add one); conditions are case-sensitive; flows are placed in page order, so the first flow
gets capacity first.

Lower level: `set_variable`, `update_element` with `click_toggle` / `click_set`, and `when` on shapes, connectors and
packets (`"down"`, `"!down"`). Variables can be numbers: `set_variable` with `value: 0`, a click that counts with
`click_set: {"count": "count + 1"}` or cycles with `"(stage + 1) % 3"`, conditions like `"count >= 3"`, and labels
that show a value, `"Clicked {count} times"`. For logic those can't say, `set_logic` gives the page JavaScript
handlers (`function next(state, click) { return { stage: (state.stage + 1) % 3 }; }`) and `update_element`
`click_run: "next"` runs one; keep a `click_set` too, which is what the click does where logic isn't allowed.
Handlers are sealed (no Date, Math.random, timers or network) and run only on clicks; `simulate` runs them, and
`export_animation` with `allow_logic: true` lets the exported page run them. Exports show the starting values; the HTML export and `<dottie-player>` change them on
click without stopping.

Check an interactive page before calling it done; you can't click the HTML export yourself. `simulate` plays it as
the player would: give it steps like `{"click": "east"}`, `{"wait": 2}` and `{"snapshot": true}`, and it reports the
time, the scene, the variables and what their conditions hide after each, with a PNG per snapshot. A
`{"routes": true}` step lists each flow's ways at that moment (destination, connectors with ids, share, cost), so
you can check that traffic in each state takes the path you meant and not a status-return edge. Give it
`record_path` (`.mp4`, `.gif` or `.png`) to also write the whole run as a looping video, for a README or slides where
the page can't be clicked; end the steps with a wait so the last click's result shows. `export_png` and
`export_svg` take `state: {"down": true}` to draw one state, and `export_animation` takes it as starting values.

`export_animation` writes a GIF, animated PNG, MP4, Lottie JSON or a playable HTML page, or with `.png` a still of
the poster frame. For a drawing people drill into (an overview page whose shapes `link` to a shape on a detail page;
`drill_in` sets each one up, with a page, a title and a way back), `pages: "all"` writes every page into one `.html`, where a click on such a shape shows its page and Back goes back,
and `pages: "split"` writes a folder with `index.html` for the first page and a linked file for each other page.
Neither needs an animation. Watch the GIF before calling
an animation finished: timing that reads well in a description often runs too fast or overlaps.

## The command line

`dottie` comes with the app (Homebrew links it; otherwise Dottie ▸ Settings ▸ Command Line). `dottie --help` lists
everything. The common calls:

```sh
dottie render diagram.dottie -o diagram.png        # or .svg .pdf .gif .apng .mp4 .json (Lottie) .html .js .mmd
dottie render diagram.dottie --clean -p "Page 2"   # a precise look; a page by name or number
dottie render flow.mmd -o flow.svg                 # a Mermaid flowchart, laid out and drawn
dottie inspect diagram.dottie                      # every element's resolved frame and connector route, as JSON
dottie check diagram.dottie --annotate review.png  # preflight layout & contrast critique with highlighted PNG
dottie check diagram.dottie --fix                  # apply safe deterministic layout fixes in place
dottie layout diagram.dottie --mode tidy           # minimal-displacement tidy (or layered|grid|row|column|comparison|radial)
dottie render diagram.dottie --state down -o down.png   # the page with variable down true
dottie render diagram.dottie --all-pages -o site.html  # every page, linked, Back goes back
dottie render diagram.dottie --split -o site/        # a web page per page: site/index.html, site/details.html
dottie simulate diagram.dottie --click east --wait 2 --snapshot after.png   # play it as the web player would
dottie simulate diagram.dottie --wait 1 --click east --wait 3 --record east.mp4   # a video of that run
dottie script-types ./types                        # dottie.d.ts, the types of the scripting API
```

With the drawing open in the app, `render` and `inspect` read the app's copy, so MCP edits show up before the file
is saved; `--disk` reads the saved file instead.

## On a web page

`dottie render diagram.dottie -f js` writes one script holding the drawing and the player: `<script
src="diagram.js"></script>` plays it where the tag is. To play `.dottie` files directly, a page loads dottie.js and
uses `<dottie-player src="diagram.dottie">`; https://dottie.phin.tech/dottie-js/ has its attributes, events and the
npm package.

## Custom MCP tool scripts

Users can expose their own publishing or diagram workflows as MCP tools in `dottie-mcp` by placing scripts in
`~/Library/Application Support/Dottie/MCPTools` (managed in **Dottie ▸ Settings ▸ MCP ▸ Custom tool scripts**, or
overridden with `DOTTIE_MCP_TOOLS`).

- **Executable scripts** (`.sh`, `.py`, binaries, or `#!/usr/bin/env …` `.js` scripts with `chmod +x`): run as a
  subprocess with `DOTTIE_SNAPSHOT_PATH` (a temporary `.dottie` snapshot including unsaved live edits),
  `DOTTIE_FILE_PATH`, `DOTTIE_PAGE`, `DOTTIE_CLI` (the bundled `dottie-cli`), `DOTTIE_TOOL_NAME`,
  `DOTTIE_ARGS_JSON`, `DOTTIE_PARAMS_JSON`, `DOTTIE_PARAM_<NAME>`, and a JSON payload on `stdin`.
- **Dottie JS scripts** (plain `.js` files): run in JavaScriptCore against the target document (`path`/`page`) as one
  undoable step, reading any tool arguments from `dottie.params`.
- **Optional metadata**: declare tool name, description, timeout, and parameters using header comments (`@mcp-name`,
  `@mcp-description`, `@mcp-kind`, `@mcp-timeout`, `@mcp-takes-document`, `@mcp-param name:type[!] [=default] desc`,
  or a `@mcp { ... } @mcp-end` JSON block) or a `<script>.json` / `<stem>.json` sidecar file. Types: `string`,
  `number`, `integer`, `boolean`, `array`, `object`, or `enum(a,b,c)`.

## Extensions

New shapes, commands and drawing tools written in JavaScript are extensions; the `dottie-extension` skill covers
writing one (`npx skills add phin-tech/dottie --skill dottie-extension`).
