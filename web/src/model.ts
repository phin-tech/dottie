// The .dottie format, read the way DottieKit reads it: the same defaults, clamps, filters and sorting, so a
// damaged or hand-written file means the same thing in both. Anything dottie.js doesn't know (a newer kind,
// fill or field) is kept and reported through `warnings` instead of failing the whole file.

import type { Var } from "./expression.ts";
import { isName } from "./state.ts";
import { resolvingPalette } from "./theme.ts";

export interface RGBA { r: number; g: number; b: number; a: number }
export type FillStyle = "solid" | "hachure" | "crossHatch" | "grid";
export type DashStyle = "solid" | "dashed" | "dotted";
export type FontWeight = "regular" | "medium" | "semibold" | "bold";
export type ShadowStyle = "none" | "subtle" | "card" | "lifted";
export type TextAlign = "left" | "center" | "right";
export type ElementKind = "rectangle" | "ellipse" | "diamond" | "text" | "connector" | "freehand" | "path" | "note" | "image" | "symbol";
export type SymbolPlayback = "loop" | "once" | "still" | "click";
export type Port = "top" | "right" | "bottom" | "left";
export type Routing = "straight" | "curved" | "elbow";
export type Arrowhead = "none" | "arrow" | "triangle" | "dot" | "bar";
export type Ease = "linear" | "easeIn" | "easeOut" | "easeInOut" | "hold" | "spring" | "bounce" | "elastic";

export interface Style {
  stroke: RGBA;
  fill: RGBA;
  fillStyle: FillStyle;
  strokeWidth: number;
  dash: DashStyle;
  roughness: number;
  bowing: number;
  fontSize: number;
  /** The font text is set in: null is Helvetica Neue, else a bundled handwriting font or one of the viewer's own. */
  font: string | null;
  gridSize: number | null;
  opacity: number | null;
  /** How far into its dash pattern a dashed or dotted line starts; marching ants set it on every frame. */
  dashOffset: number | null;
  /** The color of a shape's or connector's label; null follows `stroke`. Text boxes and notes ignore it. */
  textColor: RGBA | null;
  /** Which colors are palette colors, by name (ADR 0005); set from the page's palette when it is read. */
  named?: ColorNames | null;
  /** Corner radius in points for rectangles (and elbow connector bends); null or 0 is sharp corners. */
  cornerRadius?: number | null;
  /** Weight of text and labels; null is regular. */
  fontWeight?: FontWeight | null;
  /** Whether text and labels are italic; null is false. */
  italic?: boolean | null;
  /** Soft elevation shadow for shapes; null is none. */
  shadow?: ShadowStyle | null;
  /** When true, text and labels parse lightweight inline formatting (**bold**, *italic*, [text](color)). */
  richText?: boolean | null;
  /** Extra tracking between characters in points; null or 0 is normal. */
  letterSpacing?: number | null;
  /** Horizontal alignment for text boxes and shape labels; null is left for text boxes and center for labels. */
  textAlign?: TextAlign | null;
}

/** What a click gives a variable (ClickValue): a value, or an expression over the state before the click. */
export type ClickValue = Var | string;

/** Palette names for an element's colors (Theme.swift's ColorNames). */
export interface ColorNames { fill: string | null; stroke: string | null; textColor: string | null }
/** A named color in a theme's palette. */
export interface PaletteColor { name: string; color: RGBA }
/** A theme made in the drawing (CustomTheme): it takes the place of the page's `theme`. */
export interface CustomTheme { name: string; background: RGBA; ink: RGBA; palette: PaletteColor[]; base: string | null }

/** `portIndex` pins the end to one of the bound element's `ports`, and wins over `port`. */
export interface Endpoint { elementID: string | null; port: Port | null; portIndex?: number | null; x: number; y: number }
/** The shape an extension generated a path with. Read-only here: nothing runs in dottie.js. */
export interface ExtensionRef { id: string; shape: string; version: string; params: Record<string, number | boolean | string> }

export interface ConnectorData {
  start: Endpoint;
  end: Endpoint;
  routing: Routing;
  startHead: Arrowhead;
  endHead: Arrowhead;
  /** Optional arrowhead drawn along the connector body; null is none. */
  midHead?: Arrowhead | null;
  /** Where along the connector's arc length (0...1) midHead sits; null is 0.5. */
  midHeadPosition?: number | null;
  /** Bends on the canvas the line passes through, start to end. */
  waypoints: StrokePoint[] | null;
  /** Hops where the line crosses a connector drawn beneath it. */
  hops: boolean | null;
  /** An elbow line goes round the shapes in its way instead of through them (elbow.ts). */
  avoid?: boolean | null;
  /** What a flow's traffic pays to take this connector (ADR 0002); null is 1. */
  cost: number | null;
}

export interface PathSubpath { closed: boolean; coords: number[] }
export interface StrokePoint { x: number; y: number }
export interface EmbeddedImage { data: string; format: string }
/** What clicking an element does in a played drawing: a scene to jump to and play on from, or a link; and page
 * variables to set and flip (ClickAction.set, .toggle), which change what shows without touching the playhead. */
export interface ClickAction {
  scene: string | null; url: string | null; set: Record<string, ClickValue> | null; toggle: string[] | null;
  /** Puts every page variable back to its starting value first. */
  reset?: boolean | null;
  /** A handler in the page's `logic` to run (ADR 0007); where logic may not run, `set` and `toggle` stand in. */
  run?: string | null;
}
/** How a clickable element looks under the pointer or with keyboard focus; null keeps its own. */
/** A change to an element while `when` holds (StateOverride): a field left null keeps the element's own. */
export interface StateOverride {
  when: string;
  stroke: RGBA | null; fill: RGBA | null; textColor: RGBA | null;
  /** Multiplies the element's opacity. */
  opacity: number | null;
  strokeWidth: number | null;
  dash: DashStyle | null;
  text: string | null;
  /** Connector ids (uppercase) to the connectors a following element takes instead. */
  reroute: Record<string, string> | null;
  /** Still drawn, but carries no flow traffic. */
  offline: boolean | null;
  /** A connector's cost for flow traffic meanwhile. */
  cost: number | null;
  /** Its capacity and delay meanwhile (ADR 0003). */
  capacity: number | null;
  delay: number | null;
}

export interface HoverLook { stroke: RGBA | null; fill: RGBA | null; opacity: number | null }

