import SwiftUI
import DottieKit

/// A smart contextual strip over the canvas. When the Style inspector is hidden (or another tab is active), it
/// offers quick styling with palette-aware color popovers; when the Style inspector is visible, it avoids duplicating
/// those controls and instead surfaces high-frequency contextual actions (Align, Distribute, Group, Container,
/// Z-order, Symbol playback).
struct ContextBar: View {
    @ObservedObject var document: DrawingDocument
    var style: SelectionStyle
    var tool: Tool
    var undoManager: UndoManager?
    var styleInspectorVisible: Bool = false
    var actions: EditorActions? = nil
    var onResetStyle: (() -> Void)? = nil
    var onOpenPalette: (() -> Void)? = nil

    private var selected: [Element] { style.selected }
    private var copy: Element? { selected.count == 1 && selected[0].kind == .symbol ? selected[0] : nil }
    private var onlyCopies: Bool { !selected.isEmpty && selected.allSatisfy { $0.kind == .symbol } }
    private var onlyNotes: Bool { tool == .note || (!selected.isEmpty && selected.allSatisfy { $0.kind == .note }) }
    private var showsConnector: Bool { tool == .connector && selected.isEmpty || !style.selectedConnectors.isEmpty }
    private var onlyConnectors: Bool { showsConnector && selected.allSatisfy { $0.kind == .connector } }

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 10) {
                Label(title, systemImage: icon)
                    .font(.callout)
                    .fontWeight(.semibold)
                    .lineLimit(1)
                    .frame(maxWidth: 160, alignment: .leading)
                    .fixedSize(horizontal: true, vertical: false)

                if selected.count >= 2, let actions {
                    multiSelectActions(actions)
                }

                if !styleInspectorVisible {
                    quickStyleBar
                } else {
                    contextualActionsBar
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 5)
        }
        // A sideways scroll view has no height of its own; without one the bar collapses to nothing.
        .frame(height: 36)
        .controlSize(.small)
        .background(.regularMaterial)
    }

    // MARK: - Multi-selection Align, Distribute & Grouping

    @ViewBuilder
    private func multiSelectActions(_ actions: EditorActions) -> some View {
        BarDivider()
        HStack(spacing: 2) {
            IconButton("align.horizontal.left", help: "Align Left") { actions.align(.left) }
            IconButton("align.horizontal.center", help: "Center Horizontally") { actions.align(.centerX) }
            IconButton("align.horizontal.right", help: "Align Right") { actions.align(.right) }
            IconButton("align.vertical.top", help: "Align Top") { actions.align(.top) }
            IconButton("align.vertical.center", help: "Center Vertically") { actions.align(.centerY) }
            IconButton("align.vertical.bottom", help: "Align Bottom") { actions.align(.bottom) }
        }
        if selected.count >= 3 {
            BarDivider()
            HStack(spacing: 2) {
                IconButton("distribute.horizontal", help: "Distribute Horizontally") { actions.distribute(.horizontal) }
                IconButton("distribute.vertical", help: "Distribute Vertically") { actions.distribute(.vertical) }
            }
        }
        BarDivider()
        HStack(spacing: 4) {
            Button(actions.grouped ? "Ungroup" : "Group") {
                if actions.grouped { actions.ungroup() } else { actions.group() }
            }
            .help(actions.grouped ? "Ungroup (⇧⌥⌘G)" : "Group (⌥⌘G)")
            Button("Container") { actions.contain() }
                .help("Put in Container (⌥⌘K)")
            Button("Symbol") { actions.makeSymbol() }
                .help("Convert to Symbol (F8)")
        }
    }

    // MARK: - Contextual Actions (when Style Inspector is already visible)

    @ViewBuilder
    private var contextualActionsBar: some View {
        if let copy, let symbol = copy.symbol.flatMap({ document.model.symbolIndex[$0] }) {
            BarDivider()
            if !symbol.isButton, (symbol.timeline?.duration ?? 0) > 0 {
                Picker("Plays", selection: playback(copy)) {
                    Text("Over and over").tag(SymbolPlayback.loop)
                    Text("Once").tag(SymbolPlayback.once)
                    Text("Stands still").tag(SymbolPlayback.still)
                    Text("When clicked").tag(SymbolPlayback.click)
                }
                .fixedSize()
            }
            Button("Edit Symbol") { document.editSymbol(of: copy.id) }
                .help("Edit the symbol itself; every copy changes")
            if let actions {
                Button("Break Apart") { actions.breakApart() }
                    .help("Turn this copy into plain shapes (⌘B)")
            }
        } else if selected.count == 1, let actions {
            BarDivider()
            HStack(spacing: 2) {
                IconButton("square.3.layers.3d.top.filled", help: "Bring to Front (⌥⌘F)") { actions.reorder(.toFront) }
                IconButton("square.2.layers.3d.top.filled", help: "Bring Forward") { actions.reorder(.forward) }
                IconButton("square.2.layers.3d.bottom.filled", help: "Send Backward") { actions.reorder(.backward) }
                IconButton("square.3.layers.3d.bottom.filled", help: "Send to Back (⌥⌘B)") { actions.reorder(.toBack) }
            }
            BarDivider()
            HStack(spacing: 6) {
                if selected[0].kind != .connector {
                    Button("Container") { actions.contain() }
                        .help("Put in Container (⌥⌘K)")
                }
                Button("Symbol") { actions.makeSymbol() }
                    .help("Convert to Symbol (F8)")
                Button("Link…") { actions.linkToElement() }
                    .help("Click a shape to link to")
            }
        } else if selected.isEmpty {
            BarDivider()
            Text(style.isSketchy ? "Sketchy" : "Clean")
                .font(.caption)
                .foregroundStyle(.secondary)
            if let onResetStyle {
                Button("Reset Style", action: onResetStyle)
                    .help("Reset the default style for new shapes")
            }
            if let onOpenPalette {
                BarDivider()
                Button {
                    onOpenPalette()
                } label: {
                    HStack(spacing: 5) {
                        Text("Commands")
                            .font(.caption.weight(.medium))
                        Text("⌘K")
                            .font(.system(size: 10, weight: .semibold, design: .rounded))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 4)
                            .padding(.vertical, 1)
                            .background(Color.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(Color.primary.opacity(0.10), lineWidth: 0.5))
                }
                .buttonStyle(TactilePressButtonStyle())
                .help("Open Command Palette (⌘K)")
            }
        }
    }

    // MARK: - Quick Style Bar (when Style Inspector is hidden or another tab is active)

    @ViewBuilder
    private var quickStyleBar: some View {
        if let copy, let symbol = copy.symbol.flatMap({ document.model.symbolIndex[$0] }) {
            BarDivider()
            if !symbol.isButton, (symbol.timeline?.duration ?? 0) > 0 {
                Picker("Plays", selection: playback(copy)) {
                    Text("Over and over").tag(SymbolPlayback.loop)
                    Text("Once").tag(SymbolPlayback.once)
                    Text("Stands still").tag(SymbolPlayback.still)
                    Text("When clicked").tag(SymbolPlayback.click)
                }
                .fixedSize()
            }
            Button("Edit Symbol") { document.editSymbol(of: copy.id) }
                .help("Edit the symbol itself; every copy changes")
        }
        if onlyCopies {
            BarDivider()
            opacity
        } else {
            BarDivider()
            Picker("Look", selection: style.look) {
                Text("Sketchy").tag(true)
                Text("Clean").tag(false)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
            // Each part with its own color: the outline, the fill, the text.
            if !style.onlyTextBoxes {
                BarDivider()
                labeled("Stroke") {
                    ColorSwatchPopover(
                        title: "Stroke Color",
                        color: style.stroke,
                        palette: document.model.palette,
                        chosenName: style.named(\.stroke),
                        onPickPalette: { style.name(\.stroke, $0) }
                    )
                    width
                    dashMenu
                }
            }
            if onlyNotes {
                BarDivider()
                labeled("Fill") { NoteSwatches(fill: style.binding(\.fill, "Change Note Color")) }
            } else if style.hasFill && !onlyConnectors && !style.onlyTextBoxes {
                BarDivider()
                labeled("Fill") {
                    ColorSwatchPopover(
                        title: "Fill Color",
                        color: style.color(\.fill, "Change Fill Color"),
                        palette: document.model.palette,
                        chosenName: style.named(\.fill),
                        supportsOpacity: true,
                        allowClear: true,
                        onPickPalette: { style.name(\.fill, $0) }
                    )
                    fillMenu
                }
            }
            if style.hasText {
                BarDivider()
                labeled("Text") {
                    ColorSwatchPopover(
                        title: "Text Color",
                        color: style.text,
                        palette: document.model.palette,
                        chosenName: style.named(\.textColor),
                        dimmed: style.hasLabels && !style.onlyTextBoxes && style.textFollowsStroke.wrappedValue,
                        onPickPalette: { style.name(\.textColor, $0) }
                    )
                    if style.hasLabels && !style.onlyTextBoxes { followStroke }
                    FontMenu(font: style.binding(\.font, "Change Font"))
                    textSize
                }
            }
            BarDivider()
            opacity
        }
        if showsConnector {
            BarDivider()
            Picker("Routing", selection: style.routing) {
                ForEach(StyleChoices.routings, id: \.0) { Text($0.1).tag($0.0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
            labeled("Ends") {
                Picker("Start", selection: style.head(\.startHead, "Change Start Arrowhead")) {
                    ForEach(StyleChoices.heads, id: \.0) { Text($0.1).tag($0.0) }
                }
                .labelsHidden()
                .fixedSize()
                Picker("End", selection: style.head(\.endHead, "Change End Arrowhead")) {
                    ForEach(StyleChoices.heads, id: \.0) { Text($0.1).tag($0.0) }
                }
                .labelsHidden()
                .fixedSize()
            }
        }
    }

    private func labeled<Content: View>(_ title: String, @ViewBuilder _ content: () -> Content) -> some View {
        HStack(spacing: 4) {
            Text(title).foregroundStyle(.secondary)
            content()
        }
    }

    /// Lit while labels take the stroke color; clicking it toggles that.
    private var followStroke: some View {
        let follows = style.textFollowsStroke
        return IconButton(
            "link",
            help: follows.wrappedValue ? "Text matches the stroke color; click to color it separately"
                                       : "Text has its own color; click to match the stroke again",
            isActive: follows.wrappedValue
        ) {
            follows.wrappedValue.toggle()
        }
    }

    private static let widths: [Double] = [1, 1.5, 2, 3, 4, 6, 8, 12]
    private static let opacities: [Double] = [1, 0.75, 0.5, 0.25]

    private var width: some View {
        let w = style.binding(\.strokeWidth, "Change Stroke Width")
        return Menu(Inspector.points(w.wrappedValue)) {
            ForEach(Self.widths, id: \.self) { v in Button(Inspector.points(v)) { w.wrappedValue = v } }
        }
        .fixedSize()
        .help("Line width")
    }

    private var dashMenu: some View {
        let d = style.binding(\.dash, "Change Line Style")
        let label = StyleChoices.dashes.first { $0.0 == d.wrappedValue }?.1 ?? "Solid"
        return Menu(label) {
            ForEach(StyleChoices.dashes, id: \.0) { choice in
                Button(choice.1) { d.wrappedValue = choice.0 }
            }
        }
        .fixedSize()
        .help("Line style")
    }

    private var fillMenu: some View {
        let f = style.binding(\.fillStyle, "Change Fill Pattern")
        let label = StyleChoices.fills.first { $0.0 == f.wrappedValue }?.1 ?? "Solid"
        return Menu(label) {
            ForEach(StyleChoices.fills, id: \.0) { choice in
                Button(choice.1) { f.wrappedValue = choice.0 }
            }
        }
        .fixedSize()
        .help("Fill pattern")
    }

    private var textSize: some View {
        let s = style.binding(\.fontSize, "Change Text Size")
        return Menu(Inspector.points(s.wrappedValue)) {
            ForEach(TextSizes.common, id: \.self) { v in Button(Inspector.points(v)) { s.wrappedValue = v } }
        }
        .fixedSize()
        .help("Text size")
    }

    private var opacity: some View {
        let o = style.binding(\.opacityLevel, "Change Opacity")
        return Menu(Inspector.percent(o.wrappedValue)) {
            ForEach(Self.opacities, id: \.self) { v in Button(Inspector.percent(v)) { o.wrappedValue = v } }
        }
        .fixedSize()
        .help("Opacity (the Style tab has a slider for any value)")
    }

    private func playback(_ copy: Element) -> Binding<SymbolPlayback> {
        Binding(get: { copy.playback ?? .loop },
                set: { p in
                    var next = document.model
                    guard let i = next.elements.firstIndex(where: { $0.id == copy.id }) else { return }
                    next.elements[i].playback = p == .loop ? nil : p
                    document.commit(next, actionName: "Change Playback", undoManager: undoManager)
                })
    }

    private var title: String {
        if selected.isEmpty { return tool == .connector ? "New arrows" : "New shapes" }
        if selected.count > 1 { return "\(selected.count) selected" }
        let e = selected[0]
        if let symbol = e.symbol.flatMap({ document.model.symbolIndex[$0] }) { return symbol.name }
        return e.displayTitle
    }

    private var icon: String {
        guard selected.count == 1 else { return selected.isEmpty ? "plus.square.dashed" : "square.on.square" }
        switch selected[0].kind {
        case .rectangle: return "rectangle"
        case .ellipse: return "circle"
        case .diamond: return "diamond"
        case .text: return "textformat"
        case .note: return "note.text"
        case .connector: return "arrow.right"
        case .freehand: return "scribble"
        case .path: return "scribble.variable"
        case .image: return "photo"
        case .symbol: return "square.on.square.dashed"
        }
    }
}
