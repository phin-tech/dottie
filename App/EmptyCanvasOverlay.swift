import SwiftUI
import DottieKit

/// Starter templates available from the empty canvas overlay.
enum StarterDiagram: String, CaseIterable, Identifiable {
    case flowchart, architecture, notes
    var id: String { rawValue }

    var title: String {
        switch self {
        case .flowchart: "Flowchart"
        case .architecture: "Architecture"
        case .notes: "Sticky Board"
        }
    }

    var symbol: String {
        switch self {
        case .flowchart: "arrow.triangle.branch"
        case .architecture: "square.stack.3d.up"
        case .notes: "note.text"
        }
    }

    var actionName: String { "Insert \(title) Starter" }

    /// Builds a clean, well-proportioned sketchy starter diagram on `layerID`.
    func elements(on layerID: UUID) -> [Element] {
        func style(fill: RGBA, fillStyle: DottieKit.FillStyle = .solid) -> Style {
            var s = Style()
            s.fill = fill
            s.fillStyle = fillStyle
            s.roughness = 1.0
            s.strokeWidth = 2
            return s
        }

        switch self {
        case .flowchart:
            let start = Element(
                kind: .ellipse,
                frame: CGRect(x: 120, y: 200, width: 140, height: 68),
                style: style(fill: RGBA(r: 0.85, g: 0.93, b: 1.0, a: 0.85)),
                layerID: layerID,
                text: "Start"
            )
            let check = Element(
                kind: .diamond,
                frame: CGRect(x: 330, y: 184, width: 150, height: 100),
                style: style(fill: RGBA(r: 1.0, g: 0.95, b: 0.78, a: 0.88)),
                layerID: layerID,
                text: "Valid?"
            )
            let ship = Element(
                kind: .rectangle,
                frame: CGRect(x: 560, y: 200, width: 156, height: 68),
                style: style(fill: RGBA(r: 0.84, g: 0.96, b: 0.86, a: 0.88)),
                layerID: layerID,
                text: "Ship it"
            )
            let fix = Element(
                kind: .rectangle,
                frame: CGRect(x: 330, y: 356, width: 150, height: 64),
                style: style(fill: RGBA(r: 1.0, g: 0.88, b: 0.88, a: 0.88)),
                layerID: layerID,
                text: "Fix & retry"
            )
            let c1 = Element(
                kind: .connector,
                frame: .zero,
                style: Style(),
                layerID: layerID,
                connector: ConnectorData(start: .bound(start.id, port: .right), end: .bound(check.id, port: .left), routing: .straight)
            )
            let c2 = Element(
                kind: .connector,
                frame: .zero,
                style: Style(),
                layerID: layerID,
                text: "Yes",
                connector: ConnectorData(start: .bound(check.id, port: .right), end: .bound(ship.id, port: .left), routing: .straight)
            )
            let c3 = Element(
                kind: .connector,
                frame: .zero,
                style: Style(),
                layerID: layerID,
                text: "No",
                connector: ConnectorData(start: .bound(check.id, port: .bottom), end: .bound(fix.id, port: .top), routing: .straight)
            )
            return [start, check, ship, fix, c1, c2, c3]

        case .architecture:
            let client = Element(
                kind: .rectangle,
                frame: CGRect(x: 100, y: 210, width: 148, height: 72),
                style: style(fill: RGBA(r: 0.92, g: 0.88, b: 1.0, a: 0.88)),
                layerID: layerID,
                text: "Client App"
            )
            let api = Element(
                kind: .rectangle,
                frame: CGRect(x: 330, y: 210, width: 156, height: 72),
                style: style(fill: RGBA(r: 0.84, g: 0.92, b: 1.0, a: 0.88)),
                layerID: layerID,
                text: "API Gateway"
            )
            let service = Element(
                kind: .rectangle,
                frame: CGRect(x: 568, y: 150, width: 156, height: 68),
                style: style(fill: RGBA(r: 0.85, g: 0.96, b: 0.86, a: 0.88)),
                layerID: layerID,
                text: "Core Service"
            )
            let db = Element(
                kind: .ellipse,
                frame: CGRect(x: 568, y: 274, width: 156, height: 72),
                style: style(fill: RGBA(r: 1.0, g: 0.94, b: 0.80, a: 0.88)),
                layerID: layerID,
                text: "Database"
            )
            let c1 = Element(
                kind: .connector,
                frame: .zero,
                style: Style(),
                layerID: layerID,
                text: "HTTPS",
                connector: ConnectorData(start: .bound(client.id, port: .right), end: .bound(api.id, port: .left), routing: .straight)
            )
            let c2 = Element(
                kind: .connector,
                frame: .zero,
                style: Style(),
                layerID: layerID,
                connector: ConnectorData(start: .bound(api.id, port: .right), end: .bound(service.id, port: .left), routing: .curved)
            )
            let c3 = Element(
                kind: .connector,
                frame: .zero,
                style: Style(),
                layerID: layerID,
                connector: ConnectorData(start: .bound(api.id, port: .right), end: .bound(db.id, port: .left), routing: .curved)
            )
            return [client, api, service, db, c1, c2, c3]

        case .notes:
            let n1 = Element(
                kind: .note,
                frame: CGRect(x: 120, y: 160, width: 180, height: 160),
                style: style(fill: RGBA(r: 1.0, g: 0.96, b: 0.72, a: 1.0)),
                layerID: layerID,
                text: "# Ideas\n- Sketch flows\n- Link pages"
            )
            let n2 = Element(
                kind: .note,
                frame: CGRect(x: 332, y: 160, width: 180, height: 160),
                style: style(fill: RGBA(r: 0.82, g: 0.94, b: 1.0, a: 1.0)),
                layerID: layerID,
                text: "# In Progress\n- Polish UI\n- Review layout"
            )
            let n3 = Element(
                kind: .note,
                frame: CGRect(x: 544, y: 160, width: 180, height: 160),
                style: style(fill: RGBA(r: 0.84, g: 0.97, b: 0.85, a: 1.0)),
                layerID: layerID,
                text: "# Ready\n- Export SVG\n- Share link"
            )
            return [n1, n2, n3]
        }
    }
}

