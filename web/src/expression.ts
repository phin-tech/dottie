// Conditions and computed values (Expression.swift, ADR 0007), operation for operation, so dottie.js and Dottie
// agree: numbers and true/false, variable names, metrics (`load(workers)`, or `load` for the element's own),
// parentheses, `!` and `-`, `* / %`, `+ -`, comparisons, `&&` and `||`, and min, max, abs, floor, ceil, round, clamp,
// and clock (its number, which text shows as a time of day).

/** A page variable's value: true or false, or a number. */
export type Var = boolean | number;

export type Expr =
  | { k: "lit"; v: Var }
  | { k: "name"; name: string }
  | { k: "metric"; metric: string; target: string }
  | { k: "series"; ref: string; at: Expr | null; step: boolean }
  | { k: "state"; target: string; name: string }
  | { k: "not"; e: Expr }
  | { k: "neg"; e: Expr }
  | { k: "bin"; op: string; l: Expr; r: Expr }
  | { k: "call"; fn: string; args: Expr[] };

/** The metrics an expression can read (PageState.metricNames). */
export const METRIC_NAMES = ["throughput", "load", "delay", "backlog", "depth", "inFlight", "transit", "backup"];
const FUNCTIONS: Record<string, number | null> = { min: null, max: null, abs: 1, floor: 1, ceil: 1, round: 1, clamp: 3, clock: 1 };
const MAX_NAME = 64;

/** As a condition reads it: a number holds unless it is 0 (or not a number). */
export const truthy = (v: Var): boolean => typeof v === "boolean" ? v : v !== 0 && !Number.isNaN(v);
/** As arithmetic reads it: true is 1, false 0. */
export const num = (v: Var): number => typeof v === "boolean" ? (v ? 1 : 0) : v;

const parsed = new Map<string, Expr | null>();

/** `text` parsed, or null when it isn't an expression. Remembered, since a frame reads the same conditions often. */
export function parseExpr(text: string): Expr | null {
  const hit = parsed.get(text);
  if (hit !== undefined) return hit;
  const p = new Parser(text);
  let e = p.or();
  if (e && !p.atEnd()) e = null;
  if (parsed.size > 4096) parsed.clear();
  parsed.set(text, e);
  return e;
}

/** What a metric reads; null when it can't be had (every comparison with it then fails). */
export type MetricRead = (metric: string, target: string) => number | null;
/** What a data table lookup reads (`table.col`, x, step); null when missing. */
export type DataRead = (ref: string, x: number, step: boolean) => number | null;
/** What an element's autonomous state reads (`target` anchor/id, or "" for own); null when unknown. */
export type ElemStateRead = (target: string) => string | null;

/** The value with these variables (a missing one is false). */
export function evaluate(e: Expr, state: Record<string, Var>, metric: MetricRead | null = null,
  data: DataRead | null = null, elemState: ElemStateRead | null = null): Var {
  switch (e.k) {
    case "lit": return e.v;
    case "name": return state[e.name] ?? false;
    case "metric": return metric?.(e.metric, e.target) ?? NaN;
    case "series": {
      const x = e.at ? num(evaluate(e.at, state, metric, data, elemState)) : (state.time !== undefined ? num(state.time) : NaN);
      return data?.(e.ref, x, e.step) ?? NaN;
    }
    case "state": return elemState?.(e.target) === e.name;
    case "not": return !truthy(evaluate(e.e, state, metric, data, elemState));
    case "neg": return -num(evaluate(e.e, state, metric, data, elemState));
    case "call": {
      const xs = e.args.map((a) => num(evaluate(a, state, metric, data, elemState)));
      const fold = (better: (a: number, b: number) => boolean): number => {
        if (xs.some(Number.isNaN)) return NaN;
        let out = xs[0];
        for (const x of xs.slice(1)) if (better(x, out)) out = x;
        return out;
      };
      switch (e.fn) {
        case "min": return fold((a, b) => a < b);
        case "max": return fold((a, b) => a > b);
        case "abs": return Math.abs(xs[0]);
        case "floor": return Math.floor(xs[0]);
        case "ceil": return Math.ceil(xs[0]);
        case "round": return Math.floor(xs[0] + 0.5);
        case "clock": return xs[0];
        default:
          if (xs.some(Number.isNaN)) return NaN;
          return xs[0] < xs[1] ? xs[1] : xs[0] > xs[2] ? xs[2] : xs[0];
      }
    }
    case "bin": {
      if (e.op === "&&") return truthy(evaluate(e.l, state, metric, data, elemState)) && truthy(evaluate(e.r, state, metric, data, elemState));
      if (e.op === "||") return truthy(evaluate(e.l, state, metric, data, elemState)) || truthy(evaluate(e.r, state, metric, data, elemState));
      const a = evaluate(e.l, state, metric, data, elemState), b = evaluate(e.r, state, metric, data, elemState);
      const x = num(a), y = num(b);
      switch (e.op) {
        case "+": return x + y;
        case "-": return x - y;
        case "*": return x * y;
        case "/": return x / y;
        case "%": return x % y;
      }
      // A comparison with something unknown fails, whichever way round.
      if (Number.isNaN(x) || Number.isNaN(y)) return false;
      switch (e.op) {
        case "<": return x < y;
        case "<=": return x <= y;
        case ">": return x > y;
        case ">=": return x >= y;
        case "==": return typeof a === "boolean" && typeof b === "boolean" ? a === b : x === y;
        default: return typeof a === "boolean" && typeof b === "boolean" ? a !== b : x !== y;
      }
    }
  }
}

