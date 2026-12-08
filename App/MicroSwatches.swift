import SwiftUI
import DottieKit

/// Tactile drawn micro-swatch button used in the Inspector for line styles, fill patterns, and connector routing.
private struct SwatchTile<Preview: View>: View {
    var title: String
    var isSelected: Bool
    var action: () -> Void
    @ViewBuilder var preview: () -> Preview
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            preview()
                .frame(maxWidth: .infinity)
                .frame(height: 26)
                .background(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(isSelected ? Color.accentColor.opacity(0.16) : (isHovered ? Color.primary.opacity(0.07) : Color.primary.opacity(0.03)))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .strokeBorder(
                            isSelected ? Color.accentColor : (isHovered ? Color.primary.opacity(0.22) : Color.primary.opacity(0.10)),
                            lineWidth: isSelected ? 1.5 : 0.75
                        )
                )
                .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
        }
        .buttonStyle(TactilePressButtonStyle())
        .onHover { isHovered = $0 }
        .help(title)
        .accessibilityLabel(title)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

/// Visual line-style picker (Solid, Dashed, Dotted) drawn with sketchy or clean strokes.
struct LineStyleSwatches: View {
    @Binding var dash: DashStyle
    var isSketchy: Bool = true

    private static let options: [(DashStyle, String)] = [
        (.solid, "Solid"),
        (.dashed, "Dashed"),
        (.dotted, "Dotted"),
    ]

    var body: some View {
        HStack(spacing: 5) {
            ForEach(Self.options, id: \.0) { option, label in
                let selected = dash == option
                SwatchTile(title: label, isSelected: selected) {
                    dash = option
                } preview: {
                    Canvas { ctx, size in
                        let midY = size.height / 2
                        let x0: CGFloat = 8
                        let x1 = size.width - 8
                        var path = Path()
                        path.move(to: CGPoint(x: x0, y: midY))
                        if isSketchy {
                            let c1 = CGPoint(x: x0 + (x1 - x0) * 0.35, y: midY - 1.1)
                            let c2 = CGPoint(x: x0 + (x1 - x0) * 0.70, y: midY + 1.0)
                            path.addCurve(to: CGPoint(x: x1, y: midY - 0.3), control1: c1, control2: c2)
                        } else {
                            path.addLine(to: CGPoint(x: x1, y: midY))
                        }

                        let strokeStyle: StrokeStyle = switch option {
                        case .solid: StrokeStyle(lineWidth: 2, lineCap: .round)
                        case .dashed: StrokeStyle(lineWidth: 2, lineCap: .round, dash: [6, 4.5])
                        case .dotted: StrokeStyle(lineWidth: 2.2, lineCap: .round, dash: [0.5, 4.5])
                        }
                        ctx.stroke(path, with: .color(selected ? .accentColor : .primary.opacity(0.82)), style: strokeStyle)
                    }
                }
            }
        }
    }
}

/// Visual fill-pattern picker (Solid, Hachure, Cross-hatch, Grid) drawn as miniature filled squares.
struct FillPatternSwatches: View {
    @Binding var fillStyle: DottieKit.FillStyle
    var tint: Color = .primary
    var isSketchy: Bool = true

    private static let options: [(DottieKit.FillStyle, String)] = [
        (.solid, "Solid"),
        (.hachure, "Hachure"),
        (.crossHatch, "Cross-hatch"),
        (.grid, "Grid"),
    ]

    var body: some View {
        HStack(spacing: 5) {
            ForEach(Self.options, id: \.0) { option, label in
                let selected = fillStyle == option
                SwatchTile(title: label, isSelected: selected) {
                    fillStyle = option
                } preview: {
                    Canvas { ctx, size in
                        let box = CGRect(x: 6, y: 5, width: size.width - 12, height: size.height - 10)
                        let clipPath = Path(roundedRect: box, cornerRadius: 3.5)
                        let fg: Color = selected ? .accentColor : .primary.opacity(0.75)

                        ctx.drawLayer { layer in
                            layer.clip(to: clipPath)
                            switch option {
                            case .solid:
                                layer.fill(clipPath, with: .color(fg.opacity(0.32)))
                            case .hachure:
                                drawHatch(in: layer, rect: box, color: fg.opacity(0.78), cross: false)
                            case .crossHatch:
                                drawHatch(in: layer, rect: box, color: fg.opacity(0.72), cross: true)
                            case .grid:
                                var grid = Path()
                                let step: CGFloat = 5.5
                                var x = box.minX + step * 0.7
                                while x < box.maxX {
                                    grid.move(to: CGPoint(x: x, y: box.minY))
                                    grid.addLine(to: CGPoint(x: x, y: box.maxY))
                                    x += step
                                }
                                var y = box.minY + step * 0.7
                                while y < box.maxY {
                                    grid.move(to: CGPoint(x: box.minX, y: y))
                                    grid.addLine(to: CGPoint(x: box.maxX, y: y))
                                    y += step
                                }
                                layer.stroke(grid, with: .color(fg.opacity(0.70)), lineWidth: 1.0)
                            }
                        }
                        ctx.stroke(clipPath, with: .color(fg.opacity(0.65)), lineWidth: 1.1)
                    }
                }
            }
        }
    }