export interface Element {
  id: string;
  /** A kind dottie.js doesn't know is kept as written and drawn as a labelled placeholder. */
  kind: ElementKind | string;
  x: number; y: number; width: number; height: number;
  style: Style;
  seed: number;
  layerID: string;
  text: string | null;
  connector: ConnectorData | null;
  groupID: string | null;
  points: StrokePoint[] | null;
  path: number[] | null;
  subpaths: PathSubpath[] | null;
  evenOdd: boolean | null;
  rotation: number | null;
  link: string | null;
  /** Where the element links outside the drawing (Element.url): a web address, or another drawing. Only web
   * addresses are followed here (`webLink`). */
  url: string | null;
  anchor: string | null;
  click: ClickAction | null;
  hover: HoverLook | null;
  /** A condition on the page's variables: drawn only while it holds (Element.when; see state.ts). */
  when: string | null;
  /** Changes to the element while a condition holds, in order (Element.overrides; see state.ts). */
  overrides: StateOverride[] | null;
  /** For a `symbol` element: the page's symbol it shows, how it plays it, and from how far in. */
  symbol: string | null;
  playback: SymbolPlayback | null;
  offset: number | null;
  /** For a `symbol` element: its values for the symbol's parameters (Element.args). */
  args: Record<string, string> | null;
  /** Base64 bytes; an empty `data` is a picture that couldn't be found (drawn crossed out). */
  image: EmbeddedImage | null;
  reveal: number | null;
  /** For an extension shape: connection points and label box, normalized to the frame. */
  ports?: { x: number; y: number }[] | null;
  labelRect?: { x: number; y: number; width: number; height: number } | null;
  extension?: ExtensionRef | null;
  /** The most flow volume it carries, and a shape's delay in seconds (ADR 0003). */
  capacity?: number | null;
  delay?: number | null;
  /** A shape that is a queue: backlog waits at the nearest one before whatever is full. */
  queue?: boolean | null;
  /** The container this element is in (ADR 0006). */
  containerID?: string | null;
  /** On a rectangle: it's a container. Its title band is its `labelRect`, kept by the app, so drawing needs nothing more. */
  container?: { fixed: boolean | null; lanes: "rows" | "columns" | null } | null;
  /** Shows a metric or data series; drawn as plain paths and a label when the page is posed (metrics.ts). */
  gauge?: Gauge | null;
  /** Autonomous per-element state machine (ADR 0009). */
  states?: ElementStates | null;
  /** Repeats this element from a page `data` table or fixed `count` (ADR 0009). */
  repeat?: ElementRepeat | null;
}

/** Repeats a prototype element from a page `data` table or fixed `count` (ElementRepeat, ADR 0009). */
export interface ElementRepeat {
  data: string | null;
  count: number | null;
  layout: "row" | "column" | "grid" | null;
  gap: number | null;
  columns: number | null;
  x: string | null;
  y: string | null;
  width: string | null;
  height: string | null;
  opacity: string | null;
  when: string | null;
}

/** One transition of an element's autonomous state machine (StateRule, ADR 0009). */
export interface StateRule {
  from: string | null;
  to: string;
  when: string | null;
  after: number | null;
}

/** Autonomous per-element state machine (ElementStates, ADR 0009). */
export interface ElementStates {
  initial: string;
  rules: StateRule[];
}

/** A named numeric data table on a page (DataTable, ADR 0009). */
export interface DataTable {
  columns: string[];
  rows: number[][];
}

/** A metric or data series shown in an element's frame (Gauge, ADRs 0003, 0009). */
export interface Gauge {
  metric: string;
  of: string;
  series?: string | null;
  max: number | null;
  warn: number | null;
  alarm: number | null;
  style: "number" | "bar" | "dial" | "slots" | "line" | "area" | null;
  label: string | null;
}

export interface Layer { id: string; name: string; visible: boolean; locked: boolean }

export interface Keyframe {
  t: number;
  x?: number; y?: number; width?: number; height?: number;
  rotation?: number;
  strokeWidth?: number;
  stroke?: RGBA; fill?: RGBA;
  visible?: boolean;
  reveal?: number;
  opacity?: number;
  ease?: Ease;
}

export interface Follow {
  path: string;
  start: number; end: number;
  ease: Ease | null;
  reverse: boolean | null;
  orient: boolean | null;
  laps: number | null;
}

export interface Repeat { start: number; end: number; count: number | null }

export interface Track {
  element: string;
  keys: Keyframe[];
  boil: boolean | null;
  follow: Follow[] | null;
  repeats: Repeat[] | null;
  /** Marching ants: points per second the dashes travel (Track.march). */
  march: number | null;
}

export interface CameraKey { t: number; x: number; y: number; width: number; height: number; ease: Ease | null }
/** A scene; `loop` plays it round until something leaves it, instead of stopping on it (Marker.loop). */
export interface Marker {
  t: number;
  name: string;
  loop: boolean | null;
  caption?: string | null;
  focus?: string[] | null;
}

export interface Timeline {
  fps: number;
  duration: number;
  boil: number | null;
  settle: boolean | null;
  poster: number | null;
  tracks: Track[];
  camera: CameraKey[] | null;
  markers: Marker[] | null;
}

export interface Page {
  id: string;
  name: string;
  layers: Layer[];
  elements: Element[];
  theme: string | null;
  /** JavaScript defining the handlers clicks `run` (ADR 0007), run only on clicks, sealed, where allowed. */
  logic?: string | null;
  /** A theme of the page's own (ADR 0005), in place of `theme`. */
  customTheme?: CustomTheme | null;
  timeline: Timeline | null;
  symbols: Symbol[] | null;
  /** The page's variables and their starting values (DottieDocument.variables). */
  variables: Record<string, Var> | null;
  /** Traffic routed over the connectors drawn in each frame (DottieDocument.flows; see flows.ts). */
  flows: Flow[] | null;
  /** Named numeric data tables read by `series(...)`, `step(...)` and gauges (ADR 0009). */
  data?: Record<string, DataTable> | null;
}

/** Traffic from one shape to the first of `to` it can reach (Flow, ADR 0002). Numbers left null take defaults. */
export interface Flow {
  id: string;
  from: string;
  to: string[];
  every: number | null;
  speed: number | null;
  color: RGBA | null;
  size: number | null;
  when: string | null;
  /** When the first destination can't be reached, deal packets across every other one that can. */
  spread: boolean | null;
  /** How much it carries (ADR 0003): a number, or an expression of the variables and `time` worked out each frame
   * (ADR 0008); null is 1. */
  volume: number | string | null;
  /** Its volume, and destinations, while a condition holds, the last that holds winning. */
  overrides?: FlowOverride[] | null;
  /** How traffic is drawn: `packets` (default) or `crowd` (ADR 0009). */
  style?: "packets" | "crowd" | null;
  /** Lateral spread in points for `crowd` flows; null is 18. */
  width?: number | null;
}

