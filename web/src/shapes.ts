// The paths an element draws (Renderer.swift): outlines, fills, hatching and connectors, sketchy or clean.
// Pure functions of the element, cached by what they depend on, as Dottie does.

import { type Index, type Route, arrowhead, endpoints, isIndexOf, route, routePoints } from "./connector.ts";
import { type Contour, frame, shapeContours, shapePath } from "./element.ts";
import { gridLines } from "./dungeon.ts";
import { type DashStyle, type Element, type Page, orderedElements } from "./model.ts";
import { Path, type Point, type Rect, flatten, maxX, maxY, midX, midY } from "./path.ts";
import { SeededRNG } from "./rng.ts";
import * as Rough from "./rough.ts";

class Cache<V> {
  private map = new Map<string, V>();
  private limit: number;
  constructor(limit = 6000) { this.limit = limit; }
  get(key: string, make: () => V): V {
    const hit = this.map.get(key);
    if (hit !== undefined) return hit;
    const v = make();
    if (this.map.size >= this.limit) this.map.clear();
    this.map.set(key, v);
    return v;
  }
}

const shapes = new Cache<Path>();
const connectors = new Cache<[Path, Path]>();

function shapeKey(e: Element, tag: number): string {
  const s = e.style;
  return [tag, e.kind, e.x, e.y, e.width, e.height, e.seed, s.roughness, s.bowing, s.strokeWidth, s.cornerRadius ?? 0, s.fillStyle,
    s.fillStyle === "grid" ? cellSize(e) : 0, e.path ? e.path.join(",") : e.subpaths ? JSON.stringify(e.subpaths) : ""].join("|");
}

function clampedRadius(r: Rect, radius: number | null | undefined): number {
  if (!radius || radius <= 0) return 0;
  return Math.min(radius, Math.min(r.width, r.height) / 2);
}

function sketchyRoundedRect(r: Rect, radius: number, rng: SeededRNG, roughness: number, bowing: number): Path {
  const cr = Math.min(radius, Math.min(r.width, r.height) / 2);
  const k = cr * 0.5522847498;
  const x0 = r.x, y0 = r.y, x1 = maxX(r), y1 = maxY(r);
  const out = new Path();
  if (x1 - x0 > 2 * cr) Rough.line({ x: x0 + cr, y: y0 }, { x: x1 - cr, y: y0 }, rng, roughness, bowing, true, out);
  out.moveTo({ x: x1 - cr, y: y0 }).curveTo({ x: x1, y: y0 + cr }, { x: x1 - cr + k, y: y0 }, { x: x1, y: y0 + cr - k });
  if (y1 - y0 > 2 * cr) Rough.line({ x: x1, y: y0 + cr }, { x: x1, y: y1 - cr }, rng, roughness, bowing, true, out);
  out.moveTo({ x: x1, y: y1 - cr }).curveTo({ x: x1 - cr, y: y1 }, { x: x1, y: y1 - cr + k }, { x: x1 - cr + k, y: y1 });
  if (x1 - x0 > 2 * cr) Rough.line({ x: x1 - cr, y: y1 }, { x: x0 + cr, y: y1 }, rng, roughness, bowing, true, out);
  out.moveTo({ x: x0 + cr, y: y1 }).curveTo({ x: x0, y: y1 - cr }, { x: x0 + cr - k, y: y1 }, { x: x0, y: y1 - cr + k });
  if (y1 - y0 > 2 * cr) Rough.line({ x: x0, y: y1 - cr }, { x: x0, y: y0 + cr }, rng, roughness, bowing, true, out);
  out.moveTo({ x: x0, y: y0 + cr }).curveTo({ x: x0 + cr, y: y0 }, { x: x0, y: y0 + cr - k }, { x: x0 + cr - k, y: y0 });
  return out;
}

/** The `.grid` cell size actually drawn. */
export const cellSize = (e: Element): number => Math.max(8, e.style.gridSize ?? 50);

