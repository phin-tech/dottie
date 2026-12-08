// <dottie-player>: plays a .dottie file in the page, drawn live from its source, with play, scrub, scenes, keys and
// reduced motion. Dottie's HTML export is this player with the drawing compiled in (Exporter.player).
//
//   <script type="module" src="https://…/dottie-player.js"></script>
//   <dottie-player src="tour.dottie"></dottie-player>
//
// Attributes: src (a .dottie URL), page (name or 1-based number, default the first), at (seconds: show that
// moment as a still), clean (draw without the sketchy look), no-controls, no-autoplay, no-loop, label (the
// accessible name). The file can also be inline: <dottie-player><script type="application/json">{…}</script>.
//
// Clickable elements (`click` in the file, or a `link` to another page) play their scene, open their link or show
// that page, by mouse or keyboard, and set or flip the page's variables, which show and hide the elements with a
// `when` without touching the playhead. Each click first fires a cancelable `action` event with the element and
// what it does, so a page can handle it itself; a change of variables then fires `state`. A looping scene
// (`loop` on a marker) plays round until a click or next/back leaves it, instead of stopping.
//
// A drawing of several pages: `history` gives each page shown through a link its own address (`#` and the page's
// name), so the browser's Back and Forward go between them and a link can open any page; a `page` event fires each
// time the page shown changes. `links` (JSON: the id of an element a link points at, to the web page that shows it)
// is for a drawing exported one page per file: a link to another page then goes to that file.

import { addFonts, usedFonts } from "./fonts.ts";
import { CLICK_STYLE, type Click, buttonLabel, clickTargets, hasHover, hovered, partsOf } from "./clicks.ts";
import { type DottieFile, type Page, type RGBA, clampTime, luminance, parseDottie } from "./model.ts";
import { Path, fmt, rotate } from "./path.ts";
import { Expansions, buttonTime, expandingSymbols, symbolTable } from "./symbols.ts";
import { type Plan, plan, svgParts, unchanged } from "./svg.ts";
import { color } from "./svg-util.ts";
import { planInWorker, plansInWorker } from "./planner.ts";
import { pageTheme } from "./theme.ts";
import { applyClick, stateValues, timed, timeRegime } from "./state.ts";
import { posed, posedWithMetrics, posterTime } from "./timeline.ts";
import type { Var } from "./expression.ts";
import { logicEngine } from "./logic-loader.ts";

const WHITE: RGBA = { r: 1, g: 1, b: 1, a: 1 };

/** Finds a page by name (any case) or 1-based number; the first page when `spec` is empty or matches nothing. */
export function pageIndex(file: DottieFile, spec: string | null | undefined): number {
  const s = (spec ?? "").trim();
  if (!s) return 0;
  const byName = file.pages.findIndex((p) => p.name.toLowerCase() === s.toLowerCase());
  if (byName >= 0) return byName;
  const n = Number(s);
  return Number.isInteger(n) && n >= 1 && n <= file.pages.length ? n - 1 : 0;
}

export function withRoughness(page: Page, roughness: number): Page {
  return { ...page, elements: page.elements.map((e) => ({ ...e, style: { ...e.style, roughness } })) };
}

const STYLE = `
:host { display: block; position: relative; color: var(--dottie-ink); background: var(--dottie-page);
  font: 14px -apple-system, system-ui, sans-serif; border-radius: var(--dottie-radius, 0); }
:host([hidden]) { display: none; }
.stage { display: block; width: 100%; height: auto; }
.stage svg { display: block; width: 100%; height: auto; margin: 0 auto; }
.bar { display: flex; align-items: center; gap: 12px; padding: 8px 12px 12px; max-width: 560px; margin: 0 auto; box-sizing: border-box; }
.bar[hidden] { display: none; }
button { font: inherit; color: inherit; background: none; border: 1.5px solid currentColor; border-radius: 6px;
  width: 34px; height: 30px; cursor: pointer; flex: none; padding: 0; }
button:focus-visible, input:focus-visible { outline: 2px solid currentColor; outline-offset: 2px; }
input[type=range] { flex: 1; min-width: 60px; accent-color: currentColor; }
output { font-variant-numeric: tabular-nums; min-width: 4.5em; text-align: right; }
.scene { min-width: 0; flex: 0 1 auto; text-align: center; font-weight: 600; white-space: nowrap; overflow: hidden; text-overflow: ellipsis; }
.error { padding: 16px; font-family: ui-monospace, Menlo, monospace; white-space: pre-wrap; }
${CLICK_STYLE}`;

/** Plays one page of a Dottie file into an element: the engine behind <dottie-player>, usable on its own. */
export class Playback {
  readonly page: Page;
  readonly plan: Plan;
  readonly scenes: number[];
  readonly sceneNames: string[];
  readonly sceneCaptions: (string | null)[];
  /** Whether each scene loops (Marker.loop). */
  readonly sceneLoops: boolean[];
  /** The page's variables now: their starting values until clicks change them. */
  state: Record<string, Var>;
  /** When the variables last changed (performance.now() milliseconds): backlog piles up from then (ADR 0003). */
  stateSince = typeof performance === "undefined" ? 0 : performance.now();
  /** A still (the `at` attribute): backlog is drawn for the page time, not the wall clock. */
  still = false;
  /** What each queue held when the variables last changed, which it drains from (FrameMetrics.carry). */
  carried: Record<string, number> = {};

