import SwiftUI
import DottieKit
import TypecaseAgentKit

/// Dottie's Design mode Agent tab — thin wrapper around reusable `TypecaseAgentKit.AgentChatView`.
struct DesignAgentPanel: View {
    @ObservedObject var document: DrawingDocument
    @ObservedObject var design: DesignModeState
    @ObservedObject var agentHost: AgentHost
    var fileURL: URL?
    var selectedSummary: String?

    private var contextLabel: String {
        if let sel = selectedSummary, !sel.isEmpty {
            return "\(document.page.name) · \(sel)"
        }
        return document.page.name
    }

    private var starterPrompts: [String] {
        var list = ["Review this diagram for gaps or bottlenecks"]
        if !design.activePrompts.isEmpty {
            list.append("Check list_comments and address all open comments")
        } else {
            list.append("Suggest which components should drill down into sub-pages")
        }
        list.append("Clean up the layout and align spacing")
        return list
    }

    var body: some View {
        AgentChatView(
            host: agentHost,
            subtitle: "Dottie MCP is pre-wired to this drawing. Ask to draft an architecture, drill into a component, or review your layout.",
            contextLabel: contextLabel,
            contextPrefix: AgentHost.dottieContextPrefix(pageName: document.page.name, selectedSummary: selectedSummary),
            placeholder: "Ask \(agentHost.selectedHarness?.label ?? "agent") about this diagram…",
            starterPrompts: starterPrompts
        )
    }
}