    private func drawHatch(in ctx: GraphicsContext, rect: CGRect, color: Color, cross: Bool) {
        let step: CGFloat = 5.0
        let span = rect.width + rect.height
        var p = Path()
        var offset: CGFloat = -rect.height
        var i = 0
        while offset < span {
            let wobble: CGFloat = isSketchy ? (i % 2 == 0 ? 0.5 : -0.5) : 0
            p.move(to: CGPoint(x: rect.minX + offset, y: rect.maxY + 2))
            p.addLine(to: CGPoint(x: rect.minX + offset + rect.height + wobble, y: rect.minY - 2))
            if cross {
                p.move(to: CGPoint(x: rect.minX + offset, y: rect.minY - 2))
                p.addLine(to: CGPoint(x: rect.minX + offset + rect.height - wobble, y: rect.maxY + 2))
            }
            offset += step
            i += 1
        }
        ctx.stroke(p, with: .color(color), lineWidth: 1.05)
    }
}

/// Visual connector-routing picker (Straight, Curved, Elbow) drawn as miniature arrows.
struct RoutingSwatches: View {
    @Binding var routing: Routing

    private static let options: [(Routing, String)] = [
        (.straight, "Straight"),
        (.curved, "Curved"),
        (.elbow, "Elbow"),
    ]

    var body: some View {
        HStack(spacing: 5) {
            ForEach(Self.options, id: \.0) { option, label in
                let selected = routing == option
                SwatchTile(title: label, isSelected: selected) {
                    routing = option
                } preview: {
                    Canvas { ctx, size in
                        let start = CGPoint(x: 10, y: size.height - 7)
                        let end = CGPoint(x: size.width - 10, y: 7)
                        let midX = size.width / 2
                        var p = Path()
                        p.move(to: start)
                        let angle: CGFloat
                        switch option {
                        case .straight:
                            p.addLine(to: end)
                            angle = atan2(end.y - start.y, end.x - start.x)
                        case .curved:
                            p.addCurve(
                                to: end,
                                control1: CGPoint(x: midX + 2, y: start.y),
                                control2: CGPoint(x: midX - 2, y: end.y)
                            )
                            angle = 0
                        case .elbow:
                            p.addLine(to: CGPoint(x: midX, y: start.y))
                            p.addLine(to: CGPoint(x: midX, y: end.y))
                            p.addLine(to: end)
                            angle = 0
                        }
                        let fg: Color = selected ? .accentColor : .primary.opacity(0.80)
                        ctx.stroke(p, with: .color(fg), style: StrokeStyle(lineWidth: 1.6, lineCap: .round, lineJoin: .round))

                        // Miniature arrowhead at `end`
                        let headLen: CGFloat = 5
                        let spread: CGFloat = 0.55
                        var head = Path()
                        head.move(to: CGPoint(x: end.x - headLen * cos(angle - spread), y: end.y - headLen * sin(angle - spread)))
                        head.addLine(to: end)
                        head.addLine(to: CGPoint(x: end.x - headLen * cos(angle + spread), y: end.y - headLen * sin(angle + spread)))
                        ctx.stroke(head, with: .color(fg), style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
                    }
                }
            }
        }
    }
}

/// Visual arrowhead picker (`none`, `arrow`, `triangle`, `dot`, `bar`) for connector start/end.
struct ArrowheadSwatches: View {
    @Binding var head: Arrowhead
    var isStart: Bool = false

    private static let options: [(Arrowhead, String)] = [
        (.none, "None"),
        (.arrow, "Arrow"),
        (.triangle, "Triangle"),
        (.dot, "Dot"),
        (.bar, "Bar"),
    ]