/** Outline path for an element; roughness 0 gives exact geometry. */
export function outline(e: Element): Path {
  if (e.kind === "freehand" && e.path === null) return computeOutline(e);
  return shapes.get(shapeKey(e, 0), () => computeOutline(e));
}

function corners(r: Rect): Point[] {
  return [{ x: r.x, y: r.y }, { x: maxX(r), y: r.y }, { x: maxX(r), y: maxY(r) }, { x: r.x, y: maxY(r) }];
}

function diamondPoints(r: Rect): Point[] {
  return [{ x: midX(r), y: r.y }, { x: maxX(r), y: midY(r) }, { x: midX(r), y: maxY(r) }, { x: r.x, y: midY(r) }];
}

function computeOutline(e: Element): Path {
  const r = frame(e);
  const rng = new SeededRNG(e.seed);
  const rough = e.style.roughness;
  switch (e.kind) {
    case "ellipse":
      return rough <= 0 ? Path.ellipse(r) : Rough.ellipse(r, rng, rough);
    case "diamond":
      if (rough <= 0) return new Path().addLines(diamondPoints(r)).close();
      return Rough.polygon(diamondPoints(r), rng, rough, e.style.bowing);
    case "text": case "connector":
      return Path.rect(r);
    case "freehand":
      return freehandPath(e);
    case "path":
      return rough <= 0 ? shapePath(e) : sketchyShape(e, rng);
    default: {  // rectangle, note, image, and kinds this version doesn't know
      const cr = clampedRadius(r, e.style.cornerRadius);
      if (rough <= 0) return cr > 0 ? Path.roundedRect(r, cr) : Path.rect(r);
      if (cr > 0) return sketchyRoundedRect(r, cr, rng, rough, e.style.bowing);
      return Rough.polygon(corners(r), rng, rough, e.style.bowing);
    }
  }
}

/** A `.path` drawn by hand: straight segments get the doubled line, curves are retraced with nudged controls. */
function sketchyShape(e: Element, rng: SeededRNG): Path {
  const rough = e.style.roughness;
  const out = new Path();
  for (const sub of shapeContours(e)) {
    const p = sub.points;
    for (let k = 0; k < (p.length - 1) / 3; k++) {
      const a = p[3 * k], c1 = p[3 * k + 1], c2 = p[3 * k + 2], b = p[3 * k + 3];
      if (c1.x === a.x && c1.y === a.y && c2.x === b.x && c2.y === b.y) {
        Rough.line(a, b, rng, rough, e.style.bowing, true, out);
        continue;
      }
      const hull = Math.hypot(c1.x - a.x, c1.y - a.y) + Math.hypot(c2.x - c1.x, c2.y - c1.y) + Math.hypot(b.x - c2.x, b.y - c2.y);
      const wobble = Math.min(2.5, hull / 30) * rough;
      for (let pass = 0; pass < 2; pass++) {
        const spread = pass === 0 ? 1.0 : 0.5;
        const j = (): number => rng.signed() * wobble * spread;
        out.moveTo(a);
        const c1x = c1.x + j(), c1y = c1.y + j(), c2x = c2.x + j(), c2y = c2.y + j();
        out.curveTo(b, { x: c1x, y: c1y }, { x: c2x, y: c2y });
      }
    }
  }
  return out;
}

/** A committed stroke is its fitted Bézier chain; an older one is smoothed through its raw points. */
function freehandPath(e: Element): Path {
  const r = frame(e);
  const flat = e.path;
  if (flat && flat.length >= 8 && (flat.length - 2) % 6 === 0) {
    const pt = (i: number): Point => ({ x: r.x + flat[2 * i] * r.width, y: r.y + flat[2 * i + 1] * r.height });
    const path = new Path().moveTo(pt(0));
    for (let s = 0; s < Math.floor((flat.length / 2 - 1) / 3); s++) path.curveTo(pt(3 * s + 3), pt(3 * s + 1), pt(3 * s + 2));
    return path;
  }
  const pts = (e.points ?? []).map((p) => ({ x: r.x + p.x * r.width, y: r.y + p.y * r.height }));
  const path = new Path();
  if (pts.length === 0) return path;
  path.moveTo(pts[0]);
  if (pts.length === 1) return path.lineTo(pts[0]);
  if (pts.length === 2) return path.lineTo(pts[1]);
  for (let i = 1; i < pts.length - 1; i++) {
    path.quadTo({ x: (pts[i].x + pts[i + 1].x) / 2, y: (pts[i].y + pts[i + 1].y) / 2 }, pts[i]);
  }
  return path.lineTo(pts[pts.length - 1]);
}

