import SwiftUI
import DottieKit

/// The page palette's colors, one click each, for a fill or stroke: picking one names the color after it (ADR 0005),
/// so it follows the palette when the theme changes.
struct PaletteSwatches: View {
    let palette: [PaletteColor]
    /// The name currently chosen, if the selection's color is a palette color.
    let chosen: String?
    let pick: (PaletteColor) -> Void
    @State private var hovered: String?

    var body: some View {
        HStack(spacing: 6) {
            ForEach(palette, id: \.name) { p in
                let isSelected = chosen?.lowercased() == p.name.lowercased()
                let isHovered = hovered == p.name
                Button { pick(p) } label: {
                    Circle()
                        .fill(Color(.sRGB, red: p.color.r, green: p.color.g, blue: p.color.b, opacity: p.color.a))
                        .frame(width: 16, height: 16)
                        .overlay(Circle().strokeBorder(.black.opacity(0.18)))
                        .padding(2)
                        .overlay(
                            Circle().strokeBorder(
                                isSelected ? Color.accentColor : (isHovered ? Color.primary.opacity(0.35) : .clear),
                                lineWidth: isSelected ? 2 : 1.5
                            )
                        )
                }
                .buttonStyle(.plain)
                .onHover { hovered = $0 ? p.name : (hovered == p.name ? nil : hovered) }
                .help(p.name)
                .accessibilityLabel(p.name)
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
        }
    }
}

/// A compact color swatch that opens a popover with both the page's semantic palette colors and a custom
/// system color picker, so picking a color from either the Context Bar or Inspector preserves palette theming.
struct ColorSwatchPopover: View {
    var title: String
    @Binding var color: Color
    var palette: [PaletteColor]
    var chosenName: String?
    var supportsOpacity: Bool = false
    var allowClear: Bool = false
    var showTokenName: Bool = false
    var dimmed: Bool = false
    var onPickPalette: (PaletteColor) -> Void

    @State private var open = false
    @State private var isHovered = false

    private var isClear: Bool {
        guard allowClear else { return false }
        let ns = NSColor(color).usingColorSpace(.sRGB)
        return (ns?.alphaComponent ?? 1) < 0.01
    }

    var body: some View {
        Button { open.toggle() } label: {
            HStack(spacing: 6) {
                ZStack {
                    RoundedRectangle(cornerRadius: 4)
                        .fill(isClear ? Color.clear : color)
                    if isClear {
                        RoundedRectangle(cornerRadius: 4)
                            .strokeBorder(Color.secondary.opacity(0.35), lineWidth: 1)
                        Path { p in
                            p.move(to: CGPoint(x: 3, y: 15))
                            p.addLine(to: CGPoint(x: 23, y: 3))
                        }
                        .stroke(Color.red.opacity(0.75), lineWidth: 1.5)
                    } else {
                        RoundedRectangle(cornerRadius: 4)
                            .strokeBorder(.primary.opacity(isHovered ? 0.35 : 0.18), lineWidth: 1)
                    }
                }
                .frame(width: 26, height: 18)
                .opacity(dimmed ? 0.55 : 1)

                if showTokenName {
                    if let chosenName {
                        Text(chosenName)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    } else if isClear {
                        Text("None")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .padding(.horizontal, showTokenName ? 4 : 0)
            .padding(.vertical, 2)
            .background(
                RoundedRectangle(cornerRadius: 5)
                    .fill(isHovered ? Color.primary.opacity(0.06) : .clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .help(chosenName.map { "\(title): \($0) (palette)" } ?? title)
        .popover(isPresented: $open, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: 10) {
                if !palette.isEmpty {
                    HStack {
                        Text("Palette")
                            .font(.caption)
                            .fontWeight(.semibold)
                            .foregroundStyle(.secondary)
                            .textCase(.uppercase)
                        Spacer()
                        if let chosenName {
                            Text(chosenName)
                                .font(.caption)
                                .foregroundStyle(Color.accentColor)
                        }
                    }
                    PaletteSwatches(palette: palette, chosen: chosenName) { p in
                        onPickPalette(p)
                    }
                    Divider()
                }
                HStack {
                    ColorPicker("Custom Color", selection: $color, supportsOpacity: supportsOpacity)
                    if allowClear {
                        Button("None") {
                            color = .clear
                            open = false
                        }
                        .controlSize(.small)
                    }
                }
            }
            .padding(12)
            .frame(minWidth: 210)
        }
    }
}

/// The page's own theme: its page color, ink and palette, each editable; a palette color's change recolors
/// everything named after it.
struct CustomThemeEditor: View {
    var document: DrawingDocument
    var undoManager: UndoManager?
    @State private var newName = ""

    private var theme: CustomTheme? { document.model.customTheme }

    private func edit(_ name: String, _ change: (inout CustomTheme) -> Void) {
        guard var t = theme else { return }
        change(&t)
        var next = document.model
        try? DiagramOps.setTheme(&next, id: nil, custom: t)
        document.commit(next, actionName: name, undoManager: undoManager)
    }

    private func color(_ get: @escaping (CustomTheme) -> RGBA, _ set: @escaping (inout CustomTheme, RGBA) -> Void, _ name: String) -> Binding<Color> {
        Binding(get: { let c = theme.map(get) ?? .black; return Color(.sRGB, red: c.r, green: c.g, blue: c.b, opacity: c.a) },
                set: { value in
                    let ns = NSColor(value).usingColorSpace(.sRGB) ?? .black
                    let c = RGBA(r: ns.redComponent, g: ns.greenComponent, b: ns.blueComponent, a: ns.alphaComponent)
                    edit(name) { set(&$0, c) }
                })
    }

    var body: some View {
        if let t = theme {
            TextField("Name", text: Binding(get: { t.name }, set: { n in edit("Rename Theme") { $0.name = n } }))
            ColorPicker("Page", selection: color({ $0.background }, { $0.background = $1 }, "Change Page Color"))
            ColorPicker("Ink", selection: color({ $0.ink }, { $0.ink = $1 }, "Change Ink"))
            ForEach(Array(t.palette.enumerated()), id: \.element.name) { i, p in
                HStack {
                    ColorPicker(p.name, selection: color({ $0.palette.indices.contains(i) ? $0.palette[i].color : .black },
                                                         { if $0.palette.indices.contains(i) { $0.palette[i].color = $1 } }, "Change \(p.name)"))
                    Button { edit("Remove \(p.name)") { $0.palette.remove(at: i) } } label: { Image(systemName: "minus.circle") }
                        .buttonStyle(.borderless)
                        .help("Remove \(p.name) from the palette; shapes using it keep its color")
                }
            }
            HStack {
                TextField("New color name", text: $newName)
                Button("Add") {
                    let n = newName.trimmingCharacters(in: .whitespaces)
                    guard !n.isEmpty, RGBA(hex: n) == nil, !t.palette.contains(where: { $0.name.lowercased() == n.lowercased() }) else { return }
                    edit("Add \(n)") { $0.palette.append(PaletteColor(name: n, color: $0.ink)) }
                    newName = ""
                }
                .disabled(newName.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
    }
}