  /** How fast it plays: 1 is the timeline's own pace. */
  private pace = 1;
  /** Which of the page's conditions on `time` held when last drawn (`timeRegime`); null before the first frame. */
  private regime: string | null = null;

  /** Seconds of the page played since the variables last changed, or null for a still. */
  sinceChange(now = typeof performance === "undefined" ? 0 : performance.now()): number | null {
    return this.still || typeof performance === "undefined" ? null : (now - this.stateSince) / 1000 * this.pace;
  }

  get speed(): number { return this.pace; }
  /** Plays `v` times as fast (0.1...16), keeping the time since the state changed. */
  set speed(v: number) {
    const next = Math.min(Math.max(Number.isFinite(v) && v > 0 ? v : 1, 0.1), 16);
    if (typeof performance !== "undefined") {
      const now = performance.now();
      this.stateSince = now - (now - this.stateSince) * this.pace / next;
    }
    this.pace = next;
  }

  /** The state changed: what each queue and gauge holds now carries over, and backlog counts from here. */
  carryOver(state: Record<string, Var> = this.state): void {
    this.carried = posedWithMetrics(this.page, clampTime(this.last.t), state, this.sinceChange(), this.carried).metrics.carry;
    this.stateSince = typeof performance === "undefined" ? 0 : performance.now();
  }
  readonly background: RGBA;
  readonly ink: RGBA;
  /** What clicking each clickable element does, by element id. */
  readonly clicks: Map<string, Click>;
  /** Copies of symbols that play through once when clicked (playback "click"), by id, with their clip's length. */
  readonly replays = new Map<string, number>();
  /** When each replaying copy was clicked (performance.now() milliseconds). */
  private replayStarts = new Map<string, number>();
  private hoverIDs: Set<string>;
  private labels = new Map<string, string>();
  /** Each drawn part of a clickable copy, to that copy's id; and each copy's parts in drawing order. */
  private owner = new Map<string, string>();
  private partsOfOwner = new Map<string, string[]>();
  /** The moments of the button copies' over, down and hit states. */
  private overTimes = new Map<string, number>();
  private downTimes = new Map<string, number>();
  private hitTimes = new Map<string, number>();
  last: { t: number; i: number } = { t: 0, i: 0 };
  private svg: SVGSVGElement;
  private groups = new Map<string, { g: SVGGElement; markup: string }>();
  private order: string[] = [];
  frame = -1;
  onFrame: ((frame: number) => void) | null = null;

  /** `file` is the drawing `page` belongs to, so links to its other pages are clickable; `hrefs`, the web pages that
   * show the elements links point at, for pages that aren't in it (clickTargets). */
  constructor(page: Page, into: Element, options: { clean?: boolean; file?: DottieFile; hrefs?: Record<string, string> } = {}) {
    this.page = options.clean ? cleanCopy(page) : page;
    addFonts(usedFonts(this.page));
    this.plan = plan(this.page);
    this.clicks = clickTargets(page, options.file, options.hrefs);
    const table = symbolTable(this.page);
    for (const e of this.page.elements) {
      const s = e.kind === "symbol" && e.symbol !== null ? table.get(e.symbol) : undefined;
      if (!s) continue;
      if (s.button === true) {
        for (const [state, times] of [["over", this.overTimes], ["down", this.downTimes], ["hit", this.hitTimes]] as const) {
          const at = buttonTime(s, state);
          if (at !== null) times.set(e.id, at);
        }
      } else if (e.playback === "click" && (s.timeline?.duration ?? 0) > 0) {
        this.replays.set(e.id, s.timeline!.duration);
      }
    }
    const clickable = new Set([...this.clicks.keys(), ...this.replays.keys()]);
    this.hoverIDs = new Set(this.page.elements.filter((e) => clickable.has(e.id) && e.kind !== "symbol" && hasHover(e)).map((e) => e.id));
    const instances = new Set(this.page.elements.filter((e) => clickable.has(e.id) && e.kind === "symbol").map((e) => e.id));
    for (const e of this.page.elements) {
      if (!clickable.has(e.id)) continue;
      this.labels.set(e.id, buttonLabel(e, e.symbol !== null ? table.get(e.symbol)?.name : undefined));
      if (e.kind !== "symbol") this.owner.set(e.id, e.id);
    }
    for (const [part, id] of partsOf(this.page, instances)) this.owner.set(part, id);
    for (const [part, id] of this.owner) this.partsOfOwner.set(id, [...(this.partsOfOwner.get(id) ?? []), part]);
    const near = (t: number): number => {
      let best = 0;
      this.plan.times.forEach((x, i) => { if (Math.abs(x - t) < Math.abs(this.plan.times[best] - t)) best = i; });
      return best;
    };
    this.scenes = (page.timeline?.markers ?? []).map((m) => near(m.t));
    this.sceneNames = (page.timeline?.markers ?? []).map((m) => m.name);
    this.sceneCaptions = (page.timeline?.markers ?? []).map((m) => m.caption ?? null);
    this.sceneLoops = (page.timeline?.markers ?? []).map((m) => m.loop === true);
    this.state = { ...(page.variables ?? {}) };
    const theme = pageTheme(page);
    this.background = theme?.background ?? WHITE;
    this.ink = theme?.ink ?? { r: 0.12, g: 0.12, b: 0.13, a: 1 };
    const ns = "http://www.w3.org/2000/svg";
    this.svg = document.createElementNS(ns, "svg");
    this.svg.setAttribute("width", fmt(this.plan.size.width));
    this.svg.setAttribute("height", fmt(this.plan.size.height));
    // As large as the drawing at 1:1, smaller to fit.
    this.svg.style.maxWidth = `${Math.ceil(this.plan.size.width)}px`;
    into.replaceChildren(this.svg);
  }

