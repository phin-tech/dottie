import SwiftUI
import AppKit
import DottieKit

/// Editing the selection's look, shared by the context bar and the inspector's Style tab so both behave the same:
/// with nothing selected it edits the style for new shapes, and while posing an animation its edits become keys
/// at that frame.
@MainActor
struct SelectionStyle {
    var document: DrawingDocument
    var selection: Set<UUID>
    var newStyle: Binding<Style>
    var newRouting: Binding<Routing>
    var undoManager: UndoManager?
    /// While posing an animation, the controls show that frame's values and edits become keys there.
    var pose: Double?
    var frameCache: FrameCache
    var colorScheme: ColorScheme

    /// The page as the canvas shows it: the posed frame while posing, else the page itself.
    var shown: DottieDocument {
        guard let t = pose else { return document.model }
        return frameCache.frame(of: document.model, at: t)
    }
    var selected: [Element] { shown.elements.filter { selection.contains($0.id) } }
    var selectedConnectors: [Element] { selected.filter { $0.kind == .connector } }

    /// Edits the shown page as one undo step; while posing, animatable changes become keys (see `applyingPose`).
    func edit(_ name: String, _ change: (inout DottieDocument) -> Void) {
        var next = shown
        change(&next)
        let page = pose.map { document.model.applyingPose(next, at: $0) } ?? next
        document.commit(page, actionName: name, undoManager: undoManager)
    }

    /// Edits the selection when there is one, otherwise the style used for new shapes.
    func binding<T>(_ kp: WritableKeyPath<Style, T>, _ name: String) -> Binding<T> {
        Binding(
            get: { selected.first?.style[keyPath: kp] ?? newStyle.wrappedValue[keyPath: kp] },
            set: { value in
                newStyle.wrappedValue[keyPath: kp] = value
                // A color picked by hand for new shapes isn't a palette color any more.
                if kp == \Style.fill { newStyle.wrappedValue.named?.fill = nil }
                guard !selection.isEmpty else { return }
                edit(name) { next in
                    for i in next.elements.indices where selection.contains(next.elements[i].id) {
                        next.elements[i].style[keyPath: kp] = value
                    }
                }
            })
    }

    /// Sketchy (roughness 1) vs clean (0); the slider fine-tunes sketchy.
    var look: Binding<Bool> {
        let r = binding(\.roughness, "Change Look")
        return Binding(get: { r.wrappedValue > 0 }, set: { r.wrappedValue = $0 ? 1 : 0 })
    }

    var isSketchy: Bool { look.wrappedValue }

    func color(_ kp: WritableKeyPath<Style, RGBA>, _ name: String) -> Binding<Color> {
        color(binding(kp, name))
    }

    /// The stroke color, which also colors the labels of the shapes and connectors it is set on (clearing their
    /// own text color), as in Excalidraw.
    var stroke: Binding<Color> {
        let raw = binding(\.stroke, "Change Stroke Color")
        return color(Binding(get: { raw.wrappedValue }, set: { value in
            newStyle.wrappedValue.stroke = value
            newStyle.wrappedValue.textColor = nil
            newStyle.wrappedValue.named?.stroke = nil
            newStyle.wrappedValue.named?.textColor = nil
            guard !selection.isEmpty else { return }
            edit("Change Stroke Color") { next in
                for i in next.elements.indices where selection.contains(next.elements[i].id) {
                    next.elements[i].style.stroke = value
                    next.elements[i].style.textColor = nil
                }
            }
        }))
    }

    /// The color text is drawn in: a shape's or connector's label color, which follows the stroke until set, and a
    /// text box's or note's stroke, which is its text.
    var text: Binding<Color> {
        color(Binding(
            get: {
                guard let e = selected.first else { return newStyle.wrappedValue.textColor ?? newStyle.wrappedValue.stroke }
                return e.labelColor
            },
            set: { value in
                newStyle.wrappedValue.textColor = value
                newStyle.wrappedValue.named?.textColor = nil
                guard !selection.isEmpty else { return }
                edit("Change Text Color") { next in
                    for i in next.elements.indices where selection.contains(next.elements[i].id) {
                        if [.text, .note].contains(next.elements[i].kind) { next.elements[i].style.stroke = value }
                        else { next.elements[i].style.textColor = value }
                    }
                }
            }))
    }

    /// Whether labels take the stroke color. Turning it off gives them the stroke's color as their own, to change.
    var textFollowsStroke: Binding<Bool> {
        let labelled = selected.filter { ![.text, .note].contains($0.kind) }
        return Binding(
            get: { selected.isEmpty ? newStyle.wrappedValue.textColor == nil : labelled.allSatisfy { $0.style.textColor == nil } },
            set: { follow in
                newStyle.wrappedValue.textColor = follow ? nil : newStyle.wrappedValue.stroke
                guard !labelled.isEmpty else { return }
                edit(follow ? "Match Text to Stroke" : "Separate Text Color") { next in
                    for i in next.elements.indices where selection.contains(next.elements[i].id)
                        && ![.text, .note].contains(next.elements[i].kind) {
                        next.elements[i].style.textColor = follow ? nil : next.elements[i].style.stroke
                    }
                }
            })
    }

