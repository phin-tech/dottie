// Text measurement as CoreText does it: advance widths plus kerning, word wrapping, and line heights from rounded
// ascent, descent and leading, for Helvetica Neue and the bundled handwriting fonts (Fonts.swift). Used for
// connector label boxes, packet pills and notes, so they come out the size Dottie makes them.

import type { PaletteColor, RGBA } from "./model.ts";
import { type Face, type FamilyMetrics, families } from "./metrics.ts";
import { LIGHT_PALETTE } from "./theme.ts";

export type { Face };

export const DEFAULT_FAMILY = "Helvetica Neue";
const CSS_FALLBACK = "Helvetica Neue, Helvetica, Arial, sans-serif";

/** The bundled handwriting fonts, by name. */
export const BUNDLED_FONTS: readonly string[] = Object.keys(families).filter((f) => f !== DEFAULT_FAMILY).sort();

/** The bundled family `font` (an element's `style.font`) names, matched without regard to case. */
export function bundledFamily(font: string | null | undefined): string | null {
  if (!font) return null;
  const lower = font.toLowerCase();
  return BUNDLED_FONTS.find((f) => f.toLowerCase() === lower) ?? null;
}

/** The measurements text in `font` is laid out with: a bundled font's own, else Helvetica Neue's (a font of one's
 * own isn't embedded, and dottie.js can't measure it, so it is laid out as Helvetica Neue). */
export function familyMetrics(font: string | null | undefined): FamilyMetrics {
  return families[bundledFamily(font) ?? DEFAULT_FAMILY];
}

/** The face text that is `bold`/`weight` and `italic` is set in: that face, or nearest available fallback. */
export function faceOf(fam: FamilyMetrics, bold: boolean | "regular" | "medium" | "semibold" | "bold", italic: boolean): Face {
  const weight = typeof bold === "boolean" ? (bold ? "bold" : "regular") : bold;
  const want: Face = italic
    ? (weight === "bold" || weight === "semibold" ? "boldItalic" : "italic")
    : weight;
  if (fam.faces[want]) return want;
  if (want === "semibold" && fam.faces.bold) return "bold";
  if (want === "boldItalic") return fam.faces.bold ? "bold" : fam.faces.italic ? "italic" : "regular";
  return "regular";
}

/** The SVG `font-family` for text in `font`: its name, then the fallbacks (Fonts.cssFamily). */
export function cssFamily(font: string | null | undefined): string {
  if (!font) return CSS_FALLBACK;
  const name = [...(bundledFamily(font) ?? font)].filter((c) => !"\"'<>&;{}\\".includes(c)).join("");
  if (name === "") return CSS_FALLBACK;
  return `${/^[\p{L}\p{N} -]+$/u.test(name) ? name : `'${name}'`}, ${CSS_FALLBACK}`;
}

/** Width of a run of text at `fontSize`, kerned (with optional extra `letterSpacing` in points). */
export function measure(s: string, fontSize: number, face: Face = "regular", font?: string | null, letterSpacing = 0): number {
  const fam = familyMetrics(font);
  const f = fam.faces[face] ?? fam.faces.regular;
  const fallback = f.w["n"];
  let w = 0;
  let prev = "";
  let count = 0;
  for (const ch of s) {
    w += f.w[ch] ?? fallback;
    if (prev) w += f.k[prev + ch] ?? 0;
    prev = ch;
    count++;
  }
  return (w * fontSize) / 1000 + (count > 1 && letterSpacing ? (count - 1) * letterSpacing : 0);
}

/** Height of one line, and what each further line adds, for the regular face: CoreText puts baselines on
 * rounded ascents, descents and leadings, and the frame ends below the last line's descent, rounded up. */
export function lineHeights(fontSize: number, font?: string | null): [number, number] {
  const m = familyMetrics(font).faces.regular;
  const a = Math.round(m.ascent * fontSize), d = Math.round(m.descent * fontSize), l = Math.round(m.leading * fontSize);
  return [a + Math.ceil(m.descent * fontSize - 1e-9), a + d + l];
}

/** Whether a line may break after `ch` when `next` follows (Unicode line breaking as CoreText does it: after
 * a space, and after a slash or hyphen not followed by a digit, a space or another of itself). */
export function breaksAfter(ch: string, next: string): boolean {
  if (ch === " ") return true;
  return (ch === "/" || ch === "-") && next !== "" && !/[\d\s/-]/.test(next);
}

/** `para` cut into pieces that each end where a line may break. */
function pieces(para: string): string[] {
  const chars = [...para];
  const out: string[] = [];
  let cur = "";
  chars.forEach((ch, i) => {
    cur += ch;
    const next = chars[i + 1] ?? "";
    // Spaces stay with the piece they follow, so they hang at the end of a line.
    if (breaksAfter(ch, next) && next !== " ") { out.push(cur); cur = ""; }
  });
  if (cur || out.length === 0) out.push(cur);
  return out;
}

/** `measure` of each prefix of `chars`: entry n is the width of the first n characters. */
function prefixWidths(chars: string[], fontSize: number, face: Face, font?: string | null): number[] {
  const fam = familyMetrics(font);
  const f = fam.faces[face] ?? fam.faces.regular;
  const fallback = f.w["n"];
  const out = [0];
  let w = 0;
  let prev = "";
  for (const ch of chars) {
    w += f.w[ch] ?? fallback;
    if (prev) w += f.k[prev + ch] ?? 0;
    prev = ch;
    out.push((w * fontSize) / 1000);
  }
  return out;
}

