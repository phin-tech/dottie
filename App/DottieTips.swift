import SwiftUI
import TipKit

/// Native macOS 14+ TipKit configuration and contextual discovery tips for Dottie.
enum DottieTips {
    static func configure() {
        // Keep automated debug snapshots uncluttered.
        guard ProcessInfo.processInfo.environment["DOTTIE_LIVE_SOCKET"] == nil else { return }
        try? Tips.configure([
            .displayFrequency(.daily),
            .datastoreLocation(.applicationDefault),
        ])
    }

    static func reset() {
        try? Tips.resetDatastore()
    }
}

struct AgentPanelTip: Tip {
    var title: Text { Text("Sketch with your Agent") }
    var message: Text? {
        Text("Open the Agent panel (⌥⌘A) to generate diagrams, clean up layouts, or run custom MCP tools live.")
    }
    var image: Image? { Image(systemName: "sparkles") }
}

struct DesignModeTip: Tip {
    var title: Text { Text("Drill down in Design mode") }
    var message: Text? {
        Text("Switch to Design mode (⇧⌘D) to pin review comments, lasso regions, and navigate multi-page architectures.")
    }
    var image: Image? { Image(systemName: "bubble.left.and.text.bubble.right") }
}

struct CommandPaletteTip: Tip {
    var title: Text { Text("Quick actions with ⌘K") }
    var message: Text? {
        Text("Search any action, cycle grid styles, open Page Overview (⇧⌘P), or run custom MCP scripts.")
    }
    var image: Image? { Image(systemName: "command") }
}