/** A flow's volume (a number or an expression) and destinations while `when` holds (FlowOverride). */
export interface FlowOverride { when: string; volume: number | string | null; to?: string[] | null }

/** A drawing defined once on a page and placed by `symbol` elements, with its own timeline (Symbol). */
export interface Symbol {
  id: string;
  name: string;
  width: number;
  height: number;
  layers: Layer[];
  elements: Element[];
  timeline: Timeline | null;
  /** A Flash-style button: copies show its up scene; on the web, over, down and hit (Symbol.button). */
  button: boolean | null;
  /** What each copy can fill in, by name, with defaults; `{{name}}` in its text (Symbol.params). */
  params: Record<string, string> | null;
}

export interface DottieFile {
  version: number;
  pages: Page[];
  /** What was skipped or guessed while reading. Empty for a file Dottie wrote. */
  warnings: string[];
}

/** The newest file version this library was written for. Newer files still load, with a warning. */
export const SUPPORTED_VERSION = 3;
export const KINDS: readonly string[] = ["rectangle", "ellipse", "diamond", "text", "connector", "freehand", "path", "note", "image", "symbol"];
const EASES: readonly string[] = ["linear", "easeIn", "easeOut", "easeInOut", "hold", "spring", "bounce", "elastic"];

/** The fields dottie.js reads, per object; the schema test checks they're exactly the schema's. Anything else
 * in a file is newer than this version and is reported in `warnings`. */
export const KNOWN_FIELDS: Record<string, readonly string[]> = {
  file: ["version", "pages", "images"],
  page: ["id", "name", "layers", "elements", "theme", "customTheme", "logic", "guidesX", "guidesY", "guidesLocked", "timeline", "symbols", "variables", "flows", "data"],
  dataTable: ["columns", "rows"],
  flow: ["id", "from", "to", "every", "speed", "color", "size", "when", "spread", "volume", "overrides", "style", "width"],
  flowOverride: ["when", "volume", "to"],
  symbol: ["id", "name", "width", "height", "layers", "elements", "timeline", "button", "params"],
  layer: ["id", "name", "visible", "locked"],
  rgba: ["r", "g", "b", "a"],
  style: ["stroke", "fill", "fillStyle", "strokeWidth", "dash", "roughness", "bowing", "fontSize", "font", "gridSize", "opacity", "dashOffset", "textColor", "named", "cornerRadius", "fontWeight", "italic", "shadow", "richText", "letterSpacing", "textAlign"],
  colorNames: ["fill", "stroke", "textColor"],
  customTheme: ["name", "background", "ink", "palette", "base"],
  paletteColor: ["name", "color"],
  element: ["id", "kind", "x", "y", "width", "height", "style", "seed", "layerID", "text", "connector", "groupID", "points",
    "path", "subpaths", "evenOdd", "rotation", "link", "url", "anchor", "click", "hover", "when", "overrides", "symbol", "playback", "offset", "args", "image", "reveal",
    "ports", "labelRect", "extension", "capacity", "delay", "queue", "gauge", "states", "repeat", "containerID", "container"],
  elementStates: ["initial", "rules"],
  stateRule: ["from", "to", "when", "after"],
  elementRepeat: ["data", "count", "layout", "gap", "columns", "x", "y", "width", "height", "opacity", "when"],
  container: ["fixed", "lanes"],
  gauge: ["metric", "of", "series", "max", "warn", "alarm", "style", "label"],
  strokePoint: ["x", "y"],
  subpath: ["closed", "coords"],
  inlineImage: ["data", "format"],
  endpoint: ["elementID", "port", "portIndex", "x", "y"],
  extensionRef: ["id", "shape", "version", "params"],
  normalizedPoint: ["x", "y"],
  normalizedRect: ["x", "y", "width", "height"],
  connector: ["start", "end", "routing", "startHead", "endHead", "midHead", "midHeadPosition", "waypoints", "hops", "avoid", "cost"],
  waypoint: ["x", "y"],
  timeline: ["fps", "duration", "boil", "settle", "poster", "tracks", "camera", "markers"],
  track: ["element", "keys", "boil", "follow", "repeats", "march"],
  keyframe: ["t", "x", "y", "width", "height", "rotation", "strokeWidth", "stroke", "fill", "visible", "reveal", "opacity", "ease"],
  follow: ["path", "start", "end", "ease", "reverse", "orient", "laps"],
  repeat: ["start", "end", "count"],
  cameraKey: ["t", "x", "y", "width", "height", "ease"],
  marker: ["t", "name", "loop", "caption", "focus"],
  click: ["scene", "url", "set", "toggle", "reset", "run"],
  hover: ["stroke", "fill", "opacity"],
  override: ["when", "stroke", "fill", "textColor", "opacity", "strokeWidth", "dash", "text", "reroute", "offline", "cost", "capacity", "delay"],
};

export const MAX_DURATION = 3600;
/** The fastest march, points per second (Track.maxMarch). */
export const MAX_MARCH = 10_000;
export const clampMarch = (v: number | undefined): number | null =>
  v === undefined || !Number.isFinite(v) || v === 0 ? null : Math.min(Math.max(v, -MAX_MARCH), MAX_MARCH);
export const BOIL_DRAWINGS = 3;

export const black: RGBA = { r: 0.12, g: 0.12, b: 0.13, a: 1 };
export const clear: RGBA = { r: 0, g: 0, b: 0, a: 0 };
export const inkOnDark: RGBA = { r: 0.93, g: 0.93, b: 0.94, a: 1 };

export class DottieFormatError extends Error {}

type Obj = Record<string, unknown>;
const isObj = (v: unknown): v is Obj => typeof v === "object" && v !== null && !Array.isArray(v);
const num = (v: unknown): number | undefined => (typeof v === "number" && Number.isFinite(v) ? v : undefined);
const str = (v: unknown): string | undefined => (typeof v === "string" ? v : undefined);
/** A map of strings, as Swift's [String: String]; anything else in it makes it nil. */
const strings = (v: unknown): Record<string, string> | null =>
  isObj(v) && Object.values(v).every((x) => typeof x === "string") ? { ...(v as Record<string, string>) } : null;