/** Lines `s` wraps into within `maxWidth` (or inside a piece too long for a line). */
export function wrap(s: string, fontSize: number, maxWidth: number, face: Face = "regular", font?: string | null): string[] {
  const width = (t: string): number => measure(t, fontSize, face, font);
  const out: string[] = [];
  for (const para of s.split(/\r\n|\n|\r|\u2028|\u2029/)) {
    let line = "";
    for (const piece of pieces(para)) {
      const candidate = line + piece;
      if (line === "" || width(candidate.trimEnd()) <= maxWidth) { line = candidate; }
      else { out.push(line); line = piece; }
      // A piece wider than the line breaks between characters.
      // It takes the longest prefix that fits (at least one character), found from the widths of every prefix,
      // summed once in the order `measure` sums them, so they come out exactly as measuring each would.
      while (width(line.trimEnd()) > maxWidth && [...line.trimEnd()].length > 1) {
        const chars = [...line];
        const prefix = prefixWidths(chars, fontSize, face, font);
        let n = chars.length - 1;
        while (n > 1 && prefix[n] > maxWidth) n--;
        out.push(chars.slice(0, n).join(""));
        line = chars.slice(n).join("");
      }
    }
    out.push(line);
  }
  return out;
}

/** The size CoreText suggests for `s` wrapped at `maxWidth`, rounded up (Renderer.textSize). */
export function textSize(s: string, fontSize: number, maxWidth: number, font?: string | null, face: Face = "regular", letterSpacing = 0): { width: number; height: number } {
  if (s === "") return { width: 0, height: 0 };
  const f = faceOf(familyMetrics(font), face === "bold" || face === "boldItalic" ? "bold" : face === "medium" ? "medium" : face === "semibold" ? "semibold" : "regular", face === "italic" || face === "boldItalic");
  const lines = wrap(s, fontSize, maxWidth, f, font);
  const width = Math.max(...lines.map((l) => measure(l.trimEnd(), fontSize, f, font, letterSpacing)));
  const [first, next] = lineHeights(fontSize, font);
  return { width: Math.ceil(width - 1e-9), height: Math.ceil(first + next * (lines.length - 1) - 1e-9) };
}

export interface RichSpan { text: string; bold: boolean; italic: boolean; color: RGBA | null }

function parseHexColor(raw: string): RGBA | null {
  const s = raw.trim().replace(/^#/, "");
  if (s.length === 3 && /^[0-9a-fA-F]{3}$/.test(s)) {
    return { r: parseInt(s[0] + s[0], 16) / 255, g: parseInt(s[1] + s[1], 16) / 255, b: parseInt(s[2] + s[2], 16) / 255, a: 1 };
  }
  if (s.length === 6 && /^[0-9a-fA-F]{6}$/.test(s)) {
    return { r: parseInt(s.slice(0, 2), 16) / 255, g: parseInt(s.slice(2, 4), 16) / 255, b: parseInt(s.slice(4, 6), 16) / 255, a: 1 };
  }
  if (s.length === 8 && /^[0-9a-fA-F]{8}$/.test(s)) {
    return { r: parseInt(s.slice(0, 2), 16) / 255, g: parseInt(s.slice(2, 4), 16) / 255, b: parseInt(s.slice(4, 6), 16) / 255, a: parseInt(s.slice(6, 8), 16) / 255 };
  }
  return null;
}

function resolveRichColor(raw: string, palette: PaletteColor[]): RGBA | null {
  const s = raw.trim();
  if (s.startsWith("#")) return parseHexColor(s);
  const lower = s.toLowerCase();
  return palette.find((p) => p.name.toLowerCase() === lower)?.color ?? null;
}

function parseRich(chars: string[], bold: boolean, italic: boolean, col: RGBA | null, palette: PaletteColor[]): RichSpan[] {
  const out: RichSpan[] = [];
  let buf = "";
  const flush = (): void => { if (buf) { out.push({ text: buf, bold, italic, color: col }); buf = ""; } };
  let i = 0;
  const n = chars.length;
  while (i < n) {
    if (i + 1 < n && chars[i] === "*" && chars[i + 1] === "*") {
      let end = -1;
      for (let j = i + 2; j + 1 < n; j++) { if (chars[j] === "*" && chars[j + 1] === "*") { end = j; break; } }
      if (end > i + 2) {
        flush();
        out.push(...parseRich(chars.slice(i + 2, end), true, italic, col, palette));
        i = end + 2;
        continue;
      }
    }
    if (chars[i] === "*") {
      const end = chars.indexOf("*", i + 1);
      if (end > i + 1) {
        flush();
        out.push(...parseRich(chars.slice(i + 1, end), bold, true, col, palette));
        i = end + 1;
        continue;
      }
    }
    if (chars[i] === "[") {
      const cb = chars.indexOf("]", i + 1);
      if (cb > i + 1 && cb + 1 < n && chars[cb + 1] === "(") {
        const cp = chars.indexOf(")", cb + 2);
        if (cp > cb + 2) {
          const resolved = resolveRichColor(chars.slice(cb + 2, cp).join(""), palette);
          if (resolved) {
            flush();
            out.push(...parseRich(chars.slice(i + 1, cb), bold, italic, resolved, palette));
            i = cp + 1;
            continue;
          }
        }
      }
    }
    buf += chars[i];
    i++;
  }
  flush();
  return out;
}

/** Parses one line of inline rich text (**bold**, *italic*, [text](color)) matching RichText.swift. */
export function parseRichLine(line: string, palette: PaletteColor[] = LIGHT_PALETTE): RichSpan[] {
  return parseRich([...line], false, false, null, palette);
}

/** Strips inline rich text markers for measurement. */
export function richPlainText(source: string, palette: PaletteColor[] = LIGHT_PALETTE): string {
  return source.split("\n").map((l) => parseRichLine(l, palette).map((s) => s.text).join("")).join("\n");
}