/** Every contour of a filled shape as a polygon; only a `.path` has more than one. */
export function fillPolygons(e: Element): Point[][] {
  if (e.kind !== "path") return [fillPolygon(e)];
  return shapeContours(e).map((c: Contour) => flatten(c.points, 3));
}

function fillPolygon(e: Element): Point[] {
  const r = frame(e);
  if (e.kind === "ellipse") {
    const out: Point[] = [];
    for (let i = 0; i < 48; i++) {
      const t = (2 * Math.PI * i) / 48;
      out.push({ x: midX(r) + (r.width / 2) * Math.cos(t), y: midY(r) + (r.height / 2) * Math.sin(t) });
    }
    return out;
  }
  return e.kind === "diamond" ? diamondPoints(r) : corners(r);
}

/** Precise shape used for fills. */
export function fillPath(e: Element): Path {
  const r = frame(e);
  if (e.kind === "ellipse") return Path.ellipse(r);
  if (e.kind === "path") return shapePath(e);
  if (e.kind === "diamond") return new Path().addLines(diamondPoints(r)).close();
  const cr = clampedRadius(r, e.style.cornerRadius);
  return cr > 0 ? Path.roundedRect(r, cr) : Path.rect(r);
}

/** Pen-shaded fill for hachure / crossHatch, or the cell lines of a grid fill; empty for solid fills. */
export function hachurePath(e: Element): Path {
  if (e.style.fillStyle === "solid" || ["freehand", "connector", "text", "image"].includes(e.kind)) return new Path();
  return shapes.get(shapeKey(e, 1), () => computeHachure(e));
}

function computeHachure(e: Element): Path {
  const polys = fillPolygons(e);
  const rng = new SeededRNG((e.seed ^ 0x5bd1e995) >>> 0);
  const path = new Path();
  if (e.style.fillStyle === "grid") {
    for (const [a, b] of gridLines(polys, cellSize(e))) {
      if (e.style.roughness <= 0) path.moveTo(a).lineTo(b);
      else Rough.line(a, b, rng, e.style.roughness * 0.3, 0.3, false, path);
    }
    return path;
  }
  const gap = Math.max(4, e.style.strokeWidth * 4);
  const angles = [Rough.HACHURE_ANGLE];
  if (e.style.fillStyle === "crossHatch") angles.push(Rough.HACHURE_ANGLE + Math.PI / 2);
  for (const angle of angles) {
    for (const [a, b] of Rough.hachureLines(polys, angle, gap)) {
      if (e.style.roughness <= 0) path.moveTo(a).lineTo(b);
      else Rough.line(a, b, rng, e.style.roughness * 0.6, 0.5, false, path);
    }
  }
  return path;
}

/** Dash lengths for a stroke width; null for a solid line. */
export function dashPattern(dash: DashStyle, width: number): number[] | null {
  switch (dash) {
    case "solid": return null;
    case "dashed": return [Math.max(8, width * 4), Math.max(6, width * 3)];
    case "dotted": return [0.01, Math.max(5, width * 2.6)];
  }
}

/**
 * A connector as the stroked line (with open arrowheads) and the closed heads filled in the stroke color. `page`
 * holds the connectors a hopping line hops over; without it a line draws no hops.
 */