  get frameCount(): number { return this.plan.times.length; }
  get posterFrame(): number {
    const t = posterTime(this.page);
    let best = 0;
    this.plan.times.forEach((x, i) => { if (Math.abs(x - t) < Math.abs(this.plan.times[best] - t)) best = i; });
    return best;
  }

  /** Draws frame `i`, replacing only the pieces whose markup changed since the last frame. */
  show(i: number): void {
    const n = this.frameCount;
    i = ((i % n) + n) % n;
    // When a condition on `time` starts or stops holding, the scenario changes as it does when a click changes it
    // (ADR 0008): queues and gauges carry over from the last frame drawn.
    const regime = timeRegime(this.page, stateValues(this.page, timed(this.page, this.state, this.plan.times[i])));
    if (this.regime !== null && regime !== this.regime && !this.still) this.carryOver();
    this.regime = regime;
    this.drawAt(this.plan.times[i], i);
    this.frame = i;
    this.onFrame?.(i);
  }

  /** Starts copy `id` replaying from `at` (performance.now() milliseconds; earlier to start partway). */
  replay(id: string, at: number): void { if (this.replays.has(id)) this.replayStarts.set(id, at); }

  /** Whether a copy is still playing through after a click. */
  replaying(now = performance.now()): boolean {
    for (const [id, start] of this.replayStarts) if (now - start < (this.replays.get(id) ?? 0) * 1000) return true;
    return false;
  }

  /** Draws the last moment drawn again, for copies replaying while the page stands still. */
  redraw(): void { this.drawAt(this.last.t, this.last.i); }

  /** Draws the moment `t` (seconds) in the frame-`i` view. */
  drawAt(t: number, i = 0): void {
    this.last = { t, i };
    const r = this.plan.rects[Math.min(i, this.plan.rects.length - 1)];
    const now = typeof performance === "undefined" ? 0 : performance.now();
    const times = new Map<string, number>();
    for (const [id, start] of this.replayStarts) times.set(id, Math.min((now - start) / 1000, this.replays.get(id) ?? 0));
    const tc = clampTime(t);
    // Backlog piles up for as long as the state has held; a still (no performance clock) draws the page time.
    const pose = posed(this.page, tc, this.state, this.sinceChange(now), this.carried);
    // The over, down and hit passes reuse what every other copy made here.
    const made = new Expansions(pose, tc, true);
    const frame = expandingSymbols(pose, tc, true, times, made);
    const { parts } = svgParts(frame, this.background, r);
    const owned = (m: Map<string, string>, parts: { key: string; markup: string }[]) => {
      for (const p of parts) if (this.owner.has(p.key)) m.set(p.key, p.markup);
      return m;
    };
    // A state is drawn only for the copies that have it.
    // Only those copies' parts are drawn again; the rest of the page is there for them to connect to.
    const state = (st: Map<string, number>) => st.size === 0 ? new Map<string, string>()
      : owned(new Map(), svgParts(expandingSymbols(pose, tc, true, new Map([...times, ...st]), made), this.background, r, false,
        (key) => st.has(this.owner.get(key) ?? "")).parts);
    // A clickable shape with a hover look holds both, a button its over and down states, and the stylesheet shows one.
    const hover = this.hoverIDs.size === 0 ? new Map<string, string>()
      : owned(new Map(), svgParts(hovered(frame, this.hoverIDs), this.background, r, false, (key) => this.hoverIDs.has(key)).parts);
    const over = state(this.overTimes), down = state(this.downTimes), hit = state(this.hitTimes);
    const normal = owned(new Map(), parts);
    // Each clickable owner becomes one part, where its first piece is drawn.
    const merged: { key: string; markup: string; button?: boolean }[] = [];
    const done = new Set<string>();
    for (const p of parts) {
      const o = this.owner.get(p.key);
      if (o === undefined) { merged.push(p); continue; }
      if (done.has(o)) continue;
      done.add(o);
      merged.push(this.buttonPart(o, normal, hover, over, down, hit, pose));
    }
    this.svg.setAttribute("viewBox", `${fmt(r.x)} ${fmt(r.y)} ${fmt(r.width)} ${fmt(r.height)}`);
    const ns = "http://www.w3.org/2000/svg";
    const keys = merged.map((p) => p.key);
    for (const p of merged) {
      const markup = p.markup;
      const have = this.groups.get(p.key);
      if (have) {
        if (have.markup !== markup) { have.g.innerHTML = markup; have.markup = markup; }
        if (p.button !== undefined) have.g.classList.toggle("dottie-b", p.button);
      } else {
        const g = document.createElementNS(ns, "g") as SVGGElement;
        g.innerHTML = markup;
        // The group stays from frame to frame, so keyboard focus on it does too.
        if (p.button !== undefined) {
          g.setAttribute("class", p.button ? "dottie-a dottie-b" : "dottie-a");
          g.setAttribute("data-a", p.key);
          g.setAttribute("tabindex", "0");
          g.setAttribute("role", "button");
          g.setAttribute("aria-label", this.labels.get(p.key) ?? "");
        }
        this.groups.set(p.key, { g, markup });
      }
    }
    const live = new Set(keys);
    for (const [k, v] of this.groups) if (!live.has(k)) { v.g.remove(); this.groups.delete(k); }
    if (keys.length !== this.order.length || keys.some((k, j) => k !== this.order[j])) {
      // Only what is new or out of place moves, so a group with keyboard focus keeps it while others come and go.
      let at: ChildNode | null = this.svg.firstChild;
      for (const k of keys) {
        const g = this.groups.get(k)!.g;
        if (g === at) at = at.nextSibling;
        else this.svg.insertBefore(g, at);
      }
      while (at) { const next: ChildNode | null = at.nextSibling; at.remove(); at = next; }
      this.order = keys;
    }
  }

