import SwiftUI
import DottieKit

/// Reusable live miniature vector preview of a `DottieDocument` page, used in both
/// hover tab previews (`PageBar.swift`) and the full Page Overview Grid (`PageOverviewGrid.swift`).
struct PageVectorPreview: View {
    var page: DottieDocument
    var cornerRadius: CGFloat = 6
    @Environment(\.colorScheme) private var colorScheme

    private var canvasInk: RGBA {
        if let theme = page.resolvedTheme { return theme.ink }
        return colorScheme == .dark ? RGBA(r: 0.92, g: 0.92, b: 0.92, a: 1) : RGBA(r: 0.12, g: 0.12, b: 0.12, a: 1)
    }

    private var visibleElements: [Element] {
        let visibleLayers = Set(page.layers.filter(\.visible).map(\.id))
        return page.elements.filter { visibleLayers.contains($0.layerID) }
    }

    var body: some View {
        let elements = visibleElements
        let elementIndex = Dictionary(uniqueKeysWithValues: page.elements.map { ($0.id, $0) })
        let ink = canvasInk

        Canvas { ctx, size in
            let bg: Color = if let b = page.resolvedTheme?.background {
                Color(.sRGB, red: b.r, green: b.g, blue: b.b, opacity: 0.72)
            } else {
                colorScheme == .dark ? Color.black.opacity(0.24) : Color.white.opacity(0.68)
            }
            ctx.fill(Path(roundedRect: CGRect(origin: .zero, size: size), cornerRadius: cornerRadius), with: .color(bg))

            if elements.isEmpty {
                let step: CGFloat = 14
                var x = step
                while x < size.width - 6 {
                    var y = step
                    while y < size.height - 6 {
                        ctx.fill(
                            Path(ellipseIn: CGRect(x: x - 0.7, y: y - 0.7, width: 1.4, height: 1.4)),
                            with: .color(.primary.opacity(0.14))
                        )
                        y += step
                    }
                    x += step
                }
                return
            }

            var bounds = CGRect.null
            for e in elements where e.kind != .connector {
                bounds = bounds.union(e.frame)
            }
            guard !bounds.isNull, bounds.width > 0 || bounds.height > 0 else { return }
            let padded = bounds.insetBy(dx: -max(28, bounds.width * 0.12), dy: -max(28, bounds.height * 0.12))
            let inset: CGFloat = 8
            let sx = (size.width - inset * 2) / max(padded.width, 1)
            let sy = (size.height - inset * 2) / max(padded.height, 1)
            let scale = min(sx, sy)
            let ox = inset + ((size.width - inset * 2) - padded.width * scale) / 2
            let oy = inset + ((size.height - inset * 2) - padded.height * scale) / 2

            func mapPt(_ p: CGPoint) -> CGPoint {
                CGPoint(x: (p.x - padded.minX) * scale + ox, y: (p.y - padded.minY) * scale + oy)
            }
            func mapRect(_ r: CGRect) -> CGRect {
                CGRect(x: (r.minX - padded.minX) * scale + ox, y: (r.minY - padded.minY) * scale + oy,
                       width: r.width * scale, height: r.height * scale)
            }

            for e in elements where e.kind != .connector {
                let r = mapRect(e.frame)
                let resolved = e.resolvingInk(to: ink)
                let path: Path = switch e.kind {
                case .ellipse: Path(ellipseIn: r)
                case .diamond:
                    Path { p in
                        p.move(to: CGPoint(x: r.midX, y: r.minY))
                        p.addLine(to: CGPoint(x: r.maxX, y: r.midY))
                        p.addLine(to: CGPoint(x: r.midX, y: r.maxY))
                        p.addLine(to: CGPoint(x: r.minX, y: r.midY))
                        p.closeSubpath()
                    }
                default: Path(roundedRect: r, cornerRadius: min(2.5, min(r.width, r.height) * 0.22))
                }
                if resolved.style.fill.a > 0.01 {
                    let f = resolved.style.fill
                    ctx.fill(path, with: .color(Color(.sRGB, red: f.r, green: f.g, blue: f.b, opacity: min(f.a, 0.85))))
                }
                let s = resolved.style.stroke
                ctx.stroke(path, with: .color(Color(.sRGB, red: s.r, green: s.g, blue: s.b, opacity: max(s.a, 0.55))), lineWidth: 1.0)
            }
            for e in elements where e.kind == .connector {
                let pts = Connector.route(of: e, in: page, index: elementIndex).points
                guard pts.count >= 2 else { continue }
                var path = Path()
                path.move(to: mapPt(pts[0]))
                for pt in pts.dropFirst() { path.addLine(to: mapPt(pt)) }
                let s = e.resolvingInk(to: ink).style.stroke
                ctx.stroke(path, with: .color(Color(.sRGB, red: s.r, green: s.g, blue: s.b, opacity: max(s.a, 0.5))), lineWidth: 0.85)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .strokeBorder(.primary.opacity(0.08), lineWidth: 0.5)
        )
    }
}

/// Full-canvas visual overview of all pages in the drawing (`⇧⌘P`), showing live vector previews
/// and parent→child drill-down links between pages.
struct PageOverviewGrid: View {
    @ObservedObject var document: DrawingDocument
    var undoManager: UndoManager?
    var onSelectPage: (UUID) -> Void
    var onDismiss: () -> Void