const bool = (v: unknown): boolean | undefined => (typeof v === "boolean" ? v : undefined);
/** UUIDs compare by value in Swift; uppercase them so string comparison agrees. */
const NO_ID = "00000000-0000-0000-0000-000000000000";
const UUID = /^[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}$/;
const uuid = (v: unknown): string | undefined => (typeof v === "string" ? v.toUpperCase() : undefined);

export function clampTime(t: number): number {
  if (!Number.isFinite(t)) return t === Infinity ? MAX_DURATION : 0;
  return Math.min(Math.max(t, 0), MAX_DURATION);
}

export function clampFPS(f: number): number {
  return Number.isFinite(f) ? Math.min(Math.max(f, 1), 60) : 12;
}

/** `url` trimmed, if it is a link a page may open: http, https or mailto, as ClickAction.allowed. A drawing can
 * play on someone else's site, so nothing else (javascript:, data:) is ever followed. */
export function allowedURL(url: string): string | null {
  const u = url.trim();
  // eslint-disable-next-line no-control-regex
  if (!/^(https?:\/\/|mailto:)/i.test(u) || [...u].length <= 7 || /[\u0000-\u001f\u007f-\u009f]/.test(u)) return null;
  return u;
}

/** An element's `url`, if it is a web address (OutsideLink.webAddress); a link to another drawing gives null. */
export function webLink(url: string | null | undefined): string | null {
  return url ? allowedURL(url) : null;
}

function rgba(v: unknown): RGBA | undefined {
  if (!isObj(v)) return undefined;
  const r = num(v.r), g = num(v.g), b = num(v.b);
  if (r === undefined || g === undefined || b === undefined) return undefined;
  return { r, g, b, a: num(v.a) ?? 1 };
}

class Reader {
  warnings: string[] = [];
  private seen = new Set<string>();
  warn(message: string): void {
    if (!this.seen.has(message)) { this.seen.add(message); this.warnings.push(message); }
  }

  /** Reports fields this version doesn't read (they're ignored, as Dottie ignores them). */
  fields(v: Obj, kind: string): void {
    const known = KNOWN_FIELDS[kind];
    for (const k of Object.keys(v)) if (!known.includes(k)) this.warn(`Unknown field "${k}" on ${kind}, ignored`);
  }

  style(v: unknown): Style {
    const s = isObj(v) ? v : {};
    this.fields(s, "style");
    const fillStyle = str(s.fillStyle) ?? "solid";
    const dash = str(s.dash) ?? "solid";
    if (!["solid", "hachure", "crossHatch", "grid"].includes(fillStyle)) this.warn(`Unknown fill style "${fillStyle}", drawn solid`);
    if (!["solid", "dashed", "dotted"].includes(dash)) this.warn(`Unknown dash "${dash}", drawn solid`);
    return {
      stroke: rgba(s.stroke) ?? { ...black },
      fill: rgba(s.fill) ?? { ...clear },
      fillStyle: (["solid", "hachure", "crossHatch", "grid"].includes(fillStyle) ? fillStyle : "solid") as FillStyle,
      strokeWidth: num(s.strokeWidth) ?? 2,
      dash: (["solid", "dashed", "dotted"].includes(dash) ? dash : "solid") as DashStyle,
      roughness: num(s.roughness) ?? 1,
      bowing: num(s.bowing) ?? 1,
      fontSize: num(s.fontSize) ?? 18,
      font: str(s.font) || null,
      gridSize: num(s.gridSize) ?? null,
      opacity: num(s.opacity) ?? null,
      dashOffset: num(s.dashOffset) ?? null,
      textColor: rgba(s.textColor) ?? null,
      named: this.colorNames(s.named),
      cornerRadius: (() => { const r = num(s.cornerRadius); return r !== undefined && r > 0 ? r : null; })(),
      fontWeight: (() => { const w = str(s.fontWeight); return w === "medium" || w === "semibold" || w === "bold" ? w : null; })(),
      italic: s.italic === true ? true : null,
      shadow: (() => { const sh = str(s.shadow); return sh === "subtle" || sh === "card" || sh === "lifted" ? sh : null; })(),
      richText: s.richText === true ? true : null,
      letterSpacing: (() => { const ls = num(s.letterSpacing); return ls !== undefined && Math.abs(ls) > 1e-9 ? Math.min(Math.max(ls, -4), 24) : null; })(),
      textAlign: (() => { const ta = str(s.textAlign); return ta === "left" || ta === "center" || ta === "right" ? ta : null; })(),
    };
  }

  container(v: unknown): { fixed: boolean | null; lanes: "rows" | "columns" | null } | null {
    if (!isObj(v)) return null;
    this.fields(v, "container");
    return { fixed: v.fixed === true ? true : null, lanes: v.lanes === "rows" || v.lanes === "columns" ? v.lanes : null };
  }

  colorNames(v: unknown): ColorNames | null {
    if (!isObj(v)) return null;
    this.fields(v, "colorNames");
    const n = { fill: str(v.fill) ?? null, stroke: str(v.stroke) ?? null, textColor: str(v.textColor) ?? null };
    return n.fill === null && n.stroke === null && n.textColor === null ? null : n;
  }

  customTheme(v: unknown): CustomTheme | null {
    if (!isObj(v)) return null;
    this.fields(v, "customTheme");
    const background = rgba(v.background), ink = rgba(v.ink);
    if (!background || !ink) { this.warn("A custom theme needs a background and an ink; drawn without it"); return null; }
    const palette = (Array.isArray(v.palette) ? v.palette : []).filter(isObj).flatMap((p): PaletteColor[] => {
      this.fields(p, "paletteColor");
      const name = str(p.name), color = rgba(p.color);
      return name && color ? [{ name, color }] : [];
    });
    return { name: str(v.name) ?? "Custom", background, ink, palette, base: str(v.base) ?? null };
  }

  endpoint(v: unknown): Endpoint {
    const e = isObj(v) ? v : {};
    const port = str(e.port);
    const portIndex = num(e.portIndex);
    return {
      elementID: uuid(e.elementID) ?? null,
      port: port && ["top", "right", "bottom", "left"].includes(port) ? (port as Port) : null,
      portIndex: portIndex !== undefined && Number.isInteger(portIndex) && portIndex >= 0 ? portIndex : null,
      x: num(e.x) ?? 0,
      y: num(e.y) ?? 0,
    };
  }