    var body: some View {
        HStack(spacing: 4) {
            ForEach(Self.options, id: \.0) { option, label in
                let selected = head == option
                SwatchTile(title: label, isSelected: selected) {
                    head = option
                } preview: {
                    Canvas { ctx, size in
                        let midY = size.height / 2
                        let xL: CGFloat = 6
                        let xR = size.width - 6
                        let tipX = isStart ? xL : xR
                        let dir: CGFloat = isStart ? 1 : -1
                        let fg: Color = selected ? .accentColor : .primary.opacity(0.82)

                        var shaft = Path()
                        let shaftStart = option == .dot ? tipX + dir * 2.5 : tipX
                        shaft.move(to: CGPoint(x: shaftStart, y: midY))
                        shaft.addLine(to: CGPoint(x: isStart ? xR : xL, y: midY))
                        ctx.stroke(shaft, with: .color(fg), style: StrokeStyle(lineWidth: 1.6, lineCap: .round))

                        switch option {
                        case .none:
                            break
                        case .arrow:
                            var p = Path()
                            p.move(to: CGPoint(x: tipX + dir * 5.5, y: midY - 4))
                            p.addLine(to: CGPoint(x: tipX, y: midY))
                            p.addLine(to: CGPoint(x: tipX + dir * 5.5, y: midY + 4))
                            ctx.stroke(p, with: .color(fg), style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
                        case .triangle:
                            var p = Path()
                            p.move(to: CGPoint(x: tipX, y: midY))
                            p.addLine(to: CGPoint(x: tipX + dir * 6, y: midY - 4))
                            p.addLine(to: CGPoint(x: tipX + dir * 6, y: midY + 4))
                            p.closeSubpath()
                            ctx.fill(p, with: .color(fg))
                        case .dot:
                            let r: CGFloat = 3.2
                            let dot = Path(ellipseIn: CGRect(x: tipX + dir * 2 - r, y: midY - r, width: r * 2, height: r * 2))
                            ctx.fill(dot, with: .color(fg))
                        case .bar:
                            var p = Path()
                            p.move(to: CGPoint(x: tipX + dir * 1, y: midY - 4.5))
                            p.addLine(to: CGPoint(x: tipX + dir * 1, y: midY + 4.5))
                            ctx.stroke(p, with: .color(fg), style: StrokeStyle(lineWidth: 1.7, lineCap: .round))
                        }
                    }
                }
            }
        }
    }
}

/// Visual theme card grid for the Inspector's Page tab, showing each theme's canvas background, ink,
/// and semantic palette swatches.
struct ThemeSwatchGrid: View {
    @Binding var selection: String
    var customTheme: CustomTheme?

    var body: some View {
        LazyVGrid(columns: [GridItem(.flexible(), spacing: 6), GridItem(.flexible(), spacing: 6)], spacing: 6) {
            ThemeCard(
                name: "Automatic",
                background: nil,
                ink: nil,
                palette: [],
                isSelected: selection.isEmpty
            ) {
                selection = ""
            }
            ForEach(Theme.all) { theme in
                ThemeCard(
                    name: theme.name,
                    background: theme.background,
                    ink: theme.ink,
                    palette: theme.palette,
                    isSelected: selection == theme.id
                ) {
                    selection = theme.id
                }
            }
            if let custom = customTheme {
                ThemeCard(
                    name: custom.name,
                    background: custom.background,
                    ink: custom.ink,
                    palette: custom.palette,
                    isSelected: selection == "custom"
                ) {
                    selection = "custom"
                }
            }
        }
    }
}

private struct ThemeCard: View {
    var name: String
    var background: RGBA?
    var ink: RGBA?
    var palette: [PaletteColor]
    var isSelected: Bool
    var action: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 5) {
                ZStack {
                    if let bg = background {
                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .fill(Color(.sRGB, red: bg.r, green: bg.g, blue: bg.b, opacity: 1))
                    } else {
                        // Split light/dark preview for Automatic
                        HStack(spacing: 0) {
                            Color.white
                            Color(white: 0.14)
                        }
                        .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
                    }

                    HStack(spacing: 3) {
                        if palette.isEmpty {
                            Image(systemName: "circle.lefthalf.filled")
                                .font(.system(size: 10))
                                .foregroundStyle(.secondary)
                        } else {
                            ForEach(palette.prefix(5), id: \.name) { p in
                                Circle()
                                    .fill(Color(.sRGB, red: p.color.r, green: p.color.g, blue: p.color.b, opacity: 1))
                                    .frame(width: 7, height: 7)
                                    .overlay(Circle().strokeBorder(.black.opacity(0.15), lineWidth: 0.5))
                            }
                        }
                    }
                    .padding(.horizontal, 5)
                }
                .frame(height: 22)
                .overlay(
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .strokeBorder(.primary.opacity(0.12), lineWidth: 0.5)
                )

                Text(name)
                    .font(.caption2.weight(isSelected ? .semibold : .regular))
                    .foregroundStyle(isSelected ? Color.accentColor : .primary)
                    .lineLimit(1)
            }
            .padding(6)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(isSelected ? Color.accentColor.opacity(0.14) : (isHovered ? Color.primary.opacity(0.06) : Color.primary.opacity(0.025)))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(
                        isSelected ? Color.accentColor : (isHovered ? Color.primary.opacity(0.22) : Color.primary.opacity(0.08)),
                        lineWidth: isSelected ? 1.5 : 0.75
                    )
            )
            .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        .buttonStyle(TactilePressButtonStyle())
        .onHover { isHovered = $0 }
    }
}
