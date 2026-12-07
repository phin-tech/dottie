import SwiftUI
import DottieKit
import TypecaseAgentKit

/// Dottie's Agent panel — thin wrapper around reusable `TypecaseAgentKit.AgentChatView` for Edit and Design modes.
struct DesignAgentPanel: View {
    @ObservedObject var document: DrawingDocument
    @ObservedObject var design: DesignModeState
    @ObservedObject var agentHost: AgentHost
    var fileURL: URL?
    var selectedSummary: String?
    var selectedIDs: [UUID] = []
    var mode: CanvasMode = .design

    private var contextLabel: String {
        if let sel = selectedSummary, !sel.isEmpty {
            return "\(document.page.name) · \(sel)"
        }
        return document.page.name
    }

    private var subtitle: String {
        switch mode {
        case .design:
            "Dottie MCP is pre-wired to this drawing. Ask to draft an architecture, drill into a component, or review your layout."
        case .edit:
            "Dottie MCP is pre-wired to this drawing. Ask to generate diagrams, clean up layout, add animations, or run custom MCP tools."
        }
    }

    private var starterPrompts: [String] {
        switch mode {
        case .design:
            var list = ["Review this diagram for gaps or bottlenecks"]
            if !design.activePrompts.isEmpty {
                list.append("Check list_comments and address all open comments")
            } else {
                list.append("Suggest which components should drill down into sub-pages")
            }
            list.append("Clean up the layout and align spacing")
            return list
        case .edit:
            if selectedSummary != nil {
                return [
                    "Clean up and align the selected shapes",
                    "Add a transition or flow animation to the selection",
                    "Review this diagram for gaps or clarity",
                ]
            }
            return [
                "Clean up the layout and align spacing",
                "Add animations or traffic flows to this diagram",
                "Review this diagram for gaps or bottlenecks",
            ]
        }
    }

    var body: some View {
        AgentChatView(
            host: agentHost,
            subtitle: subtitle,
            contextLabel: contextLabel,
            contextPrefix: AgentHost.dottieContextPrefix(pageName: document.page.name, selectedSummary: selectedSummary, selectedIDs: selectedIDs),
            placeholder: "Ask \(agentHost.selectedHarness?.label ?? "agent") about this diagram…",
            starterPrompts: starterPrompts
        )
    }
}