/** The variable names it reads, in order, each once. */
export function exprNames(e: Expr): string[] {
  const out: string[] = [];
  const walk = (x: Expr): void => {
    switch (x.k) {
      case "name": if (!out.includes(x.name)) out.push(x.name); break;
      case "series": if (x.at) walk(x.at); else if (!out.includes("time")) out.push("time"); break;
      case "not": case "neg": walk(x.e); break;
      case "bin": walk(x.l); walk(x.r); break;
      case "call": x.args.forEach(walk); break;
    }
  };
  walk(e);
  return out;
}

/** The metrics it reads. */
export function exprMetrics(e: Expr): { metric: string; target: string }[] {
  const out: { metric: string; target: string }[] = [];
  const walk = (x: Expr): void => {
    switch (x.k) {
      case "metric": out.push({ metric: x.metric, target: x.target }); break;
      case "series": if (x.at) walk(x.at); break;
      case "not": case "neg": walk(x.e); break;
      case "bin": walk(x.l); walk(x.r); break;
      case "call": x.args.forEach(walk); break;
    }
  };
  walk(e);
  return out;
}

/** The `table.column` data series references it reads. */
export function exprSeries(e: Expr): string[] {
  const out: string[] = [];
  const walk = (x: Expr): void => {
    switch (x.k) {
      case "series": if (!out.includes(x.ref)) out.push(x.ref); if (x.at) walk(x.at); break;
      case "not": case "neg": walk(x.e); break;
      case "bin": walk(x.l); walk(x.r); break;
      case "call": x.args.forEach(walk); break;
    }
  };
  walk(e);
  return out;
}

/** The element state checks it reads (`state(target, name)`). */
export function exprStates(e: Expr): { target: string; name: string }[] {
  const out: { target: string; name: string }[] = [];
  const walk = (x: Expr): void => {
    switch (x.k) {
      case "state": out.push({ target: x.target, name: x.name }); break;
      case "series": if (x.at) walk(x.at); break;
      case "not": case "neg": walk(x.e); break;
      case "bin": walk(x.l); walk(x.r); break;
      case "call": x.args.forEach(walk); break;
    }
  };
  walk(e);
  return out;
}

const isDigit = (c: string | undefined) => c !== undefined && c >= "0" && c <= "9";
const isLetter = (c: string | undefined) => c !== undefined && (c === "_" || (c >= "a" && c <= "z") || (c >= "A" && c <= "Z"));

/** Recursive descent over the grammar, loosest first (ExprParser). */
class Parser {
  private s: string[];
  private i = 0;
  constructor(text: string) { this.s = [...text]; }

  atEnd(): boolean { this.skip(); return this.i === this.s.length; }
  private skip(): void { while (this.i < this.s.length && " \t\n\r".includes(this.s[this.i])) this.i++; }