  /** What a clickable owner draws as: its normal look, and its hover, over and down looks where they differ. A
   * symbol's copy keeps its drawing out of the pointer's way and takes clicks on a layer above: its hit state drawn
   * invisibly, or its frame. `button` is whether it has a down look (the stylesheet nudges the others). */
  private buttonPart(o: string, normal: Map<string, string>, hover: Map<string, string>, over: Map<string, string>,
    down: Map<string, string>, hit: Map<string, string>, pose: Page): { key: string; markup: string; button: boolean } {
    const keys = this.partsOfOwner.get(o) ?? [o];
    const join = (m: Map<string, string>): string | null => { const s = keys.map((k) => m.get(k) ?? "").join(""); return s === "" ? null : s; };
    const base = join(normal) ?? "";
    const instance = pose.elements.find((e) => e.id === o && e.kind === "symbol");
    const overLook = instance ? join(over) : join(hover);
    const downLook = instance ? join(down) : null;
    const shownOver = overLook !== null && overLook !== base ? overLook : null;
    const shownDown = downLook !== null && downLook !== (overLook ?? base) ? downLook : null;
    if (!instance && shownOver === null) return { key: o, markup: base, button: false };
    const still = instance ? ` pointer-events="none"` : "";
    let m = `<g class="dottie-n"${still}>\n${base}</g>\n`;
    if (shownOver !== null) m += `<g class="dottie-h"${still}>\n${shownOver}</g>\n`;
    if (shownDown !== null) m += `<g class="dottie-d"${still}>\n${shownDown}</g>\n`;
    if (instance) {
      const h = join(hit);
      if (h !== null) m += `<g class="dottie-hit" opacity="0" pointer-events="all">\n${h}</g>\n`;
      else {
        const c = { x: instance.x + instance.width / 2, y: instance.y + instance.height / 2 }, a = instance.rotation ?? 0;
        const corners = [[instance.x, instance.y], [instance.x + instance.width, instance.y], [instance.x + instance.width, instance.y + instance.height],
          [instance.x, instance.y + instance.height]].map(([x, y]) => rotate({ x, y }, c, a));
        const path = new Path().moveTo(corners[0]).lineTo(corners[1]).lineTo(corners[2]).lineTo(corners[3]).close();
        m += `<path class="dottie-hit" d="${path.data()}" fill="none" stroke="none" pointer-events="all"/>\n`;
      }
    }
    return { key: o, markup: m, button: shownDown !== null };
  }

  /** The scene frame `i` is in, or -1 before the first. */
  sceneAt(i: number): number {
    let s = -1;
    this.scenes.forEach((f, j) => { if (f <= i) s = j; });
    return s;
  }

  /** The frame after scene `s`'s last: the next scene's, or the frame count after the last scene. */
  sceneEnd(s: number): number {
    return this.scenes.find((f, j) => j > s && f > this.scenes[s]) ?? this.frameCount;
  }

  /** Where playing goes from frame `i`, and whether it stops there: on into a looping scene, round to the start of
   * the looping scene `i` ends, or a stop at a scene or the end (`loops`: whether the timeline loops at its end). */
  step(i: number, loops: boolean): { frame: number; stop: boolean } {
    const next = i + 1;
    const s = this.sceneAt(i);
    if (s >= 0 && this.sceneLoops[s] && next >= this.sceneEnd(s)) return { frame: this.scenes[s], stop: false };
    if (next >= this.frameCount) return { frame: 0, stop: !loops || this.scenes.length > 0 };
    const entered = this.scenes.indexOf(next);
    return { frame: next, stop: entered >= 0 && !this.sceneLoops[entered] };
  }
}

const cleanCopies = new WeakMap<Page, { fields: Page; page: Page }>();

/** `page` drawn precisely, the same copy each time it is asked for while the page is unchanged (so its plan is
 * made once). */
function cleanCopy(page: Page): Page {
  const hit = cleanCopies.get(page);
  if (hit && unchanged(page, hit.fields)) return hit.page;
  const clean = withRoughness(page, 0);
  cleanCopies.set(page, { fields: { ...page }, page: clean });
  return clean;
}

/** HTMLElement where there is a DOM; a stand-in elsewhere, so the library still loads in Node (to render SVG). */
const ElementBase: typeof HTMLElement = typeof HTMLElement === "undefined" ? (class {} as unknown as typeof HTMLElement) : HTMLElement;

