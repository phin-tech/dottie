import SwiftUI
import AppKit
import DottieKit

/// Lightweight frosted-glass action pill floating near the active canvas selection.
/// Surfaces the highest-frequency style and structure actions right where the user's cursor already is,
/// and fades out automatically during drags or inline text editing.
struct SelectionPill: View {
    @ObservedObject var document: DrawingDocument
    var style: SelectionStyle
    var actions: EditorActions
    var onAskAgent: () -> Void

    private var selected: [Element] { style.selected }
    private var onlyCopies: Bool { !selected.isEmpty && selected.allSatisfy { $0.kind == .symbol } }
    private var onlyNotes: Bool { !selected.isEmpty && selected.allSatisfy { $0.kind == .note } }
    private var onlyConnectors: Bool { !selected.isEmpty && selected.allSatisfy { $0.kind == .connector } }

    var body: some View {
        HStack(spacing: 4) {
            if onlyNotes {
                NoteSwatches(fill: style.binding(\.fill, "Change Note Color"))
            } else if !onlyCopies {
                if !style.onlyTextBoxes {
                    ColorSwatchPopover(
                        title: "Stroke Color",
                        color: style.stroke,
                        palette: document.model.palette,
                        chosenName: style.named(\.stroke),
                        onPickPalette: { style.name(\.stroke, $0) }
                    )
                }
                if style.hasFill && !onlyConnectors && !style.onlyTextBoxes {
                    ColorSwatchPopover(
                        title: "Fill Color",
                        color: style.color(\.fill, "Change Fill Color"),
                        palette: document.model.palette,
                        chosenName: style.named(\.fill),
                        supportsOpacity: true,
                        allowClear: true,
                        onPickPalette: { style.name(\.fill, $0) }
                    )
                }
                IconButton(
                    "scribble.variable",
                    help: style.isSketchy ? "Switch to Clean lines" : "Switch to Sketchy lines",
                    isActive: style.isSketchy
                ) {
                    style.look.wrappedValue.toggle()
                }
            }

            if !onlyCopies || selected.count >= 1 {
                BarDivider()
            }

            if selected.count >= 2 {
                Menu {
                    Button("Align Left") { actions.align(.left) }
                    Button("Center Horizontally") { actions.align(.centerX) }
                    Button("Align Right") { actions.align(.right) }
                    Divider()
                    Button("Align Top") { actions.align(.top) }
                    Button("Center Vertically") { actions.align(.centerY) }
                    Button("Align Bottom") { actions.align(.bottom) }
                    if selected.count >= 3 {
                        Divider()
                        Button("Distribute Horizontally") { actions.distribute(.horizontal) }
                        Button("Distribute Vertically") { actions.distribute(.vertical) }
                    }
                } label: {
                    Image(systemName: "align.horizontal.center")
                        .frame(minWidth: 22, minHeight: 22)
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .help("Align & Distribute")

                IconButton(
                    actions.grouped ? "rectangle.3.group.fill" : "rectangle.3.group",
                    help: actions.grouped ? "Ungroup (⇧⌥⌘G)" : "Group (⌥⌘G)",
                    isActive: actions.grouped
                ) {
                    if actions.grouped { actions.ungroup() } else { actions.group() }
                }

                IconButton("square.dashed", help: "Put in Container (⌥⌘K)") {
                    actions.contain()
                }
            } else {
                IconButton("plus.square.on.square", help: "Duplicate (⌘D)") {
                    NSApp.sendAction(#selector(CanvasNSView.duplicate(_:)), to: nil, from: nil)
                }
                IconButton("square.2.layers.3d.top.filled", help: "Bring Forward") {
                    actions.reorder(.forward)
                }
                IconButton("square.2.layers.3d.bottom.filled", help: "Send Backward") {
                    actions.reorder(.backward)
                }
            }

            BarDivider()

            IconButton("sparkles", help: "Ask Agent about selection (⌥⌘A)", isActive: actions.isAgentPanelVisible) {
                onAskAgent()
            }

            IconButton("trash", help: "Delete (⌫)") {
                NSApp.sendAction(#selector(CanvasNSView.delete(_:)), to: nil, from: nil)
            }
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 4)
        .floatingChrome(cornerRadius: 11)
        .fixedSize()
    }
}