  private eat(token: string): boolean {
    this.skip();
    const t = [...token];
    if (this.i + t.length > this.s.length) return false;
    for (let k = 0; k < t.length; k++) if (this.s[this.i + k] !== t[k]) return false;
    // `<` isn't `<=`, `!` isn't `!=`.
    if (t.length === 1 && this.s[this.i + 1] === "=" && "<>!=".includes(t[0])) return false;
    this.i += t.length;
    return true;
  }

  or(): Expr | null {
    let l = this.and();
    if (!l) return null;
    while (this.eat("||")) { const r = this.and(); if (!r) return null; l = { k: "bin", op: "||", l, r }; }
    return l;
  }

  private and(): Expr | null {
    let l = this.compare();
    if (!l) return null;
    while (this.eat("&&")) { const r = this.compare(); if (!r) return null; l = { k: "bin", op: "&&", l, r }; }
    return l;
  }

  private compare(): Expr | null {
    const l = this.sum();
    if (!l) return null;
    for (const op of ["<=", ">=", "==", "!=", "<", ">"]) {
      if (this.eat(op)) { const r = this.sum(); return r ? { k: "bin", op, l, r } : null; }
    }
    return l;
  }

  private sum(): Expr | null {
    let l = this.product();
    if (!l) return null;
    for (;;) {
      const op = this.eat("+") ? "+" : this.eat("-") ? "-" : null;
      if (!op) return l;
      const r = this.product();
      if (!r) return null;
      l = { k: "bin", op, l, r };
    }
  }

  private product(): Expr | null {
    let l = this.unary();
    if (!l) return null;
    for (;;) {
      const op = ["*", "/", "%"].find((o) => this.eat(o));
      if (!op) return l;
      const r = this.unary();
      if (!r) return null;
      l = { k: "bin", op, l, r };
    }
  }

  private unary(): Expr | null {
    if (this.eat("!")) { const e = this.unary(); return e ? { k: "not", e } : null; }
    if (this.eat("-")) { const e = this.unary(); return e ? { k: "neg", e } : null; }
    return this.primary();
  }

  private primary(): Expr | null {
    this.skip();
    if (this.i >= this.s.length) return null;
    if (this.eat("(")) {
      const e = this.or();
      return e && this.eat(")") ? e : null;
    }
    const s = this.s;
    const c = s[this.i];
    if (isDigit(c)) {
      const start = this.i;
      while (isDigit(s[this.i])) this.i++;
      if (s[this.i] === "." && isDigit(s[this.i + 1])) { this.i++; while (isDigit(s[this.i])) this.i++; }
      return { k: "lit", v: Number(s.slice(start, this.i).join("")) };
    }
    if (!isLetter(c)) return null;
    const start = this.i;
    while (isLetter(s[this.i]) || isDigit(s[this.i])) this.i++;
    const name = s.slice(start, this.i).join("");
    if (name.length > MAX_NAME) return null;
    let j = this.i;
    while (s[j] === " " || s[j] === "\t") j++;
    const called = s[j] === "(";
    if (METRIC_NAMES.includes(name)) {
      if (!called) return { k: "metric", metric: name, target: "" };
      this.eat("(");
      // The target is everything up to the closing parenthesis: an anchor or an id.
      const from = this.i;
      while (this.i < s.length && s[this.i] !== ")" && s[this.i] !== "(") this.i++;
      if (s[this.i] !== ")") return null;
      const target = s.slice(from, this.i).join("").replace(/^[ \t]+|[ \t]+$/g, "");
      this.i++;
      return { k: "metric", metric: name, target };
    }
    if ((name === "series" || name === "step") && called) {
      this.eat("(");
      const ident = (): string | null => {
        this.skip();
        if (!isLetter(s[this.i])) return null;
        const a = this.i;
        while (isLetter(s[this.i]) || isDigit(s[this.i])) this.i++;
        const id = s.slice(a, this.i).join("");
        return id.length <= MAX_NAME ? id : null;
      };
      const table = ident();
      if (!table || !this.eat(".")) return null;
      const col = ident();
      if (!col) return null;
      let at: Expr | null = null;
      if (this.eat(",")) { at = this.or(); if (!at) return null; }
      if (!this.eat(")")) return null;
      return { k: "series", ref: `${table}.${col}`, at, step: name === "step" };
    }
    if (name === "state" && called) {
      this.eat("(");
      const from = this.i;
      while (this.i < s.length && s[this.i] !== "," && s[this.i] !== ")" && s[this.i] !== "(") this.i++;
      const first = s.slice(from, this.i).join("").replace(/^[ \t]+|[ \t]+$/g, "");
      if (!first) return null;
      if (this.eat(",")) {
        const from2 = this.i;
        while (this.i < s.length && s[this.i] !== ")" && s[this.i] !== "(") this.i++;
        if (s[this.i] !== ")") return null;
        const second = s.slice(from2, this.i).join("").replace(/^[ \t]+|[ \t]+$/g, "");
        this.i++;
        if (!second) return null;
        return { k: "state", target: first, name: second };
      }
      if (s[this.i] !== ")") return null;
      this.i++;
      return { k: "state", target: "", name: first };
    }
    if (name in FUNCTIONS) {
      if (!called || !this.eat("(")) return null;
      const args: Expr[] = [];
      if (!this.eat(")")) {
        do { const a = this.or(); if (!a) return null; args.push(a); } while (this.eat(","));
        if (!this.eat(")")) return null;
      }
      const arity = FUNCTIONS[name];
      if (arity !== null ? args.length !== arity : args.length === 0) return null;
      return { k: "call", fn: name, args };
    }
    if (called) return null;
    if (name === "true") return { k: "lit", v: true };
    if (name === "false") return { k: "lit", v: false };
    return { k: "name", name };
  }
}