export class DottiePlayer extends ElementBase {
  static observedAttributes = ["src", "page", "at", "clean", "no-controls", "label", "allow-logic", "history", "links", "speed"];

  file: DottieFile | null = null;
  playback: Playback | null = null;
  private root: ShadowRoot;
  private stage: HTMLDivElement;
  private bar: HTMLDivElement;
  private playButton: HTMLButtonElement;
  private scrub: HTMLInputElement;
  private time: HTMLOutputElement;
  private sceneLabel: HTMLOutputElement;
  private prev: HTMLButtonElement;
  private speedButton: HTMLButtonElement;
  private pace = 1;
  private next: HTMLButtonElement;
  private playing = false;
  private last = 0;
  private acc = 0;
  private raf = 0;
  private replayRaf = 0;
  private loadToken = 0;
  /** Counts mounts, so a plan that comes back from a worker after a newer one is dropped. */
  private mountToken = 0;
  /** The time a still shows; null while the drawing is animated. */
  private stillTime: number | null = null;
  private visible = true;
  private observer: IntersectionObserver | null = null;
  /** The page last shown, so `page` fires only when it changes. */
  private shownPage: Page | null = null;
  private readonly onPopState = (): void => { if (this.file) this.mount(); };

  constructor() {
    super();
    this.root = this.attachShadow({ mode: "open" });
    this.root.innerHTML = `<style>${STYLE}</style><div class="stage" part="stage" role="img"></div>
<div class="bar" part="controls" hidden>
<button class="play" aria-label="Play">▶</button>
<button class="prev" aria-label="Previous scene" hidden>⏮</button>
<output class="scene" hidden></output>
<button class="next" aria-label="Next scene" hidden>⏭</button>
<input class="scrub" type="range" min="0" max="0" value="0" aria-label="Frame">
<output class="time">0.0s</output>
<button class="speed" aria-label="Speed">1×</button>
</div>`;
    const q = <T extends Element>(s: string) => this.root.querySelector(s) as T;
    this.stage = q(".stage");
    this.bar = q(".bar");
    this.playButton = q(".play");
    this.scrub = q(".scrub");
    this.time = q(".time");
    this.sceneLabel = q(".scene");
    this.prev = q(".prev");
    this.next = q(".next");
    this.playButton.onclick = () => {
      const p = this.playback;
      if (p && !this.playing && p.scenes.length && p.frame >= p.frameCount - 1) p.show(0);
      this.setPlaying(!this.playing);
    };
    this.scrub.oninput = () => { this.setPlaying(false); this.playback?.show(Number(this.scrub.value)); };
    this.next.onclick = () => this.nextScene();
    this.speedButton = q(".speed");
    this.speedButton.onclick = () => {
      const steps = [0.5, 1, 2, 4, 8];
      const at = steps.findIndex((s) => s >= this.speed - 1e-9);
      this.speed = steps[(at + 1) % steps.length];
    };
    this.prev.onclick = () => this.prevScene();
    this.stage.addEventListener("click", (e) => {
      const b = clickable(e.target);
      if (b) this.activate(b.getAttribute("data-a") ?? "");
    });
    this.addEventListener("keydown", (e) => this.key(e));
  }

  connectedCallback(): void {
    if (!this.hasAttribute("tabindex")) this.tabIndex = 0;
    if ("IntersectionObserver" in window) {
      this.observer = new IntersectionObserver((entries) => { this.visible = entries.some((e) => e.isIntersecting); this.schedule(); });
      this.observer.observe(this);
    }
    if (this.hasAttribute("history")) window.addEventListener("popstate", this.onPopState);
    void this.load();
  }

  disconnectedCallback(): void {
    cancelAnimationFrame(this.raf);
    this.raf = 0;
    this.observer?.disconnect();
    window.removeEventListener("popstate", this.onPopState);
  }

  attributeChangedCallback(name: string, old: string | null, value: string | null): void {
    if (old === value || !this.isConnected) return;
    if (name === "history") {
      if (value === null) window.removeEventListener("popstate", this.onPopState);
      else window.addEventListener("popstate", this.onPopState);
    }
    if (name === "src") void this.load();
    else if (name === "speed") this.speed = Number(value ?? 1);
    else if (name === "label") this.stage.setAttribute("aria-label", value ?? "");
    else if (this.file) this.mount();
  }

  /** Loads from `src`, or from an inline JSON script child. */
  async load(): Promise<void> {
    const token = ++this.loadToken;
    try {
      let text: string;
      const src = this.getAttribute("src");
      if (src) {
        const res = await fetch(src);
        if (!res.ok) throw new Error(`${src}: ${res.status} ${res.statusText}`);
        text = await res.text();
      } else {
        const inline = this.querySelector('script[type="application/json"], script[type="application/vnd.dottie+json"]');
        if (!inline) return;
        text = inline.textContent ?? "";
      }
      if (token !== this.loadToken) return;
      this.showFile(parseDottie(text));
    } catch (err) {
      if (token !== this.loadToken) return;
      // The drawing that was showing stops, and its controls go with it.
      this.setPlaying(false);
      cancelAnimationFrame(this.raf);
      cancelAnimationFrame(this.replayRaf);
      this.raf = 0;
      this.replayRaf = 0;
      this.playback = null;
      this.file = null;
      this.mountToken++;
      this.stillTime = null;
      this.bar.hidden = true;
      this.stage.innerHTML = "";
      const box = document.createElement("div");
      box.className = "error";
      box.textContent = `Couldn't show this drawing: ${(err as Error).message}`;
      this.stage.append(box);
      this.dispatchEvent(new CustomEvent("error", { detail: err }));
    }
  }

