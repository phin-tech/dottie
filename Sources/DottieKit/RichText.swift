import Foundation
import CoreGraphics
import CoreText

/// Lightweight inline formatting for text boxes and shape/connector labels when `Style.richText == true`.
/// Supports `**bold**`, `*italic*`, and `[text](color)` where `color` is `#hex` or a palette name.
public enum RichText {
    public struct Span: Equatable, Sendable {
        public var text: String
        public var bold: Bool
        public var italic: Bool
        public var color: RGBA?
    }

    /// Parses one line of inline rich text into styled spans. Unmatched markers are kept as literal text.
    public static func parseLine(_ line: String, palette: [PaletteColor] = Theme.lightPalette) -> [Span] {
        parse(Array(line), bold: false, italic: false, color: nil, palette: palette)
    }

    /// Plain text with inline formatting markers stripped (for measurement / fallback).
    public static func plainText(_ source: String, palette: [PaletteColor] = Theme.lightPalette) -> String {
        source.split(separator: "\n", omittingEmptySubsequences: false)
            .map { parseLine(String($0), palette: palette).map(\.text).joined() }
            .joined(separator: "\n")
    }

    private static func resolveColor(_ raw: String, palette: [PaletteColor]) -> RGBA? {
        let s = raw.trimmingCharacters(in: .whitespaces)
        if let c = RGBA(hex: s) { return c }
        let lower = s.lowercased()
        return palette.first { $0.name.lowercased() == lower }?.color
    }

    private static func parse(_ chars: [Character], bold: Bool, italic: Bool, color: RGBA?, palette: [PaletteColor]) -> [Span] {
        var out: [Span] = []
        var buf = ""
        func flush() {
            guard !buf.isEmpty else { return }
            out.append(Span(text: buf, bold: bold, italic: italic, color: color))
            buf = ""
        }
        var i = 0
        let n = chars.count
        while i < n {
            // **bold**
            if i + 1 < n, chars[i] == "*", chars[i + 1] == "*" {
                if let end = findDoubleStar(chars, from: i + 2), end > i + 2 {
                    flush()
                    out.append(contentsOf: parse(Array(chars[(i + 2)..<end]), bold: true, italic: italic, color: color, palette: palette))
                    i = end + 2
                    continue
                }
            }
            // *italic*
            if chars[i] == "*" {
                if let end = findSingleStar(chars, from: i + 1), end > i + 1 {
                    flush()
                    out.append(contentsOf: parse(Array(chars[(i + 1)..<end]), bold: bold, italic: true, color: color, palette: palette))
                    i = end + 1
                    continue
                }
            }
            // [text](color)
            if chars[i] == "[" {
                if let closeBracket = findChar("]", in: chars, from: i + 1),
                   closeBracket > i + 1,
                   closeBracket + 1 < n, chars[closeBracket + 1] == "(",
                   let closeParen = findChar(")", in: chars, from: closeBracket + 2),
                   let c = resolveColor(String(chars[(closeBracket + 2)..<closeParen]), palette: palette) {
                    flush()
                    out.append(contentsOf: parse(Array(chars[(i + 1)..<closeBracket]), bold: bold, italic: italic, color: c, palette: palette))
                    i = closeParen + 1
                    continue
                }
            }
            buf.append(chars[i])
            i += 1
        }
        flush()
        return out
    }

    private static func findDoubleStar(_ chars: [Character], from start: Int) -> Int? {
        var i = start
        while i + 1 < chars.count {
            if chars[i] == "*", chars[i + 1] == "*" { return i }
            i += 1
        }
        return nil
    }

    private static func findSingleStar(_ chars: [Character], from start: Int) -> Int? {
        var i = start
        while i < chars.count {
            if chars[i] == "*" { return i }
            i += 1
        }
        return nil
    }

    private static func findChar(_ target: Character, in chars: [Character], from start: Int) -> Int? {
        var i = start
        while i < chars.count {
            if chars[i] == target { return i }
            i += 1
        }
        return nil
    }

    /// Builds a CoreText attributed string for `source` using base font/weight/italic/color and inline runs.
    static func attributedString(_ source: String, fontSize: Double, font family: String?,
                                 baseWeight: FontWeight, baseItalic: Bool, baseColor: CGColor,
                                 letterSpacing: Double? = nil,
                                 para: CTParagraphStyle, palette: [PaletteColor]) -> CFAttributedString {
        let out = NSMutableAttributedString()
        let lines = source.split(separator: "\n", omittingEmptySubsequences: false)
        func makeAttrs(font: CTFont, color: CGColor) -> [NSAttributedString.Key: Any] {
            var a: [NSAttributedString.Key: Any] = [
                NSAttributedString.Key(kCTFontAttributeName as String): font,
                NSAttributedString.Key(kCTForegroundColorAttributeName as String): color,
                NSAttributedString.Key(kCTParagraphStyleAttributeName as String): para,
            ]
            if let ls = letterSpacing, abs(ls) > 1e-9 {
                a[NSAttributedString.Key(kCTKernAttributeName as String)] = ls
            }
            return a
        }
        for (idx, line) in lines.enumerated() {
            if idx > 0 {
                let nlFont = Fonts.font(family, size: fontSize, weight: baseWeight, italic: baseItalic)
                out.append(NSAttributedString(string: "\n", attributes: makeAttrs(font: nlFont, color: baseColor)))
            }
            let spans = parseLine(String(line), palette: palette)
            if spans.isEmpty {
                let f = Fonts.font(family, size: fontSize, weight: baseWeight, italic: baseItalic)
                out.append(NSAttributedString(string: "", attributes: makeAttrs(font: f, color: baseColor)))
                continue
            }
            for span in spans {
                let w: FontWeight = span.bold ? .bold : baseWeight
                let it = span.italic || baseItalic
                let f = Fonts.font(family, size: fontSize, weight: w, italic: it)
                let col = span.color?.cgColor ?? baseColor
                out.append(NSAttributedString(string: span.text, attributes: makeAttrs(font: f, color: col)))
            }
        }
        return out
    }
}
