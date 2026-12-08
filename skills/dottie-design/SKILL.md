---
name: dottie-design
description: Interactive system design and architecture review in Dottie's Design mode. Use when designing a system interactively with a user in Dottie, building multi-level drill-down architecture diagrams, or addressing comments pinned on a Dottie canvas.
---

# Interactive System Design in Dottie

Run a live, visual architecture session side-by-side with the user in Dottie's **Design** mode (`⇧⌘D`). You draw and evolve multi-level diagrams over `dottie-mcp`; the user clicks through sub-pages and pins Figma-style comments to shapes or dragged regions.

## Session Loop

1. **Open the canvas live.** Call `open_document` on the `.dottie` file (or work against `path: "current"` if already open) so every edit appears immediately as an undoable step.
2. **Draw the overview first.** Use `build_diagram` for the top-level architecture (5–10 nodes: actors, services, stores, queues) and call `export_png` to verify every label and arrow reads cleanly before moving on. For repeated infrastructure — N database shards, worker pods, availability zones, or regional replicas — draw one prototype shape with `{index + 1}` (or `{col}` from `set_data`) and attach `set_repeat` (`count` or `data`, `layout: "row" | "column" | "grid"`), so scaling a fleet or updating capacity numbers is one edit instead of N manual boxes.
3. **Link deeper levels with `drill_in`.** Give complex subsystems their own sub-pages with `drill_in` (pass `nodes` and `edges` directly to create and populate a sub-page in one step; it adds the title and `←` back button automatically so Dottie's breadcrumb bar works). Keep each page to one abstraction level (System → Service → Internal Flow) rather than crowding page 1.
4. **Pin your own questions and assumptions.** Use `add_comment` to attach design assumptions, trade-offs, or open questions directly to a shape or region on the canvas instead of leaving them buried in chat. Pass `options` (and optional `multi_select: true`) for structured multiple-choice questions, or omit `options` for open-ended questions (`intent: "question"`, `status: "open"`). They appear both as canvas pins and in the user's running Threads & Questions drawer.
5. **Listen for feedback.** Tell the user to switch Dottie to **Design** mode (`⇧⌘D`) and call `wait_for_comments` (default `timeout: 90`, max `110`). By default it returns any submitted comment still open so nothing sent while you were busy is missed, and it survives app restarts. If the user asks you to check comments directly, call `list_comments` instead.
6. **Address every open comment in the batch:**
   - **Explain / Question**: Reply directly in the pin thread with concise Markdown via `reply_comment` (`status: "answered"`).
   - **Drill down**: Call `drill_in` (with `nodes` and `edges` to build in one step), verify with `export_png`, and call `reply_comment` with `linked_page` set to the new page's name so the user gets a one-click jump pill.
   - **Change**: Apply the edits live (`update_element`, `add_shape`, `add_connector`, `add_container`, `run_script`), verify with `export_png`, and reply via `reply_comment` summarizing the change (`status: "resolved"` when complete, or `"answered"` if you want confirmation).
   - **Region & lasso comments**: Treat all elements listed under `Target region` or `Target lasso` as the scope of the request.
7. **Keep a companion Markdown doc in sync.** Keep the canvas scannable (boxes, arrows, short labels, brief callouts) and put dense setup checklists, IAM/Helm/config details, invariants, and architectural decisions in a companion Markdown file (e.g. `DESIGN.md` or `PLAN.md` in the repo). Update that Markdown file alongside the diagram after each round so the user can read, edit, or annotate the written plan in their own editor or review tool.
8. **Loop until done.** Once every open comment in the batch is answered or resolved, call `wait_for_comments` again (replied threads move off `"open"`, so they won't come back; pass `since` only if you want to skip earlier open submissions).

## Tool Reference

| Tool | Purpose |
| --- | --- |
| `drill_in` | Create/link a child page for a shape (optionally with `nodes` and `edges` in one step) |
| `add_comment` | Pin an agent question, assumption, or note directly to a shape, region, or point |
| `list_comments` | Fetch open/all/resolved comment threads plus file path, active page, and selection |
| `wait_for_comments` | Non-blocking wait (default 90s, max 110s) for submitted open comments (`Agent listening` indicator) |
| `reply_comment` | Post a Markdown reply into a pin thread; pass `linked_page` for a clickable jump pill |
| `resolve_comment` | Mark a thread resolved (`resolved: true`) or reopen it (`resolved: false`) |
| `set_data` / `set_repeat` | Attach a numeric table and repeat a prototype shape across rows or a count (shards, pods, replicas, benchmark bars) |

For general diagramming, styling, animations, and exports, see `skills/dottie/SKILL.md`.
