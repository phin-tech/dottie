import SwiftUI
import DottieKit

/// Floating interactive minimap in the bottom-right corner of the canvas.
/// Renders miniature silhouettes of visible shapes, connectors, selection highlights, Design mode thread pins,
/// and the live viewport frame; clicking or dragging pans the canvas smoothly.
struct CanvasMinimap: View {
    var model: DottieDocument
    var selection: Set<UUID>
    var viewportPan: CGPoint
    var viewportZoom: CGFloat
    var viewportSize: CGSize
    var canvasMode: CanvasMode = .edit
    var designThreads: [DesignThread] = []
    var activeDesignThreadID: UUID? = nil
    var onPanTo: (CGPoint) -> Void

    @Environment(\.colorScheme) private var colorScheme
    @State private var isDragging = false

    private static let mapSize = CGSize(width: 184, height: 118)

    private var visibleViewportRect: CGRect {
        let z = max(viewportZoom, 0.05)
        return CGRect(
            x: -viewportPan.x / z,
            y: -viewportPan.y / z,
            width: max(viewportSize.width, 1) / z,
            height: max(viewportSize.height, 1) / z
        )
    }

    private var visibleElements: [Element] {
        let visibleLayers = Set(model.layers.filter(\.visible).map(\.id))
        return model.elements.filter { visibleLayers.contains($0.layerID) }
    }

    private var worldRect: CGRect {
        let viewRect = visibleViewportRect
        var union = viewRect
        for e in visibleElements {
            if e.kind == .connector { continue }
            if e.frame.width > 0 || e.frame.height > 0 {
                union = union.union(e.frame)
            }
        }
        let padX = max(80, union.width * 0.14)
        let padY = max(60, union.height * 0.14)
        return union.insetBy(dx: -padX, dy: -padY)
    }

    private var canvasInk: RGBA {
        if let theme = model.resolvedTheme {
            return theme.ink
        }
        return colorScheme == .dark ? RGBA(r: 0.92, g: 0.92, b: 0.92, a: 1) : RGBA(r: 0.12, g: 0.12, b: 0.12, a: 1)
    }

    private var themeBackdrop: Color {
        if let bg = model.resolvedTheme?.background {
            return Color(.sRGB, red: bg.r, green: bg.g, blue: bg.b, opacity: 0.55)
        }
        return colorScheme == .dark ? Color.black.opacity(0.20) : Color.white.opacity(0.45)
    }