export function connectorParts(e: Element, index: Index, page?: Page): [Path, Path] {
  const c = e.connector;
  if (!c) return [new Path(), new Path()];
  const [a, b] = endpoints(e, index);
  const r = route(e, index);
  const hops = c.hops === true && page ? hopCrossings(e, r, page, index) : [];
  const key = [e.seed, e.style.roughness, e.style.bowing, e.style.strokeWidth, e.style.cornerRadius ?? 0,
    c.routing, c.startHead, c.endHead, c.midHead ?? "", c.midHeadPosition ?? "",
    c.start.port, c.end.port, a.x, a.y, b.x, b.y, JSON.stringify(c.waypoints), JSON.stringify(hops)].join("|");
  return connectors.get(key, () => computeConnector(e, r, hops));
}

/** How big a hop is for a line `strokeWidth` wide: its radius. */
export function hopRadius(strokeWidth: number): number { return Math.max(8, strokeWidth * 4); }

/** The points a route's segments are measured along: a straight segment's two ends, or a cubic sampled at 25. */
export function hopSamples(r: Route): Point[][] {
  const pts = r.points, out: Point[][] = [];
  if (r.kind === "polyline") {
    for (let i = 0; i < pts.length - 1; i++) out.push([pts[i], pts[i + 1]]);
    return out;
  }
  for (let s = 0; s < Math.floor((pts.length - 1) / 3); s++) {
    const seg = pts.slice(3 * s, 3 * s + 4), samples: Point[] = [];
    for (let i = 0; i <= 24; i++) samples.push(cubicPoint(seg, i / 24));
    out.push(samples);
  }
  return out;
}

function runningLengths(samples: Point[]): number[] {
  const out = [0];
  for (let i = 1; i < samples.length; i++) out.push(out[i - 1] + Math.hypot(samples[i].x - samples[i - 1].x, samples[i].y - samples[i - 1].y));
  return out;
}

function cubicPoint(p: Point[], t: number): Point {
  const u = 1 - t;
  return {
    x: u * u * u * p[0].x + 3 * u * u * t * p[1].x + 3 * u * t * t * p[2].x + t * t * t * p[3].x,
    y: u * u * u * p[0].y + 3 * u * u * t * p[1].y + 3 * u * t * t * p[2].y + t * t * t * p[3].y,
  };
}

/** The part of cubic `p` from `t0` to `t1`, by de Casteljau. */
function subCubic(p: Point[], t0: number, t1: number): Point[] {
  const split = (q: Point[], t: number): [Point[], Point[]] => {
    const lerp = (a: Point, b: Point): Point => ({ x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t });
    const ab = lerp(q[0], q[1]), bc = lerp(q[1], q[2]), cd = lerp(q[2], q[3]);
    const abc = lerp(ab, bc), bcd = lerp(bc, cd), m = lerp(abc, bcd);
    return [[q[0], ab, abc, m], [m, bcd, cd, q[3]]];
  };
  const left = split(p, t1)[0];
  return t1 > 0 ? split(left, t0 / t1)[1] : [p[0], p[0], p[0], p[0]];
}

type Box = { x0: number; y0: number; x1: number; y1: number };
type Line = { points: Point[]; box: Box };

function boxOf(pts: Point[]): Box {
  let x0 = Infinity, y0 = Infinity, x1 = -Infinity, y1 = -Infinity;
  for (const p of pts) { x0 = Math.min(x0, p.x); y0 = Math.min(y0, p.y); x1 = Math.max(x1, p.x); y1 = Math.max(y1, p.y); }
  return { x0, y0, x1, y1 };
}

/** Whether two boxes meet, or come within a hair of it (so rounding never loses a crossing at an edge). */
function touching(a: Box, b: Box): boolean {
  const eps = 1e-6;
  return a.x0 <= b.x1 + eps && b.x0 <= a.x1 + eps && a.y0 <= b.y1 + eps && b.y0 <= a.y1 + eps;
}

/** One page's connectors in drawing order, each routed (with its box) once however many lines hop over it. */
type HopFrame = { layers: Page["layers"]; first: Map<string, number>; under: Element[]; lines: Line[] };
const hopFrames = new WeakMap<Index, HopFrame>();

/** The connectors drawn beneath `e` (earlier, on a visible layer), as routed lines: the first `count` of `lines`,
 * which the page's other hopping connectors share. */