    private var parentNamesByPage: [UUID: String] {
        var result: [UUID: String] = [:]
        for page in document.file.pages {
            let trail = document.file.breadcrumbTrail(to: page.id)
            if trail.count >= 2, let parent = document.file.page(trail[trail.count - 2]) {
                result[page.id] = parent.name
            }
        }
        return result
    }

    var body: some View {
        let parents = parentNamesByPage
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Label("Pages", systemImage: "square.grid.2x2")
                    .font(.headline)
                Text("\(document.file.pages.count)")
                    .font(.caption.weight(.semibold))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(Color.primary.opacity(0.07), in: Capsule())
                Spacer()
                Button {
                    document.addPage(undoManager: undoManager)
                } label: {
                    Label("New Page", systemImage: "plus")
                }
                .controlSize(.small)
                .buttonStyle(.bordered)
                IconButton("xmark", help: "Close Page Overview (Esc)") {
                    onDismiss()
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)

            Divider()

            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 190, maximum: 224), spacing: 14)], spacing: 14) {
                    ForEach(document.file.pages) { page in
                        OverviewPageCard(
                            page: page,
                            isCurrent: page.id == document.currentPageID,
                            parentName: parents[page.id],
                            canDelete: document.file.pages.count > 1,
                            onSelect: {
                                onSelectPage(page.id)
                                onDismiss()
                            },
                            onDuplicate: {
                                document.duplicatePage(page.id, undoManager: undoManager)
                            },
                            onDelete: {
                                document.deletePage(page.id, undoManager: undoManager)
                            }
                        )
                    }
                }
                .padding(16)
            }
        }
        .frame(maxWidth: 780, maxHeight: 540)
        .floatingChrome(cornerRadius: 16)
        .onExitCommand { onDismiss() }
    }
}

private struct OverviewPageCard: View {
    var page: DottieDocument
    var isCurrent: Bool
    var parentName: String?
    var canDelete: Bool
    var onSelect: () -> Void
    var onDuplicate: () -> Void
    var onDelete: () -> Void
    @State private var isHovered = false

    private var elementCount: Int {
        page.elements.count
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ZStack(alignment: .topTrailing) {
                PageVectorPreview(page: page, cornerRadius: 8)
                    .frame(height: 118)

                if isHovered {
                    HStack(spacing: 4) {
                        IconButton("plus.square.on.square", help: "Duplicate Page", action: onDuplicate)
                        if canDelete {
                            IconButton("trash", help: "Delete Page", action: onDelete)
                        }
                    }
                    .padding(4)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .padding(6)
                    .transition(.opacity.combined(with: .scale(scale: 0.94)))
                }
            }

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(page.name)
                        .font(.callout.weight(isCurrent ? .semibold : .medium))
                        .foregroundStyle(isCurrent ? Color.accentColor : .primary)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    Text(elementCount == 0 ? "Empty" : "\(elementCount)")
                        .font(.caption2)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
                if let parentName {
                    HStack(spacing: 3) {
                        Image(systemName: "arrow.turn.down.right")
                            .font(.system(size: 9, weight: .semibold))
                        Text("from \(parentName)")
                            .font(.caption2)
                            .lineLimit(1)
                    }
                    .foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 2)
        }
        .padding(8)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(isCurrent ? Color.accentColor.opacity(0.10) : (isHovered ? Color.primary.opacity(0.06) : Color.primary.opacity(0.025)))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(
                    isCurrent ? Color.accentColor : (isHovered ? Color.primary.opacity(0.22) : Color.primary.opacity(0.08)),
                    lineWidth: isCurrent ? 1.5 : 0.75
                )
        )
        .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .onHover { hovering in withAnimation(.easeOut(duration: 0.14)) { isHovered = hovering } }
        .onTapGesture(perform: onSelect)
    }
}