/** A variable's value as text shows it (Var.description): true or false, a number to two places. */
export function describeVar(v: Var): string {
  return typeof v === "boolean" ? (v ? "true" : "false") : formatTwo(v);
}

/** formatNumber(v, 2) (measure.ts, DottieDocument.number), here to keep this file free of imports. */
function formatTwo(v: number): string {
  const n = Math.floor(Math.abs(v) * 100 + 0.5);
  if (!(n < 1e15)) return v < 0 ? "-∞" : "∞";
  const whole = Math.floor(n / 100), part = n - whole * 100;
  let s = String(whole);
  if (part > 0) s += "." + String(part).padStart(2, "0").replace(/0+$/, "");
  return (v < 0 && n > 0 ? "-" : "") + s;
}

/** Seconds as a time of day, `13:05:00`, round the clock (PageState.clock); a dash for no number. */
export function clock(seconds: number): string {
  if (!Number.isFinite(seconds)) return "–";
  const s = Math.floor(seconds) % 86400, d = s < 0 ? s + 86400 : s;
  const two = (n: number) => String(n).padStart(2, "0");
  return `${two(Math.trunc(d / 3600))}:${two(Math.trunc(d / 60) % 60)}:${two(d % 60)}`;
}

/** `text` with each `{expression}` that reads only the page's variables and data tables replaced by its value
 * (PageState.filling, ADRs 0007, 0009). */
export function filling(text: string, values: Record<string, Var>,
  data: DataRead | null = null, scene: string | null = null, caption: string | null = null,
  elemState: ElemStateRead | null = null): string {
  if (!text.includes("{")) return text;
  let out = "", rest = text;
  for (let open = rest.indexOf("{"); open >= 0; open = rest.indexOf("{")) {
    out += rest.slice(0, open);
    const close = rest.indexOf("}", open);
    if (close < 0) { out += rest.slice(open); rest = ""; break; }
    const inner = rest.slice(open + 1, close).trim();
    if (inner === "caption" && caption !== null) {
      out += caption;
    } else if (inner === "scene" && scene !== null) {
      out += scene;
    } else if (inner === "state" && elemState?.("") != null) {
      out += elemState("")!;
    } else if (inner.startsWith("state(") && inner.endsWith(")") && elemState?.(inner.slice(6, -1).trim()) != null) {
      out += elemState(inner.slice(6, -1).trim())!;
    } else {
      const e = inner.includes("{") ? null : parseExpr(inner);
      const names = e ? exprNames(e) : [];
      if (e && exprMetrics(e).length === 0 && exprStates(e).length === 0 && names.length > 0 && names.every((n) => values[n] !== undefined)) {
        const v = evaluate(e, values, null, data);
        out += e.k === "call" && e.fn === "clock" ? clock(num(v)) : describeVar(v);
      }
      else out += rest.slice(open, close + 1);
    }
    rest = rest.slice(close + 1);
  }
  return out + rest;
}