    var body: some View {
        let world = worldRect
        let elements = visibleElements
        let elementIndex = Dictionary(uniqueKeysWithValues: model.elements.map { ($0.id, $0) })
        let viewRect = visibleViewportRect
        let ink = canvasInk

        Canvas { ctx, size in
            let transform = mapTransform(world: world, size: size)

            // Subtle backdrop tint
            let bgShape = Path(roundedRect: CGRect(origin: .zero, size: size), cornerRadius: 8)
            ctx.fill(bgShape, with: .color(themeBackdrop))

            // Subtle dot grid cue when canvas is empty
            if elements.isEmpty {
                let step: CGFloat = 14
                var x = step
                while x < size.width - 6 {
                    var y = step
                    while y < size.height - 6 {
                        ctx.fill(
                            Path(ellipseIn: CGRect(x: x - 0.75, y: y - 0.75, width: 1.5, height: 1.5)),
                            with: .color(.primary.opacity(0.14))
                        )
                        y += step
                    }
                    x += step
                }
            }

            // Draw shapes first, then connectors
            for e in elements where e.kind != .connector {
                let r = transform.rect(e.frame)
                guard r.width >= 0.5 || r.height >= 0.5 else { continue }
                let resolved = e.resolvingInk(to: ink)
                let fill = resolved.style.fill
                let stroke = resolved.style.stroke
                let fillColor = Color(.sRGB, red: fill.r, green: fill.g, blue: fill.b, opacity: min(fill.a, 0.85))
                let strokeColor = Color(.sRGB, red: stroke.r, green: stroke.g, blue: stroke.b, opacity: max(stroke.a, 0.55))

                let path = miniPath(for: e, in: r)
                if fill.a > 0.01 {
                    ctx.fill(path, with: .color(fillColor))
                }
                let isSelected = selection.contains(e.id)
                ctx.stroke(
                    path,
                    with: .color(isSelected ? .accentColor : strokeColor),
                    lineWidth: isSelected ? 1.5 : (e.container != nil ? 0.75 : 0.9)
                )
            }

            for e in elements where e.kind == .connector {
                let pts = Connector.route(of: e, in: model, index: elementIndex).points
                guard pts.count >= 2 else { continue }
                var path = Path()
                path.move(to: transform.point(pts[0]))
                for pt in pts.dropFirst() {
                    path.addLine(to: transform.point(pt))
                }
                let resolved = e.resolvingInk(to: ink)
                let stroke = resolved.style.stroke
                let isSelected = selection.contains(e.id)
                let strokeColor = isSelected
                    ? Color.accentColor
                    : Color(.sRGB, red: stroke.r, green: stroke.g, blue: stroke.b, opacity: max(stroke.a, 0.5))
                ctx.stroke(path, with: .color(strokeColor), lineWidth: isSelected ? 1.4 : 0.85)
            }

            // Design mode thread pins
            if canvasMode == .design {
                for thread in designThreads {
                    let pt = transform.point(thread.pinPoint(in: model))
                    let active = thread.id == activeDesignThreadID
                    let r: CGFloat = active ? 3.5 : 2.6
                    let dot = Path(ellipseIn: CGRect(x: pt.x - r, y: pt.y - r, width: r * 2, height: r * 2))
                    let pinColor: Color = thread.status == .resolved ? .green : .orange
                    ctx.fill(dot, with: .color(pinColor))
                    if active {
                        ctx.stroke(dot, with: .color(.white), lineWidth: 1.2)
                    }
                }
            }

            // Live viewport lens
            let vp = transform.rect(viewRect).intersection(CGRect(origin: .zero, size: size).insetBy(dx: 1, dy: 1))
            if !vp.isNull && vp.width > 2 && vp.height > 2 {
                let lens = Path(roundedRect: vp, cornerRadius: 3)
                ctx.fill(lens, with: .color(Color.accentColor.opacity(isDragging ? 0.16 : 0.10)))
                ctx.stroke(lens, with: .color(Color.accentColor.opacity(isDragging ? 0.85 : 0.65)), lineWidth: 1.25)
            }
        }
        .frame(width: Self.mapSize.width, height: Self.mapSize.height)
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(.primary.opacity(0.08), lineWidth: 0.5)
        )
        .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .gesture(
            DragGesture(minimumDistance: 0)
                .onChanged { value in
                    isDragging = true
                    let transform = mapTransform(world: world, size: Self.mapSize)
                    let clamped = CGPoint(
                        x: min(max(value.location.x, 0), Self.mapSize.width),
                        y: min(max(value.location.y, 0), Self.mapSize.height)
                    )
                    onPanTo(transform.inversePoint(clamped))
                }
                .onEnded { _ in
                    isDragging = false
                }
        )
        .padding(4)
        .floatingChrome(cornerRadius: 12)
        .help("Click or drag to pan the canvas")
    }

    private struct MapTransform {
        var scale: CGFloat
        var offset: CGPoint
        var worldOrigin: CGPoint

        func point(_ p: CGPoint) -> CGPoint {
            CGPoint(
                x: (p.x - worldOrigin.x) * scale + offset.x,
                y: (p.y - worldOrigin.y) * scale + offset.y
            )
        }

        func rect(_ r: CGRect) -> CGRect {
            CGRect(
                x: (r.minX - worldOrigin.x) * scale + offset.x,
                y: (r.minY - worldOrigin.y) * scale + offset.y,
                width: r.width * scale,
                height: r.height * scale
            )
        }

        func inversePoint(_ p: CGPoint) -> CGPoint {
            CGPoint(
                x: (p.x - offset.x) / max(scale, 1e-5) + worldOrigin.x,
                y: (p.y - offset.y) / max(scale, 1e-5) + worldOrigin.y
            )
        }
    }

    private func mapTransform(world: CGRect, size: CGSize) -> MapTransform {
        let inset: CGFloat = 6
        let availW = max(1, size.width - inset * 2)
        let availH = max(1, size.height - inset * 2)
        let sx = availW / max(world.width, 1)
        let sy = availH / max(world.height, 1)
        let scale = min(sx, sy)
        let drawnW = world.width * scale
        let drawnH = world.height * scale
        let ox = inset + (availW - drawnW) / 2
        let oy = inset + (availH - drawnH) / 2
        return MapTransform(scale: scale, offset: CGPoint(x: ox, y: oy), worldOrigin: world.origin)
    }

    private func miniPath(for e: Element, in r: CGRect) -> Path {
        switch e.kind {
        case .ellipse:
            return Path(ellipseIn: r)
        case .diamond:
            var p = Path()
            p.move(to: CGPoint(x: r.midX, y: r.minY))
            p.addLine(to: CGPoint(x: r.maxX, y: r.midY))
            p.addLine(to: CGPoint(x: r.midX, y: r.maxY))
            p.addLine(to: CGPoint(x: r.minX, y: r.midY))
            p.closeSubpath()
            return p
        default:
            let cr = min(2.5, min(r.width, r.height) * 0.25)
            return Path(roundedRect: r, cornerRadius: cr)
        }
    }
}
