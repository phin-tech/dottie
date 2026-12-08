import SwiftUI

/// Subtle 0.96 scale-on-press button style for tactile chrome controls.
struct TactilePressButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.96 : 1)
            .animation(.spring(duration: 0.16, bounce: 0), value: configuration.isPressed)
    }
}

/// Shared frosted-glass surface for floating canvas HUD pills, minimap, and selection actions.
struct FloatingChromeSurface: ViewModifier {
    var cornerRadius: CGFloat = 12

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        content
            .background(.regularMaterial, in: shape)
            .overlay(
                shape.strokeBorder(.primary.opacity(0.10), lineWidth: 0.5)
            )
            .shadow(color: .black.opacity(0.14), radius: 12, x: 0, y: 4)
            .shadow(color: .black.opacity(0.06), radius: 2, x: 0, y: 1)
    }
}

extension View {
    func floatingChrome(cornerRadius: CGFloat = 12) -> some View {
        modifier(FloatingChromeSurface(cornerRadius: cornerRadius))
    }
}

/// A borderless button showing an SF Symbol, its help as the tooltip: the small actions in the timeline header,
/// the page tabs and the inspector's rows. A fixed width keeps the bar still when the symbol changes (play/pause).
struct IconButton: View {
    var systemImage: String
    var help: String
    var isActive: Bool = false
    var action: () -> Void
    @State private var isHovered = false

    init(_ systemImage: String, help: String, isActive: Bool = false, action: @escaping () -> Void) {
        self.systemImage = systemImage
        self.help = help
        self.isActive = isActive
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .frame(minWidth: 22, minHeight: 22)
                .foregroundStyle(isActive ? Color.accentColor : .primary)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(isActive ? Color.accentColor.opacity(0.16) : (isHovered ? Color.primary.opacity(0.08) : .clear))
                )
                .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        }
        .buttonStyle(TactilePressButtonStyle())
        .onHover { isHovered = $0 }
        .help(help)
    }
}

/// The short upright line between groups of controls in a bar.
struct BarDivider: View {
    var body: some View { Divider().frame(height: 16) }
}

/// The chevron by something that opens and closes: right when closed, down when open, turning between them.
struct DisclosureChevron: View {
    var isExpanded: Bool

    var body: some View {
        Image(systemName: "chevron.right")
            .rotationEffect(.degrees(isExpanded ? 90 : 0))
            .animation(.snappy(duration: 0.15), value: isExpanded)
    }
}

/// A borderless button that opens and closes something, its chevron and tooltip saying which it will do.
struct DisclosureButton: View {
    var isExpanded: Bool
    var expandHelp: String
    var collapseHelp: String
    var action: () -> Void

    var body: some View {
        Button(action: action) { DisclosureChevron(isExpanded: isExpanded).frame(width: 12) }
            .buttonStyle(.borderless)
            .help(isExpanded ? collapseHelp : expandHelp)
    }
}

/// Grouped tool strip for the window toolbar: separates Select, Shapes/Connector, Text/Notes,
/// Freehand/Markup, and any loaded extension tools so scanning is effortless.
struct ToolBarStrip: View {
    @Binding var selection: Tool
    @Namespace private var activePill

    private var groups: [[Tool]] {
        let builtInGroups: [[Tool]] = [
            [.select],
            [.rectangle, .ellipse, .diamond, .connector],
            [.text, .note],
            [.pencil, .highlighter, .eraser, .redact],
        ]
        let builtInSet = Set(builtInGroups.flatMap { $0 })
        let extras = Tool.all.filter { !builtInSet.contains($0) }
        return extras.isEmpty ? builtInGroups : builtInGroups + [extras]
    }

    var body: some View {
        HStack(spacing: 4) {
            ForEach(Array(groups.enumerated()), id: \.offset) { index, group in
                if index > 0 {
                    Divider()
                        .frame(height: 16)
                        .padding(.horizontal, 2)
                }
                HStack(spacing: 2) {
                    ForEach(group) { t in
                        ToolStripButton(tool: t, isSelected: selection == t, activePill: activePill) {
                            withAnimation(.spring(duration: 0.24, bounce: 0.14)) {
                                selection = t
                            }
                        }
                    }
                }
            }
        }
        .padding(.horizontal, 5)
        .padding(.vertical, 3)
        .background(.quaternary.opacity(0.45), in: Capsule())
        .animation(.spring(duration: 0.24, bounce: 0.14), value: selection)
    }
}