  connector(v: unknown): ConnectorData | null {
    if (!isObj(v)) return null;
    this.fields(v, "connector");
    const head = (h: unknown, d: Arrowhead): Arrowhead => {
      const s = str(h);
      return s && ["none", "arrow", "triangle", "dot", "bar"].includes(s) ? (s as Arrowhead) : d;
    };
    const routing = str(v.routing);
    return {
      start: this.endpoint(v.start),
      end: this.endpoint(v.end),
      routing: routing && ["straight", "curved", "elbow"].includes(routing) ? (routing as Routing) : "straight",
      startHead: head(v.startHead, "none"),
      endHead: head(v.endHead, "arrow"),
      midHead: (() => { const m = head(v.midHead, "none"); return m === "none" ? null : m; })(),
      midHeadPosition: (() => { const p = num(v.midHeadPosition); return p !== undefined ? Math.min(Math.max(p, 0.05), 0.95) : null; })(),
      waypoints: Array.isArray(v.waypoints)
        ? v.waypoints.filter(isObj).map((w) => { this.fields(w, "waypoint"); return { x: num(w.x) ?? 0, y: num(w.y) ?? 0 }; })
        : null,
      hops: typeof v.hops === "boolean" ? v.hops : null,
      avoid: typeof v.avoid === "boolean" ? v.avoid : null,
      cost: typeof v.cost === "number" && Number.isFinite(v.cost) ? v.cost : null,
    };
  }

  image(v: unknown, table: Record<string, EmbeddedImage>): EmbeddedImage | null {
    if (!isObj(v)) return null;
    const ref = str(v.ref);
    if (ref !== undefined) return table[ref] ?? { data: "", format: "png" };
    const data = str(v.data);
    return data === undefined ? null : this.picture(data, str(v.format));
  }

  /** A picture's bytes, only if they really are base64: they go into an attribute of the drawn SVG. */
  picture(data: string, format: string | undefined): EmbeddedImage {
    if (!BASE64.test(data)) {
      this.warn("Skipped a picture whose data isn't base64");
      return { data: "", format: "png" };
    }
    return { data: data.replace(/\s+/g, ""), format: format === "jpeg" ? "jpeg" : "png" };
  }

  element(v: unknown, images: Record<string, EmbeddedImage>): Element | null {
    if (!isObj(v)) return null;
    this.fields(v, "element");
    const id = uuid(v.id), kind = str(v.kind), layerID = uuid(v.layerID);
    if (!id || !kind || !layerID) { this.warn("Skipped an element without an id, kind or layer"); return null; }
    if (!KINDS.includes(kind)) this.warn(`Unknown element kind "${kind}", drawn as a placeholder`);
    const subpaths = Array.isArray(v.subpaths)
      ? v.subpaths.filter(isObj).map((s) => ({ closed: bool(s.closed) ?? false, coords: Array.isArray(s.coords) ? s.coords.filter((c): c is number => typeof c === "number") : [] }))
      : null;
    return {
      id, kind, layerID,
      x: num(v.x) ?? 0, y: num(v.y) ?? 0, width: num(v.width) ?? 0, height: num(v.height) ?? 0,
      style: this.style(v.style),
      seed: (num(v.seed) ?? 1) >>> 0,
      text: str(v.text) ?? null,
      connector: this.connector(v.connector),
      groupID: uuid(v.groupID) ?? null,
      points: Array.isArray(v.points) ? v.points.filter(isObj).map((p) => ({ x: num(p.x) ?? 0, y: num(p.y) ?? 0 })) : null,
      path: Array.isArray(v.path) ? v.path.filter((c): c is number => typeof c === "number") : null,
      subpaths,
      evenOdd: bool(v.evenOdd) ?? null,
      rotation: num(v.rotation) ?? null,
      link: uuid(v.link) ?? null,
      url: str(v.url) ?? null,
      anchor: str(v.anchor) ?? null,
      click: this.click(v.click),
      hover: this.hover(v.hover),
      when: str(v.when) ?? null,
      overrides: this.overrides(v.overrides),
      symbol: uuid(v.symbol) ?? null,
      playback: this.playback(v.playback),
      offset: num(v.offset) ?? null,
      args: strings(v.args),
      image: this.image(v.image, images),
      reveal: num(v.reveal) ?? null,
      ports: Array.isArray(v.ports) ? v.ports.map((p) => { const o: Obj = isObj(p) ? p : {}; return { x: num(o.x) ?? 0, y: num(o.y) ?? 0 }; }) : null,
      labelRect: this.labelRect(v.labelRect),
      extension: this.extension(v.extension),
      capacity: num(v.capacity) ?? null,
      delay: num(v.delay) ?? null,
      queue: v.queue === true ? true : null,
      gauge: this.gauge(v.gauge),
      states: this.elementStates(v.states),
      repeat: this.elementRepeat(v.repeat),
      containerID: uuid(v.containerID) ?? null,
      container: this.container(v.container),
    };
  }

  elementRepeat(v: unknown): ElementRepeat | null {
    if (!isObj(v)) return null;
    this.fields(v, "elementRepeat");
    const nonEmpty = (x: unknown): string | null => { const s = str(x); return s && s.length > 0 ? s : null; };
    const count = num(v.count), cols = num(v.columns), gap = num(v.gap), layout = str(v.layout);
    return {
      data: nonEmpty(v.data),
      count: count !== undefined ? Math.min(Math.max(Math.trunc(count), 0), 200) : null,
      layout: layout === "row" || layout === "column" || layout === "grid" ? layout : null,
      gap: gap !== undefined ? gap : null,
      columns: cols !== undefined ? Math.max(1, Math.trunc(cols)) : null,
      x: nonEmpty(v.x), y: nonEmpty(v.y), width: nonEmpty(v.width), height: nonEmpty(v.height),
      opacity: nonEmpty(v.opacity), when: nonEmpty(v.when),
    };
  }

  elementStates(v: unknown): ElementStates | null {
    if (!isObj(v)) return null;
    this.fields(v, "elementStates");
    const initial = str(v.initial) ?? "";
    const rules = Array.isArray(v.rules)
      ? v.rules.filter(isObj).map((r): StateRule => {
        this.fields(r, "stateRule");
        const after = num(r.after);
        return {
          from: str(r.from) || null,
          to: str(r.to) ?? "",
          when: str(r.when) || null,
          after: after !== undefined && after > 0 ? after : null,
        };
      })
      : [];
    return { initial, rules };
  }