/// Non-blocking empty-canvas quick-start prompt. Clicks outside the starter chips pass straight through
/// to the canvas so the user can start drawing immediately, and the overlay dissolves on the first shape.
struct EmptyCanvasOverlay: View {
    var onInsertStarter: (StarterDiagram) -> Void
    var onAskAgent: () -> Void

    var body: some View {
        VStack(spacing: 16) {
            VStack(spacing: 5) {
                Text("Start sketching")
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(.primary.opacity(0.68))
                Text("Press R for rectangle  ·  O for ellipse  ·  C for connector  ·  T for text  ·  ⌘K for commands")
                    .font(.caption)
                    .foregroundStyle(.secondary.opacity(0.75))
            }
            .allowsHitTesting(false)

            HStack(spacing: 8) {
                ForEach(StarterDiagram.allCases) { starter in
                    StarterChipButton(title: starter.title, symbol: starter.symbol) {
                        onInsertStarter(starter)
                    }
                }
                StarterChipButton(title: "Draft with Agent", symbol: "sparkles", accent: true) {
                    onAskAgent()
                }
            }
        }
        .padding(.horizontal, 20)
    }
}

private struct StarterChipButton: View {
    var title: String
    var symbol: String
    var accent: Bool = false
    var action: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: symbol)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(accent ? Color.accentColor : .secondary)
                Text(title)
                    .font(.callout.weight(.medium))
                    .foregroundStyle(accent ? Color.accentColor : .primary)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(accent
                          ? Color.accentColor.opacity(isHovered ? 0.18 : 0.11)
                          : (isHovered ? Color.primary.opacity(0.08) : Color.clear))
            )
            .floatingChrome(cornerRadius: 10)
            .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(TactilePressButtonStyle())
        .onHover { isHovered = $0 }
    }
}

/// Subtle floating status pill shown at the top-center of the canvas while the Agent is actively answering.
struct AgentPresencePill: View {
    var agentName: String
    var onTap: () -> Void
    @State private var pulse = false

    var body: some View {
        Button(action: onTap) {
            HStack(spacing: 7) {
                Circle()
                    .fill(Color.accentColor)
                    .frame(width: 7, height: 7)
                    .scaleEffect(pulse ? 1.25 : 0.85)
                    .opacity(pulse ? 1.0 : 0.45)
                Image(systemName: "sparkles")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Color.accentColor)
                Text("\(agentName) is working…")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.primary)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .floatingChrome(cornerRadius: 14)
        }
        .buttonStyle(TactilePressButtonStyle())
        .onAppear {
            withAnimation(.easeInOut(duration: 0.9).repeatForever(autoreverses: true)) {
                pulse = true
            }
        }
    }
}