function linesBeneath(e: Element, page: Page, index: Index): { lines: Line[]; count: number } {
  let f = hopFrames.get(index);
  // Shared only while `index` is the page's own, so the routes are the ones this page draws.
  if (!f || f.layers !== page.layers || !isIndexOf(page, index)) {
    const visible = new Set(page.layers.filter((l) => l.visible).map((l) => l.id));
    const first = new Map<string, number>(), under: Element[] = [];
    for (const o of orderedElements(page)) {
      if (!first.has(o.id)) first.set(o.id, under.length);
      if (o.kind === "connector" && visible.has(o.layerID)) under.push(o);
    }
    f = { layers: page.layers, first, under, lines: [] };
    if (isIndexOf(page, index)) hopFrames.set(index, f);
  }
  const count = f.first.get(e.id) ?? f.under.length;
  while (f.lines.length < count) {
    const points = routePoints(route(f.under[f.lines.length], index));
    f.lines.push({ points, box: boxOf(points) });
  }
  return { lines: f.lines, count };
}

/**
 * Where a hopping connector's segments (straight, or each cubic of a curve) cross the connectors drawn beneath it
 * (earlier on a visible layer): for each segment, the distances along it, ascending, leaving out crossings too close
 * to its ends or the hop before.
 */
export function hopCrossings(e: Element, r: Route, page: Page, index: Index): number[][] {
  const segments = hopSamples(r);
  if (segments.length === 0) return [];
  const { lines, count } = linesBeneath(e, page, index);
  const rad = hopRadius(e.style.strokeWidth);
  const out: number[][] = [];
  for (const samples of segments) {
    const along = runningLengths(samples);
    const length = along[along.length - 1];
    const found: number[] = [];
    // Only the lines near this segment at all, then those near each piece of it.
    const near: Line[] = [];
    const whole = boxOf(samples);
    for (let n = 0; n < count; n++) if (touching(whole, lines[n].box)) near.push(lines[n]);
    for (let i = 0; i < samples.length - 1; i++) {
      const p = samples[i], q = samples[i + 1];
      const dx = q.x - p.x, dy = q.y - p.y;
      const box = boxOf([p, q]);
      for (const { points: line, box: lineBox } of near) {
        // A line whose box is clear of this piece's can't cross it.
        if (!touching(box, lineBox)) continue;
        for (let k = 0; k < line.length - 1; k++) {
          const a = line[k], b = line[k + 1];
          const ex = b.x - a.x, ey = b.y - a.y;
          const det = dx * ey - dy * ex;
          if (Math.abs(det) < 1e-9) continue;
          const wx = a.x - p.x, wy = a.y - p.y;
          // Solves p + t·d = a + s·(b - a).
          const t = (wx * ey - wy * ex) / det, s = (wx * dy - wy * dx) / det;
          if (t > 0 && t < 1 && s >= 0 && s <= 1) found.push(along[i] + t * (along[i + 1] - along[i]));
        }
      }
    }
    const kept: number[] = [];
    for (const at of found.sort((x, y) => x - y)) {
      if (at < rad + 2 || at > length - rad - 2) continue;
      if (kept.length > 0 && at - kept[kept.length - 1] < 2 * rad + 2) continue;
      kept.push(at);
    }
    out.push(kept);
  }
  return out;
}