  gauge(v: unknown): Gauge | null {
    if (!isObj(v)) return null;
    this.fields(v, "gauge");
    const finite = (x: unknown): number | null => (typeof x === "number" && Number.isFinite(x) ? x : null);
    const style = str(v.style);
    const series = str(v.series) || null;
    return {
      metric: str(v.metric) ?? "",
      of: typeof v.of === "string" && UUID.test(v.of) ? v.of.toUpperCase() : NO_ID,
      series,
      max: finite(v.max), warn: finite(v.warn), alarm: finite(v.alarm),
      style: style === "number" || style === "bar" || style === "dial" || style === "slots" || style === "line" || style === "area" ? style : null,
      label: str(v.label) ?? null,
    };
  }

  labelRect(v: unknown): { x: number; y: number; width: number; height: number } | null {
    if (!isObj(v)) return null;
    this.fields(v, "normalizedRect");
    return { x: num(v.x) ?? 0, y: num(v.y) ?? 0, width: num(v.width) ?? 0, height: num(v.height) ?? 0 };
  }

  extension(v: unknown): ExtensionRef | null {
    if (!isObj(v)) return null;
    this.fields(v, "extensionRef");
    const id = str(v.id), shape = str(v.shape), version = str(v.version);
    if (id === undefined || shape === undefined || version === undefined) {
      this.warn("Skipped an extension without an id, shape or version");
      return null;
    }
    const params: ExtensionRef["params"] = {};
    if (isObj(v.params)) {
      for (const [k, p] of Object.entries(v.params)) {
        if (typeof p === "number" || typeof p === "boolean" || typeof p === "string") params[k] = p;
      }
    }
    return { id, shape, version, params };
  }

  variables(v: unknown): Record<string, Var> | null {
    if (!isObj(v)) return null;
    const out: Record<string, Var> = {};
    for (const [k, b] of Object.entries(v)) if (typeof b === "boolean" || (typeof b === "number" && Number.isFinite(b))) out[k] = b;
    return Object.keys(out).length > 0 ? out : null;
  }

  click(v: unknown): ClickAction | null {
    if (!isObj(v)) return null;
    this.fields(v, "click");
    const url = str(v.url);
    const safe = url === undefined ? null : allowedURL(url);
    if (url !== undefined && safe === null) this.warn("Skipped a click link that isn't http, https or mailto");
    // As DottieKit reads them: names that aren't variable names are dropped, and one toggle may stand alone.
    let set: Record<string, ClickValue> | null = null;
    if (isObj(v.set)) {
      set = {};
      for (const [k, b] of Object.entries(v.set)) {
        if (isName(k) && (typeof b === "boolean" || typeof b === "string" || (typeof b === "number" && Number.isFinite(b)))) set[k] = b;
      }
      if (Object.keys(set).length === 0) set = null;
    }
    const raw = typeof v.toggle === "string" ? [v.toggle] : Array.isArray(v.toggle) && v.toggle.every((x) => typeof x === "string") ? v.toggle as string[] : null;
    const toggle = raw ? raw.filter(isName) : null;
    const run = str(v.run);
    return { scene: str(v.scene) ?? null, url: safe, set, toggle: toggle && toggle.length > 0 ? toggle : null, reset: v.reset === true ? true : null,
      run: run !== undefined && isName(run) ? run : null };
  }

  playback(v: unknown): SymbolPlayback | null {
    const s = str(v);
    if (s === undefined) return null;
    return (["loop", "once", "still", "click"].includes(s) ? s : "loop") as SymbolPlayback;
  }

  symbol(v: unknown, images: Record<string, EmbeddedImage>): Symbol | null {
    if (!isObj(v)) return null;
    this.fields(v, "symbol");
    const id = uuid(v.id);
    if (!id) { this.warn("Skipped a symbol without an id"); return null; }
    const size = (x: unknown): number => { const n = num(x); return Math.max(1, n ?? 100); };
    const layers = (Array.isArray(v.layers) ? v.layers : []).filter(isObj).flatMap((l): Layer[] => {
      const lid = uuid(l.id);
      return lid ? [{ id: lid, name: str(l.name) ?? "", visible: bool(l.visible) ?? true, locked: bool(l.locked) ?? false }] : [];
    });
    if (layers.length === 0) layers.push({ id: `${id}-LAYER`, name: "Layer 1", visible: true, locked: false });
    return {
      id, name: str(v.name) ?? "Symbol", width: size(v.width), height: size(v.height), layers,
      elements: (Array.isArray(v.elements) ? v.elements : []).map((e) => this.element(e, images)).filter((e): e is Element => e !== null),
      timeline: this.timeline(v.timeline),
      button: bool(v.button) ?? null,
      params: strings(v.params),
    };
  }

  /** As DottieKit reads them: a reroute whose targets aren't all ids is dropped, as are keys that aren't ids. */
  overrides(v: unknown): StateOverride[] | null {
    if (!Array.isArray(v)) return null;
    return v.filter(isObj).map((o) => {
      this.fields(o, "override");
      const dash = str(o.dash);
      let reroute: Record<string, string> | null = null;
      if (isObj(o.reroute) && Object.values(o.reroute).every((x) => typeof x === "string" && UUID.test(x))) {
        reroute = {};
        for (const [k, x] of Object.entries(o.reroute)) if (UUID.test(k)) reroute[k.toUpperCase()] = (x as string).toUpperCase();
        if (Object.keys(reroute).length === 0) reroute = null;
      }
      return {
        when: str(o.when) ?? "",
        stroke: rgba(o.stroke) ?? null, fill: rgba(o.fill) ?? null, textColor: rgba(o.textColor) ?? null,
        opacity: num(o.opacity) ?? null, strokeWidth: num(o.strokeWidth) ?? null,
        dash: dash !== undefined && ["solid", "dashed", "dotted"].includes(dash) ? dash as DashStyle : null,
        text: str(o.text) ?? null,
        reroute,
        offline: o.offline === true ? true : null,
        cost: typeof o.cost === "number" && Number.isFinite(o.cost) ? o.cost : null,
        capacity: typeof o.capacity === "number" && Number.isFinite(o.capacity) ? o.capacity : null,
        delay: typeof o.delay === "number" && Number.isFinite(o.delay) ? o.delay : null,
      };
    });
  }

  hover(v: unknown): HoverLook | null {
    if (!isObj(v)) return null;
    this.fields(v, "hover");
    return { stroke: rgba(v.stroke) ?? null, fill: rgba(v.fill) ?? null, opacity: num(v.opacity) ?? null };
  }