    /// Whether anything selected (or the next shape) has a label that can follow its stroke.
    var hasLabels: Bool { selected.isEmpty || selected.contains { ![.text, .note, .image, .freehand, .symbol].contains($0.kind) } }

    /// Whether the selection is only text boxes, which have no outline: their one color is their text's.
    var onlyTextBoxes: Bool { !selected.isEmpty && selected.allSatisfy { $0.kind == .text } }

    private func color(_ raw: Binding<RGBA>) -> Binding<Color> {
        Binding(
            get: { var c = raw.wrappedValue
                if c.isAutomaticInk { c = colorScheme == .dark ? .inkOnDark : .black }
                return Color(.sRGB, red: c.r, green: c.g, blue: c.b, opacity: c.a) },
            set: { color in
                let ns = NSColor(color).usingColorSpace(.sRGB) ?? .black
                raw.wrappedValue = RGBA(r: ns.redComponent, g: ns.greenComponent, b: ns.blueComponent, a: ns.alphaComponent)
            })
    }

    /// Whether the selection (or the next shape) can hold text: pictures, freehand strokes and symbol copies can't.
    var hasText: Bool { selected.isEmpty || selected.contains { ![.image, .freehand, .symbol].contains($0.kind) } }

    /// Whether the selection (or the next shape) has a fill: a picture has none.
    var hasFill: Bool { selected.isEmpty || !selected.allSatisfy { $0.kind == .image } }

    func editConnectors(_ name: String, _ change: (inout ConnectorData) -> Void) {
        edit(name) { next in
            for i in next.elements.indices where selection.contains(next.elements[i].id) {
                if var c = next.elements[i].connector { change(&c); next.elements[i].connector = c }
            }
        }
    }

    var routing: Binding<Routing> {
        Binding(get: { selectedConnectors.first?.connector?.routing ?? newRouting.wrappedValue },
                set: { r in newRouting.wrappedValue = r; if !selectedConnectors.isEmpty { editConnectors("Change Routing") { $0.setRouting(r) } } })
    }

    /// Whether the selected connectors hop over the ones beneath them; with none selected, whether new ones will.
    var hops: Binding<Bool> {
        Binding(get: { selectedConnectors.isEmpty ? Pref.bool(Pref.hops, default: true) : selectedConnectors.first?.connector?.hops == true },
                set: { on in
                    if selectedConnectors.isEmpty { UserDefaults.standard.set(on, forKey: Pref.hops); return }
                    editConnectors(on ? "Hop Over Crossings" : "Stop Hopping") { $0.hops = on ? true : nil }
                })
    }

    /// The palette name the selection's (or the next shape's) color has, if it has one.
    func named(_ field: WritableKeyPath<ColorNames, String?>) -> String? {
        (selected.first?.style ?? newStyle.wrappedValue).named?[keyPath: field]
    }

    /// Gives the selection (or the next shape) a palette color by name, so it follows the palette (ADR 0005).
    func name(_ field: WritableKeyPath<ColorNames, String?>, _ p: PaletteColor) {
        func apply(_ s: inout Style) {
            var n = s.named ?? ColorNames()
            n[keyPath: field] = p.name
            switch field {
            case \ColorNames.fill: s.fill = p.color
            case \ColorNames.stroke: s.stroke = p.color; if s.textColor == nil { n.textColor = nil }
            default: s.textColor = p.color
            }
            s.named = n
        }
        apply(&newStyle.wrappedValue)
        guard !selection.isEmpty else { return }
        edit("Use \(p.name)") { next in
            for i in next.elements.indices where selection.contains(next.elements[i].id) { apply(&next.elements[i].style) }
        }
    }

    /// Whether the selected elbow connectors go round the shapes in their way.
    var avoid: Binding<Bool> {
        Binding(get: { selectedConnectors.first?.connector?.avoid == true },
                set: { on in editConnectors(on ? "Go Round Shapes" : "Go Through Shapes") { $0.avoid = on ? true : nil } })
    }

    var hasBends: Bool { selectedConnectors.contains { $0.connector?.waypoints != nil } }

    func removeBends() { editConnectors("Remove Bends") { $0.waypoints = nil } }

    func head(_ kp: WritableKeyPath<ConnectorData, Arrowhead>, _ name: String) -> Binding<Arrowhead> {
        let fallback: Arrowhead = kp == \ConnectorData.endHead ? .arrow : .none
        return Binding(get: { selectedConnectors.first?.connector?[keyPath: kp] ?? fallback },
                       set: { v in editConnectors(name) { $0[keyPath: kp] = v } })
    }

    var midHead: Binding<Arrowhead> {
        Binding(get: { selectedConnectors.first?.connector?.midHead ?? .none },
                set: { v in editConnectors("Change Mid Arrowhead") { $0.midHead = v == .none ? nil : v } })
    }

    var cornerRadius: Binding<Double> {
        let raw = binding(\.cornerRadius, "Change Corner Radius")
        return Binding(get: { raw.wrappedValue ?? 0 }, set: { raw.wrappedValue = $0 > 0 ? $0.rounded() : nil })
    }