  /** Shows an already-parsed file. */
  setFile(file: DottieFile): void {
    // A load still in flight would otherwise replace this file when it lands.
    this.loadToken++;
    this.showFile(file);
  }

  private showFile(file: DottieFile): void {
    this.file = file;
    this.shownPage = null;
    for (const w of file.warnings) console.warn(`dottie-player: ${w}`);
    this.mount(() => this.dispatchEvent(new CustomEvent("load", { detail: { file } })));
  }

  /** Shows the file's page; then `mounted`. A big animation is planned in a worker first (planner.ts), and what was
   * showing stays until it is ready; a newer mount, file or failed load in the meantime wins. */
  private mount(mounted?: () => void): void {
    const file = this.file!;
    const page = file.pages[this.addressedPage(file) ?? pageIndex(file, this.getAttribute("page"))];
    const clean = this.hasAttribute("clean");
    const token = ++this.mountToken;
    const shown = clean ? cleanCopy(page) : page;
    if (!plansInWorker(shown)) { this.mountPage(file, page, clean); mounted?.(); return; }
    void planInWorker(shown).then(() => {
      if (token !== this.mountToken || this.file !== file) return;
      this.mountPage(file, page, clean);
      mounted?.();
    });
  }

  /** With `history`, the page the address names after its `#` (by name, any case), if it names one. */
  private addressedPage(file: DottieFile): number | null {
    if (!this.hasAttribute("history") || typeof location === "undefined" || location.hash.length < 2) return null;
    let name: string;
    try { name = decodeURIComponent(location.hash.slice(1)); } catch { return null; }
    const i = file.pages.findIndex((p) => p.name.toLowerCase() === name.toLowerCase());
    return i >= 0 ? i : null;
  }

  /** The `links` attribute read: element id to web page, the pages that can't be named left out. */
  private hrefs(): Record<string, string> | undefined {
    const raw = this.getAttribute("links");
    if (!raw) return undefined;
    let v: unknown;
    try { v = JSON.parse(raw); } catch { console.warn("dottie-player: links isn't JSON"); return undefined; }
    if (v === null || typeof v !== "object" || Array.isArray(v)) return undefined;
    return v as Record<string, string>;
  }

  private mountPage(file: DottieFile, page: Page, clean: boolean): void {
    const p = new Playback(page, this.stage, { clean, file, hrefs: this.hrefs() });
    p.still = this.hasAttribute("at");
    p.speed = this.pace;
    this.playback = p;
    if (this.shownPage !== page) {
      const first = this.shownPage === null;
      this.shownPage = page;
      // After this mount has drawn, so a listener sees the new page.
      queueMicrotask(() => this.dispatchEvent(new CustomEvent("page", { detail: { index: file.pages.indexOf(page), name: page.name, first } })));
    }
    this.style.setProperty("--dottie-page", color(p.background));
    this.style.setProperty("--dottie-ink", color(p.ink));
    // Controls follow the drawing's page color, not the surrounding site's light or dark scheme.
    this.style.colorScheme = luminance(p.background) < 0.5 ? "dark" : "light";
    this.stage.setAttribute("aria-label", this.getAttribute("label") ?? page.name);
    const at = this.getAttribute("at");
    const animated = page.timeline !== null && p.frameCount > 1 && at === null;
    this.bar.hidden = !animated || this.hasAttribute("no-controls");
    const scenes = p.scenes.length > 0;
    this.prev.hidden = this.next.hidden = this.sceneLabel.hidden = !scenes;
    this.scrub.max = String(p.frameCount - 1);
    p.onFrame = (i) => {
      this.scrub.value = String(i);
      this.time.textContent = `${p.plan.times[i].toFixed(1)}s`;
      if (scenes) { const s = p.sceneAt(i); this.sceneLabel.textContent = s < 0 ? "" : (p.sceneCaptions[s] ?? p.sceneNames[s]); }
      this.dispatchEvent(new CustomEvent("frame", { detail: { frame: i, time: p.plan.times[i] } }));
    };
    if (!animated) {
      const i = at !== null ? nearest(p, Number(at) || 0) : p.posterFrame;
      this.stillTime = at !== null ? Number(at) || 0 : posterTime(page);
      p.drawAt(this.stillTime, i);
      p.frame = i;
      this.setPlaying(false);
      return;
    }
    this.stillTime = null;
    p.show(0);
    const reduced = typeof matchMedia === "function" && matchMedia("(prefers-reduced-motion: reduce)").matches;
    if (reduced) { p.show(p.posterFrame); this.setPlaying(false); return; }
    this.setPlaying(!this.hasAttribute("no-autoplay") && (!p.scenes.includes(0) || p.sceneLoops[p.scenes.indexOf(0)]));
  }

  // MARK: Playback