  ease(v: unknown): Ease | null {
    const s = str(v);
    if (s === undefined) return null;
    if (!EASES.includes(s)) { this.warn(`Unknown ease "${s}", played linear`); return null; }
    return s as Ease;
  }

  keyframe(v: unknown): Keyframe | null {
    if (!isObj(v)) return null;
    this.fields(v, "keyframe");
    const t = num(v.t);
    if (t === undefined) return null;
    const k: Keyframe = { t };
    for (const p of ["x", "y", "width", "height", "rotation", "strokeWidth", "reveal", "opacity"] as const) {
      const n = num(v[p]);
      if (n !== undefined) k[p] = n;
    }
    const stroke = rgba(v.stroke), fill = rgba(v.fill), visible = bool(v.visible), ease = this.ease(v.ease);
    if (stroke) k.stroke = stroke;
    if (fill) k.fill = fill;
    if (visible !== undefined) k.visible = visible;
    if (ease) k.ease = ease;
    return k;
  }

  track(v: unknown): Track | null {
    if (!isObj(v)) return null;
    this.fields(v, "track");
    const element = uuid(v.element);
    if (!element) return null;
    const keys = (Array.isArray(v.keys) ? v.keys : []).map((k) => this.keyframe(k))
      .filter((k): k is Keyframe => k !== null && k.t >= 0 && k.t <= MAX_DURATION);
    stableSortBy(keys, (k) => k.t);
    const follow = Array.isArray(v.follow)
      ? v.follow.filter(isObj).flatMap((f): Follow[] => {
        const path = uuid(f.path), start = num(f.start), end = num(f.end);
        if (!path || start === undefined || end === undefined || start < 0 || end > MAX_DURATION) return [];
        return [{ path, start, end, ease: this.ease(f.ease), reverse: bool(f.reverse) ?? null, orient: bool(f.orient) ?? null, laps: num(f.laps) ?? null }];
      })
      : null;
    const repeats = Array.isArray(v.repeats)
      ? v.repeats.filter(isObj).flatMap((r): Repeat[] => {
        const start = num(r.start), end = num(r.end);
        if (start === undefined || end === undefined) return [];
        const count = num(r.count);
        const rep: Repeat = { start, end, count: count === undefined ? null : Math.trunc(count) };
        return repeatIsValid(rep) ? [rep] : [];
      })
      : null;
    return { element, keys, boil: bool(v.boil) ?? null, follow, repeats, march: clampMarch(num(v.march)) };
  }

  timeline(v: unknown): Timeline | null {
    if (!isObj(v)) return null;
    this.fields(v, "timeline");
    const boil = num(v.boil);
    const camera = Array.isArray(v.camera)
      ? v.camera.filter(isObj).flatMap((c): CameraKey[] => {
        const t = num(c.t), x = num(c.x), y = num(c.y), width = num(c.width), height = num(c.height);
        if (t === undefined || x === undefined || y === undefined || width === undefined || height === undefined) return [];
        if (!(width > 1 && height > 1 && t >= 0)) return [];
        return [{ t, x, y, width, height, ease: this.ease(c.ease) }];
      })
      : null;
    if (camera) stableSortBy(camera, (c) => c.t);
    const markers = Array.isArray(v.markers)
      ? v.markers.filter(isObj).flatMap((m): Marker[] => {
        this.fields(m, "marker");
        const t = num(m.t);
        if (t === undefined || t < 0) return [];
        const caption = str(m.caption) || null;
        const focus = Array.isArray(m.focus)
          ? m.focus.filter((x): x is string => typeof x === "string" && UUID.test(x)).map((x) => x.toUpperCase())
          : null;
        return [{ t, name: str(m.name) ?? "", loop: bool(m.loop) ?? null,
          ...(caption ? { caption } : {}), ...(focus && focus.length > 0 ? { focus } : {}) }];
      })
      : null;
    if (markers) stableSortBy(markers, (m) => m.t);
    const poster = num(v.poster);
    return {
      fps: clampFPS(num(v.fps) ?? 12),
      duration: clampTime(num(v.duration) ?? 0),
      boil: boil !== undefined && Number.isInteger(boil) && boil > 0 ? Math.min(boil, 10_000) : null,
      settle: bool(v.settle) ?? null,
      poster: poster === undefined ? null : clampTime(poster),
      tracks: (Array.isArray(v.tracks) ? v.tracks : []).map((t) => this.track(t)).filter((t): t is Track => t !== null),
      camera,
      markers,
    };
  }

  page(v: unknown, images: Record<string, EmbeddedImage>, n: number): Page {
    if (!isObj(v)) throw new DottieFormatError(`Page ${n} is not an object`);
    this.fields(v, "page");
    const layers = (Array.isArray(v.layers) ? v.layers : []).filter(isObj).flatMap((l): Layer[] => {
      const id = uuid(l.id);
      return id ? [{ id, name: str(l.name) ?? "", visible: bool(l.visible) ?? true, locked: bool(l.locked) ?? false }] : [];
    });
    if (layers.length === 0) { this.warn(`Page ${n} has no layers`); layers.push({ id: "LAYER", name: "Layer 1", visible: true, locked: false }); }
    return {
      id: uuid(v.id) ?? `PAGE-${n}`,
      name: str(v.name) ?? `Page ${n}`,
      layers,
      elements: (Array.isArray(v.elements) ? v.elements : []).map((e) => this.element(e, images)).filter((e): e is Element => e !== null),
      theme: str(v.theme) ?? null,
      customTheme: this.customTheme(v.customTheme),
      logic: typeof v.logic === "string" && v.logic.length > 0 ? v.logic : null,
      timeline: this.timeline(v.timeline),
      symbols: Array.isArray(v.symbols) ? v.symbols.map((x) => this.symbol(x, images)).filter((x): x is Symbol => x !== null) : null,
      variables: this.variables(v.variables),
      flows: Array.isArray(v.flows) ? v.flows.filter(isObj).map((f) => this.flow(f)) : null,
      data: this.dataTables(v.data),
    };
  }