    var fontWeight: Binding<FontWeight> {
        let raw = binding(\.fontWeight, "Change Font Weight")
        return Binding(get: { raw.wrappedValue ?? .regular }, set: { raw.wrappedValue = $0 == .regular ? nil : $0 })
    }

    var italic: Binding<Bool> {
        let raw = binding(\.italic, "Toggle Italic")
        return Binding(get: { raw.wrappedValue == true }, set: { raw.wrappedValue = $0 ? true : nil })
    }

    var richText: Binding<Bool> {
        let raw = binding(\.richText, "Toggle Rich Text")
        return Binding(get: { raw.wrappedValue == true }, set: { raw.wrappedValue = $0 ? true : nil })
    }

    var letterSpacing: Binding<Double> {
        let raw = binding(\.letterSpacing, "Change Letter Spacing")
        return Binding(get: { raw.wrappedValue ?? 0 }, set: { raw.wrappedValue = abs($0) > 0.05 ? ($0 * 2).rounded() / 2 : nil })
    }

    var textAlign: Binding<DottieKit.TextAlign> {
        let raw = binding(\.textAlign, "Change Text Alignment")
        let fallback: DottieKit.TextAlign = selected.first?.kind == .text ? .left : .center
        return Binding(get: { raw.wrappedValue ?? fallback }, set: { raw.wrappedValue = $0 })
    }

    var shadow: Binding<DottieKit.ShadowStyle> {
        let raw = binding(\.shadow, "Change Shadow")
        return Binding(get: { raw.wrappedValue ?? .none }, set: { raw.wrappedValue = $0 == .none ? nil : $0 })
    }

    /// Applies the modern editorial look preset to new shapes (and the page when nothing is selected).
    func applyModernPreset() {
        newStyle.wrappedValue = .modern
        if selection.isEmpty {
            edit("Apply Modern Style") { next in
                try? DiagramOps.applyStylePreset(&next, preset: "modern")
            }
        } else {
            let ids = Array(selection)
            edit("Apply Modern Style") { next in
                try? DiagramOps.applyStylePreset(&next, preset: "modern", ids: ids)
            }
        }
    }
}

/// The choices the style controls offer, written once for the bar and the Style tab.
enum StyleChoices {
    static let fills: [(DottieKit.FillStyle, String)] = [(.solid, "Solid"), (.hachure, "Hachure"), (.crossHatch, "Cross"), (.grid, "Grid")]
    static let dashes: [(DashStyle, String)] = [(.solid, "Solid"), (.dashed, "Dashed"), (.dotted, "Dotted")]
    static let routings: [(Routing, String)] = [(.straight, "Straight"), (.curved, "Curved"), (.elbow, "Elbow")]
    static let heads: [(Arrowhead, String)] = [(.none, "None"), (.arrow, "Arrow"), (.triangle, "Triangle"), (.dot, "Dot"), (.bar, "Bar")]
    static let weights: [(FontWeight, String)] = [(.regular, "Regular"), (.medium, "Medium"), (.semibold, "Semibold"), (.bold, "Bold")]
    static let shadows: [(DottieKit.ShadowStyle, String)] = [(.none, "None"), (.subtle, "Subtle"), (.card, "Card"), (.lifted, "Lifted")]
}

/// The font text is set in: Helvetica Neue, one of the fonts Dottie bundles (and embeds in exports),
/// or one installed on this Mac, which exports name but never embed.
struct FontMenu: View {
    @Binding var font: String?
    private static let installed = Fonts.installedFamilies()

    var body: some View {
        Menu(font.map { Fonts.bundledFamily($0) ?? $0 } ?? Fonts.defaultFamily) {
            item(nil, Fonts.defaultFamily)
            Section("Clean") {
                ForEach(Fonts.cleanBundled, id: \.self) { item($0, $0) }
            }
            Section("Handwriting") {
                ForEach(Fonts.handwritingBundled, id: \.self) { item($0, $0) }
            }
            Menu("On This Mac") {
                ForEach(Self.installed, id: \.self) { item($0, $0) }
            }
            .help("Exports name the font but don't carry it, so a viewer without it sees Helvetica Neue")
        }
        .fixedSize()
        .help("Font")
    }

    private func item(_ value: String?, _ title: String) -> some View {
        Toggle(title, isOn: Binding(get: { Fonts.bundledFamily(font) ?? font == value }, set: { if $0 { font = value } }))
    }
}

/// Text sizes the menus offer; the Style tab's slider sets any.
enum TextSizes {
    static let common: [Double] = [10, 12, 14, 16, 18, 20, 24, 32, 48, 64]
}

/// A slider with its value written beside it.
struct ValueSlider: View {
    var title: String
    @Binding var value: Double
    var range: ClosedRange<Double>
    var format: (Double) -> String

    var body: some View {
        LabeledContent(title) {
            HStack(spacing: 8) {
                Slider(value: $value, in: range).labelsHidden()
                Text(format(value)).monospacedDigit().foregroundStyle(.secondary).frame(width: 40, alignment: .trailing)
            }
        }
    }
}