function computeConnector(e: Element, r: Route, hops: number[][]): [Path, Path] {
  const c = e.connector!;
  const rng = new SeededRNG(e.seed);
  const rough = e.style.roughness, bow = e.style.bowing;
  const path = new Path(), solid = new Path();
  const w = rough * 3;
  const j = (): number => rng.signed() * w;
  /** A half circle from `s` to `t` (`u` the way along), as two quarter arcs; it bulges up, or left on an upright line. */
  const hop = (s: Point, t: Point, u: Point, rad: number): void => {
    let n = { x: u.y, y: -u.x };
    if (n.y > 1e-9 || (Math.abs(n.y) <= 1e-9 && n.x > 0)) n = { x: -n.x, y: -n.y };
    const k = rad * 0.5523;
    const m = { x: (s.x + t.x) / 2, y: (s.y + t.y) / 2 };
    const top = { x: m.x + n.x * rad, y: m.y + n.y * rad };
    path.moveTo(s);
    const a1x = s.x + n.x * k + j(), a1y = s.y + n.y * k + j(), a2x = top.x - u.x * k + j(), a2y = top.y - u.y * k + j();
    path.curveTo(top, { x: a1x, y: a1y }, { x: a2x, y: a2y });
    const b1x = top.x + u.x * k + j(), b1y = top.y + u.y * k + j(), b2x = t.x + n.x * k + j(), b2y = t.y + n.y * k + j();
    path.curveTo(t, { x: b1x, y: b1y }, { x: b2x, y: b2y });
  };
  const rad = hopRadius(e.style.strokeWidth);
  if (r.kind === "polyline") {
    const pts = r.points;
    const straight = (p: Point, q: Point): void => {
      if (rough <= 0) path.moveTo(p).lineTo(q);
      else Rough.line(p, q, rng, rough, bow, true, path);
    };
    const elbowRadius = c.routing === "elbow" && pts.length >= 3 ? (e.style.cornerRadius ?? 0) : 0;
    const cornerR = new Array<number>(pts.length).fill(0);
    if (elbowRadius > 0) {
      for (let i = 1; i < pts.length - 1; i++) {
        const l1 = Math.hypot(pts[i].x - pts[i - 1].x, pts[i].y - pts[i - 1].y);
        const l2 = Math.hypot(pts[i + 1].x - pts[i].x, pts[i + 1].y - pts[i].y);
        cornerR[i] = Math.min(elbowRadius, l1 / 2, l2 / 2);
      }
    }
    for (let i = 0; i < Math.max(pts.length - 1, 0); i++) {
      const p = pts[i], q = pts[i + 1];
      const length = Math.hypot(q.x - p.x, q.y - p.y);
      const u = length > 0 ? { x: (q.x - p.x) / length, y: (q.y - p.y) / length } : { x: 0, y: 0 };
      const at = (d: number): Point => ({ x: p.x + u.x * d, y: p.y + u.y * d });
      const trimStart = cornerR[i];
      const trimEnd = cornerR[i + 1];
      const segStart = trimStart > 0 ? at(trimStart) : p;
      const segEnd = trimEnd > 0 ? at(length - trimEnd) : q;
      let from = segStart;
      for (const d of i < hops.length ? hops[i] : []) {
        if (d - rad < trimStart || d + rad > length - trimEnd) continue;
        const s = at(d - rad), t = at(d + rad);
        straight(from, s);
        hop(s, t, u, rad);
        from = t;
      }
      straight(from, segEnd);
      if (trimEnd > 0 && i + 2 < pts.length) {
        const next = pts[i + 2];
        const nl = Math.hypot(next.x - q.x, next.y - q.y);
        const nu = nl > 0 ? { x: (next.x - q.x) / nl, y: (next.y - q.y) / nl } : { x: 0, y: 0 };
        const exitPt = { x: q.x + nu.x * trimEnd, y: q.y + nu.y * trimEnd };
        path.moveTo(segEnd).quadTo(exitPt, q);
      }
    }
  } else {
    const pts = r.points;
    const samples = hopSamples(r);
    path.moveTo(pts[0]);
    for (let s = 0; s < Math.floor((pts.length - 1) / 3); s++) {
      const b = pts[3 * s + 1], c2 = pts[3 * s + 2], d = pts[3 * s + 3];
      const c1x = b.x + j(), c1y = b.y + j(), c2x = c2.x + j(), c2y = c2.y + j();
      const here = s < hops.length ? hops[s] : [];
      if (here.length === 0) { path.curveTo(d, { x: c1x, y: c1y }, { x: c2x, y: c2y }); continue; }
      // Cut the curve either side of each crossing and bridge the gap with a hop.
      const cubic = [pts[3 * s], { x: c1x, y: c1y }, { x: c2x, y: c2y }, d];
      const along = runningLengths(samples[s]);
      const param = (at: number): number => {
        let i = 0;
        while (i < along.length - 2 && along[i + 1] < at) i++;
        const span = along[i + 1] - along[i];
        return (i + (span > 0 ? (at - along[i]) / span : 0)) / 24;
      };
      let from = 0;
      for (const at of here) {
        const t0 = param(at - rad), t1 = param(at + rad);
        const piece = subCubic(cubic, from, t0);
        // Core Graphics folds a move straight after a move into one, so the line's opening move stands alone.
        if (s > 0 || from > 0) path.moveTo(piece[0]);
        path.curveTo(piece[3], piece[1], piece[2]);
        const a = cubicPoint(cubic, t0), z = cubicPoint(cubic, t1);
        const width = Math.hypot(z.x - a.x, z.y - a.y);
        const u = width > 0 ? { x: (z.x - a.x) / width, y: (z.y - a.y) / width } : { x: 0, y: 0 };
        hop(a, z, u, width / 2);
        from = t1;
      }
      const rest = subCubic(cubic, from, 1);
      path.moveTo(rest[0]).curveTo(rest[3], rest[1], rest[2]);
    }
  }
  const pts = routePoints(r);
  const size = Math.max(10, e.style.strokeWidth * 5);
  const line = (p: Point, q: Point): void => {
    if (rough <= 0) path.moveTo(p).lineTo(q);
    else Rough.line(p, q, rng, rough * 0.5, 0, true, path);
  };
  const head = (kind: string, tip: Point, from: Point): void => {
    const [w1, w2] = arrowhead(tip, from, size);
    switch (kind) {
      case "arrow": line(w1, tip); line(w2, tip); break;
      case "triangle":
        line(w1, tip); line(w2, tip); line(w1, w2);
        solid.moveTo(tip).lineTo(w1).lineTo(w2).close();
        break;
      case "dot": {
        const rad = size * 0.32;
        const ang = Math.atan2(tip.y - from.y, tip.x - from.x);
        const cx = tip.x - rad * Math.cos(ang), cy = tip.y - rad * Math.sin(ang);
        solid.addEllipse({ x: cx - rad, y: cy - rad, width: 2 * rad, height: 2 * rad });
        break;
      }
      case "bar": {
        const ang = Math.atan2(tip.y - from.y, tip.x - from.x) + Math.PI / 2;
        const h = size * 0.5;
        line({ x: tip.x - h * Math.cos(ang), y: tip.y - h * Math.sin(ang) }, { x: tip.x + h * Math.cos(ang), y: tip.y + h * Math.sin(ang) });
        break;
      }
    }
  };
  if (pts.length > 1) {
    head(c.endHead, pts[pts.length - 1], pts[pts.length - 2]);
    head(c.startHead, pts[0], pts[1]);
    if (c.midHead && c.midHead !== "none") {
      const pos = Math.min(Math.max(c.midHeadPosition ?? 0.5, 0.05), 0.95);
      const segs: number[] = [];
      let total = 0;
      for (let i = 0; i < pts.length - 1; i++) {
        const l = Math.hypot(pts[i + 1].x - pts[i].x, pts[i + 1].y - pts[i].y);
        segs.push(l);
        total += l;
      }
      if (total > 0) {
        let rem = total * pos;
        for (let i = 0; i < segs.length; i++) {
          if (rem <= segs[i] || i === segs.length - 1) {
            const t = segs[i] > 0 ? rem / segs[i] : 0;
            const tip = { x: pts[i].x + (pts[i + 1].x - pts[i].x) * t, y: pts[i].y + (pts[i + 1].y - pts[i].y) * t };
            const dx = pts[i + 1].x - pts[i].x, dy = pts[i + 1].y - pts[i].y;
            head(c.midHead, tip, { x: tip.x - dx, y: tip.y - dy });
            break;
          }
          rem -= segs[i];
        }
      }
    }
  }
  return [path, solid];
}