  get paused(): boolean { return !this.playing; }
  /** The moment shown: a still's own time (its `at`, or the poster), else the current frame's. */
  get currentTime(): number {
    const p = this.playback;
    if (p && this.stillTime !== null) return this.stillTime;
    return p && p.frame >= 0 ? p.plan.times[p.frame] : 0;
  }
  set currentTime(t: number) { const p = this.playback; if (p) { this.setPlaying(false); p.show(nearest(p, t)); } }
  get duration(): number { return this.playback?.page.timeline?.duration ?? 0; }

  play(): void { this.setPlaying(true); }
  pause(): void { this.setPlaying(false); }

  /** Plays on to the next scene (from the start after the last). Out of a looping scene it jumps to the next. */
  nextScene(): void {
    const p = this.playback;
    if (!p) return;
    const s = p.sceneAt(p.frame);
    if (s >= 0 && p.sceneLoops[s]) p.show(s + 1 < p.scenes.length ? p.scenes[s + 1] : 0);
    else if (p.frame >= p.frameCount - 1) p.show(0);
    this.setPlaying(true);
  }

  /** Back to the start of this scene, or the one before if already there. */
  prevScene(): void {
    const p = this.playback;
    if (!p) return;
    let s = p.sceneAt(p.frame);
    if (s >= 0 && p.scenes[s] === p.frame) s -= 1;
    this.setPlaying(false);
    p.show(s >= 0 ? p.scenes[s] : 0);
  }

  /** Does what clicking element `id` does: jumps to its scene and plays on to the next (with reduced motion, or in a
   * still, straight to where that stops), opens its link in a new tab, or shows its page. */
  activate(id: string): void {
    const p = this.playback;
    const click = p?.clicks.get(id);
    const replay = p?.replays.has(id) ?? false;
    if (!p || (!click && !replay)) return;
    const detail = { element: id, ...(click ?? {}), ...(replay ? { replay: true } : {}) };
    if (!this.dispatchEvent(new CustomEvent("action", { detail, cancelable: true }))) return;
    const reduced = typeof matchMedia === "function" && matchMedia("(prefers-reduced-motion: reduce)").matches;
    if (replay) {
      // With reduced motion the clip jumps to its end.
      const now = performance.now();
      p.replay(id, reduced ? now - p.replays.get(id)! * 1000 : now);
      p.redraw();
      this.scheduleReplay();
    }
    if (!click) return;
    if (click.run && p.page.logic && this.hasAttribute("allow-logic")) {
      // Logic the page may run (ADR 0007): in its sandbox, on this click alone; a failure leaves the state as it was.
      this.runLogic(click.run, id, click.reset === true);
    } else if (click.set || click.toggle || click.reset) {
      this.setState(applyClick({ scene: null, url: null, set: click.set ?? null, toggle: click.toggle ?? null, reset: click.reset ?? null },
        p.state, p.page.variables ?? {}));
    }
    if ("state" in click) return;
    if ("url" in click) {
      if (/^(https?:|mailto:)/i.test(click.url)) window.open(click.url, "_blank", "noopener");
    } else if ("page" in click) {
      const target = this.file?.pages[click.page];
      if (this.hasAttribute("history") && target) {
        // The address names the page, so Back comes here again; `page` stays the page to start on.
        history.pushState(null, "", "#" + encodeURIComponent(target.name));
        this.mount();
      } else {
        this.setAttribute("page", String(click.page + 1));
      }
    } else if ("href" in click) {
      // A page of the drawing exported on its own: going there, in this tab, so Back returns.
      location.assign(click.href);
    } else if (click.scene >= 0 && click.scene < p.scenes.length) {
      if (reduced || this.hasAttribute("at") || p.frameCount < 2) {
        this.setPlaying(false);
        // A looping scene rests where it starts; another where playing it would stop.
        p.show(p.sceneLoops[click.scene] ? p.scenes[click.scene]
          : click.scene + 1 < p.scenes.length ? p.scenes[click.scene + 1] : p.frameCount - 1);
      } else {
        p.show(p.scenes[click.scene]);
        this.setPlaying(true);
      }
    }
  }

  /** Runs handler `handler` from the page's logic for a click on `id` (DottieDocument.clicked). Clicks take turns, so
   * each handler sees the state the one before left. */
  private logicQueue: Promise<void> = Promise.resolve();
  private runLogic(handler: string, id: string, reset: boolean): void {
    const p = this.playback;
    if (!p) return;
    const e = p.page.elements.find((x) => x.id === id);
    const s = p.sceneAt(p.frame);
    const event = { id, anchor: e?.anchor ?? null, text: e?.text?.split("\n")[0] ?? null, time: this.currentTime,
      scene: s < 0 ? null : p.sceneNames[s] };
    this.logicQueue = this.logicQueue.then(async () => {
      const engine = await logicEngine();
      const now = this.playback;
      if (!now || now !== p || !now.page.logic) return;
      let start = now.state;
      if (reset) { start = {}; for (const k of Object.keys(now.state)) start[k] = false; Object.assign(start, now.page.variables ?? {}); }
      const r = engine.runLogic(now.page.logic, handler, start, event);
      if (r.ok) this.setState({ ...start, ...r.set });
      else this.dispatchEvent(new CustomEvent("logicerror", { detail: { element: id, handler, error: r.error } }));
    }).catch((err: Error) => {
      this.dispatchEvent(new CustomEvent("logicerror", { detail: { element: id, handler, error: err.message } }));
    });
  }