  dataTables(v: unknown): Record<string, DataTable> | null {
    if (!isObj(v)) return null;
    const out: Record<string, DataTable> = {};
    for (const [k, raw] of Object.entries(v)) {
      if (!isObj(raw)) continue;
      this.fields(raw, "dataTable");
      const columns = Array.isArray(raw.columns) ? raw.columns.filter((c): c is string => typeof c === "string") : [];
      const n = columns.length;
      const rows = n > 0 && Array.isArray(raw.rows)
        ? raw.rows
          .filter((r): r is number[] => Array.isArray(r) && r.length >= n && r.slice(0, n).every((x) => typeof x === "number" && Number.isFinite(x)))
          .map((r) => r.slice(0, n))
        : [];
      rows.sort((a, b) => a[0] - b[0]);
      out[k] = { columns, rows };
    }
    return Object.keys(out).length > 0 ? out : null;
  }

  /** As DottieKit reads one: a missing or bad id, source or destination sends nothing; bad destinations are dropped. */
  flow(f: Obj): Flow {
    this.fields(f, "flow");
    const id = (x: unknown): string => (typeof x === "string" && UUID.test(x) ? x.toUpperCase() : NO_ID);
    const finite = (x: unknown): number | null => { const n = num(x); return n !== undefined && Number.isFinite(n) ? n : null; };
    // A number, or an expression (ADR 0008).
    const volume = (x: unknown): number | string | null => typeof x === "string" ? x : finite(x);
    const ids = (x: unknown): string[] | null => Array.isArray(x) && x.every((y) => typeof y === "string")
      ? (x as string[]).filter((y) => UUID.test(y)).map((y) => y.toUpperCase()) : null;
    return {
      id: id(f.id), from: id(f.from),
      to: ids(f.to) ?? [],
      every: finite(f.every), speed: finite(f.speed), size: finite(f.size),
      color: isObj(f.color) && ["r", "g", "b", "a"].every((k) => typeof (f.color as Obj)[k] === "number") ? rgba(f.color) ?? null : null,
      when: str(f.when) ?? null,
      spread: f.spread === true ? true : null,
      volume: volume(f.volume),
      overrides: Array.isArray(f.overrides) && f.overrides.length > 0
        ? f.overrides.filter(isObj).map((o) => {
          this.fields(o, "flowOverride");
          const to = ids(o.to);
          return { when: str(o.when) ?? "", volume: volume(o.volume), ...(to && to.length > 0 ? { to } : {}) };
        })
        : null,
      style: f.style === "crowd" ? "crowd" : f.style === "packets" ? "packets" : null,
      width: finite(f.width),
    };
  }
}

const BASE64 = /^[A-Za-z0-9+/=\s]*$/;

export function repeatIsValid(r: Repeat): boolean {
  return Number.isFinite(r.start) && Number.isFinite(r.end) && r.start >= 0 && r.end - r.start > 1e-3 && r.end <= MAX_DURATION
    && (r.count === null || (r.count >= 1 && r.count <= 10_000));
}

/** Sorts in place by `key`, keeping equal keys in their original order (as Swift's sort happens to for these). */
export function stableSortBy<T>(a: T[], key: (v: T) => number): void {
  const indexed = a.map((v, i) => [v, i] as const);
  indexed.sort((p, q) => key(p[0]) - key(q[0]) || p[1] - q[1]);
  for (let i = 0; i < a.length; i++) a[i] = indexed[i][0];
}

/** Reads a .dottie file from its JSON text (or the parsed object). Throws `DottieFormatError` when it isn't one. */
export function parseDottie(source: string | unknown): DottieFile {
  let json: unknown = source;
  if (typeof source === "string") {
    try { json = JSON.parse(source); } catch (e) { throw new DottieFormatError(`Not JSON: ${(e as Error).message}`); }
  }
  if (!isObj(json)) throw new DottieFormatError("Not a Dottie drawing");
  const version = num(json.version);
  if (version === undefined) throw new DottieFormatError("Not a Dottie drawing (no version)");
  if (!Array.isArray(json.pages) || json.pages.length === 0) throw new DottieFormatError("A drawing needs at least one page");
  const reader = new Reader();
  reader.fields(json, "file");
  if (version > SUPPORTED_VERSION) reader.warn(`File version ${version} is newer than this player knows (${SUPPORTED_VERSION}); some things may not show`);
  const images: Record<string, EmbeddedImage> = {};
  if (isObj(json.images)) {
    for (const [k, v] of Object.entries(json.images)) {
      if (isObj(v) && typeof v.data === "string") images[k] = reader.picture(v.data, str(v.format));
    }
  }
  // Named colors follow the palette the file has now, even if it was edited by hand.
  const pages = json.pages.map((p, i) => resolvingPalette(reader.page(p, images, i + 1)));
  if (new Set(pages.map((p) => p.id)).size !== pages.length) throw new DottieFormatError("Two pages share an id");
  return { version, pages, warnings: reader.warnings };
}

// MARK: Small model helpers shared by the rest

export function luminance(c: RGBA): number { return 0.2126 * c.r + 0.7152 * c.g + 0.0722 * c.b; }
export function sameColor(a: RGBA, b: RGBA): boolean { return a.r === b.r && a.g === b.g && a.b === b.b && a.a === b.a; }
export function isAutomaticInk(c: RGBA): boolean { return sameColor(c, black) || sameColor(c, inkOnDark); }

export function cloneElement(e: Element): Element {
  return {
    ...e,
    style: {
      ...e.style, stroke: { ...e.style.stroke }, fill: { ...e.style.fill },
      textColor: e.style.textColor ? { ...e.style.textColor } : null,
      named: e.style.named ? { ...e.style.named } : e.style.named,
    },
    connector: e.connector ? {
      ...e.connector, start: { ...e.connector.start }, end: { ...e.connector.end },
      waypoints: e.connector.waypoints?.map((w) => ({ ...w })) ?? null,
    } : null,
    gauge: e.gauge ? { ...e.gauge } : e.gauge,
  };
}

/** Elements back to front: lower layers first, array order within a layer. */
export function orderedElements(page: Page): Element[] {
  if (page.layers.length <= 1) return page.elements;
  const rank = new Map<string, number>();
  page.layers.forEach((l, i) => { if (!rank.has(l.id)) rank.set(l.id, i); });
  const buckets: Element[][] = page.layers.map(() => []);
  for (const e of page.elements) buckets[rank.get(e.layerID) ?? 0].push(e);
  return buckets.flat();
}

/** Elements by id; with duplicate ids the first one wins, as in Dottie. */
export function elementIndex(page: Page): Map<string, Element> {
  const m = new Map<string, Element>();
  for (const e of page.elements) if (!m.has(e.id)) m.set(e.id, e);
  return m;
}