private struct ToolStripButton: View {
    var tool: Tool
    var isSelected: Bool
    var activePill: Namespace.ID
    var action: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            Image(systemName: tool.symbol)
                .font(.system(size: 12.5, weight: isSelected ? .semibold : .regular))
                .frame(width: 26, height: 22)
                .foregroundStyle(isSelected ? .white : .primary)
                .background {
                    if isSelected {
                        Capsule()
                            .fill(Color.accentColor)
                            .matchedGeometryEffect(id: "activeTool", in: activePill)
                            .shadow(color: Color.accentColor.opacity(0.28), radius: 3, y: 1)
                    } else if isHovered {
                        Capsule()
                            .fill(Color.primary.opacity(0.09))
                    }
                }
                .contentShape(Capsule())
        }
        .buttonStyle(TactilePressButtonStyle())
        .onHover { isHovered = $0 }
        .accessibilityLabel(tool.label)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .help(tool.shortcut.map { "\(tool.label) (\(String($0).uppercased()))" } ?? tool.label)
    }
}

/// A compact, native-feeling inspector section without the heavy double-padding of grouped Form cards.
struct InspectorSection<HeaderTrailing: View, Content: View>: View {
    var title: String
    @ViewBuilder var headerTrailing: () -> HeaderTrailing
    @ViewBuilder var content: () -> Content

    init(_ title: String, @ViewBuilder headerTrailing: @escaping () -> HeaderTrailing = { EmptyView() }, @ViewBuilder content: @escaping () -> Content) {
        self.title = title
        self.headerTrailing = headerTrailing
        self.content = content
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text(title)
                    .font(.caption)
                    .fontWeight(.semibold)
                    .foregroundStyle(.secondary)
                    .textCase(.uppercase)
                Spacer(minLength: 4)
                headerTrailing()
            }
            content()
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
    }
}

/// A labeled row inside a compact inspector section.
struct InspectorRow<Content: View>: View {
    var label: String
    var labelWidth: CGFloat = 62
    @ViewBuilder var content: () -> Content

    var body: some View {
        HStack(spacing: 8) {
            Text(label)
                .font(.callout)
                .foregroundStyle(.secondary)
                .frame(width: labelWidth, alignment: .leading)
                .lineLimit(1)
            content()
        }
    }
}

/// A slider with its monospaced value written beside it, for compact inspector rows.
struct CompactSlider: View {
    @Binding var value: Double
    var range: ClosedRange<Double>
    var format: (Double) -> String

    var body: some View {
        HStack(spacing: 6) {
            Slider(value: $value, in: range).labelsHidden()
            Text(format(value))
                .font(.caption)
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .frame(width: 42, alignment: .trailing)
        }
    }
}

/// A compact numeric field with a leading axis/unit label (X, Y, W, H, °) for the Geometry section.
struct GeometryNumberField: View {
    var label: String
    @Binding var value: Double
    @State private var draft = ""
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 4) {
            Text(label)
                .font(.caption)
                .fontWeight(.medium)
                .foregroundStyle(.secondary)
                .frame(width: 14, alignment: .leading)
            TextField("", text: $draft)
                .textFieldStyle(.roundedBorder)
                .monospacedDigit()
                .focused($focused)
                .onSubmit { commit() }
                .onChange(of: focused) { _, now in if !now { commit() } }
                .onAppear { draft = formatted(value) }
                .onChange(of: value) { _, v in if !focused { draft = formatted(v) } }
        }
    }

    private func formatted(_ v: Double) -> String {
        let r = (v * 10).rounded() / 10
        return r == r.rounded() ? String(Int(r)) : String(format: "%.1f", r)
    }

    private func commit() {
        let trimmed = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        if let parsed = Double(trimmed) {
            if abs(parsed - value) > 1e-4 { value = parsed }
            draft = formatted(parsed)
        } else {
            draft = formatted(value)
        }
    }
}