  /** How fast it plays (the `speed` attribute, and the speed button): 1 is the timeline's pace. */
  get speed(): number { return this.pace; }
  set speed(v: number) {
    this.pace = Math.min(Math.max(Number.isFinite(v) && v > 0 ? v : 1, 0.1), 16);
    if (this.playback) this.playback.speed = this.pace;
    const label = (this.pace < 1 ? String(this.pace).replace(/^0/, "") : String(this.pace)) + "×";
    this.speedButton.textContent = label;
    this.speedButton.setAttribute("aria-label", `Speed ${label}`);
  }

  /** The page's variables now. */
  get variables(): Record<string, Var> { return { ...(this.playback?.state ?? {}) }; }

  /** Gives the page's variables these values (the others keep theirs), redraws, and fires `state`. */
  setState(values: Record<string, Var>): void {
    const p = this.playback;
    if (!p) return;
    const next = { ...p.state, ...values };
    if (Object.keys(next).every((k) => next[k] === p.state[k])) return;
    // The queues as they stand carry over, so a backlog drains from where it got to.
    p.carryOver();
    p.state = next;
    p.redraw();
    this.dispatchEvent(new CustomEvent("state", { detail: { variables: { ...next } } }));
  }

  /** Redraws, while the page itself stands still, as long as a clicked copy is playing through. */
  private scheduleReplay(): void {
    if (this.replayRaf) return;
    const step = () => {
      this.replayRaf = 0;
      const p = this.playback;
      if (!p || !this.isConnected) return;
      if (!this.playing) p.redraw();
      if (p.replaying()) this.replayRaf = requestAnimationFrame(step);
      else if (!this.playing) p.redraw();
    };
    this.replayRaf = requestAnimationFrame(step);
  }

  private setPlaying(on: boolean): void {
    const p = this.playback;
    this.playing = on && !!p && p.frameCount > 1 && p.page.timeline !== null;
    this.playButton.textContent = this.playing ? "❚❚" : "▶";
    this.playButton.setAttribute("aria-label", this.playing ? "Pause" : "Play");
    this.last = 0;
    this.acc = 0;
    this.schedule();
  }

  private schedule(): void {
    if (this.playing && this.visible && !this.raf && this.isConnected) this.raf = requestAnimationFrame((now) => this.tick(now));
  }

  /** Steps whole frames at the timeline's rate; with scenes, playing stops at each one and at the end, except that a
   * looping scene plays round (Playback.step). */
  private tick(now: number): void {
    this.raf = 0;
    const p = this.playback;
    if (!this.playing || !p) return;
    const step = 1000 / (p.page.timeline?.fps ?? 12);
    if (this.last) this.acc += Math.min(now - this.last, 1000) * this.pace;
    this.last = now;
    let advanced = false;
    while (this.playing && this.acc >= step) {
      this.acc -= step;
      const { frame, stop } = p.step(p.frame, !this.hasAttribute("no-loop"));
      if (stop && frame === 0 && p.frame + 1 >= p.frameCount) { this.setPlaying(false); break; }
      p.frame = frame;
      advanced = true;
      if (stop) { this.setPlaying(false); break; }
    }
    if (advanced) p.show(p.frame);
    if (this.playing && !this.visible) this.last = 0;
    this.schedule();
  }

  private key(e: KeyboardEvent): void {
    const p = this.playback;
    // From inside the shadow root the event's target is this element; the path has what really has focus.
    const target = e.composedPath()[0];
    const b = clickable(target);
    if (p && b && (e.key === "Enter" || e.key === " ")) { e.preventDefault(); this.activate(b.getAttribute("data-a") ?? ""); return; }
    if (!p || p.page.timeline === null || p.frameCount <= 1 || this.hasAttribute("at")) return;
    if (target === this.scrub && e.key !== " ") return;
    const scenes = p.scenes.length > 0;
    let handled = true;
    if (e.key === " ") scenes ? (this.playing ? this.setPlaying(false) : this.nextScene()) : this.setPlaying(!this.playing);
    else if (e.key === "ArrowRight") { if (scenes) this.nextScene(); else { this.setPlaying(false); p.show(p.frame + 1); } }
    else if (e.key === "ArrowLeft") { if (scenes) this.prevScene(); else { this.setPlaying(false); p.show(p.frame - 1); } }
    else if (e.key === ".") { this.setPlaying(false); p.show(p.frame + 1); }
    else if (e.key === ",") { this.setPlaying(false); p.show(p.frame - 1); }
    else handled = false;
    if (handled) e.preventDefault();
  }
}

/** The clickable element an event happened in, if any. */
function clickable(target: EventTarget | null): globalThis.Element | null {
  const el = target as globalThis.Element | null;
  return el && typeof el.closest === "function" ? el.closest(".dottie-a") : null;
}

function nearest(p: Playback, t: number): number {
  let best = 0;
  p.plan.times.forEach((x, i) => { if (Math.abs(x - t) < Math.abs(p.plan.times[best] - t)) best = i; });
  return best;
}

/** Registers <dottie-player> (or another tag name) once. */
export function definePlayer(tag = "dottie-player"): void {
  if (typeof customElements !== "undefined" && !customElements.get(tag)) customElements.define(tag, class extends DottiePlayer {});
}
