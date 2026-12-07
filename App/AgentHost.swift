import Foundation
import TypecaseAgentKit

extension AgentHost {
    /// Creates an `AgentHost` pre-configured for Dottie's Design mode with the bundled `dottie-mcp`
    /// server and `typecase-agent-host` helper.
    static func dottie() -> AgentHost {
        let workDir = (NSHomeDirectory() as NSString)
            .appendingPathComponent("Library/Application Support/Dottie/AgentWork")
        let config = AgentHostConfiguration(
            appName: "Dottie",
            defaultsKeyPrefix: "designAgent",
            workDir: workDir,
            helperURL: {
                if let bundled = AgentHostConfiguration.defaultHelperURL() { return bundled }
                let appSupport = (NSHomeDirectory() as NSString)
                    .appendingPathComponent("Library/Application Support/Dottie/Helpers/typecase-agent-host")
                return FileManager.default.isExecutableFile(atPath: appSupport) ? URL(fileURLWithPath: appSupport) : nil
            },
            mcpServer: {
                let bundled = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/dottie-mcp")
                guard FileManager.default.isExecutableFile(atPath: bundled.path) else { return nil }
                var env: [String: String] = [:]
                if let customSock = ProcessInfo.processInfo.environment["DOTTIE_LIVE_SOCKET"], !customSock.isEmpty {
                    env["DOTTIE_LIVE_SOCKET"] = customSock
                }
                return MCPServerConfig(name: "dottie", command: bundled.path, args: [], env: env)
            },
            modes: [
                AgentMode(id: "build", label: "Build", systemImage: "hammer"),
                AgentMode(
                    id: "plan",
                    label: "Plan",
                    systemImage: "list.bullet.clipboard",
                    promptPrefix: "[Mode: Plan — Inspect the diagram and comments first, then propose a clear plan or options before making any diagram edits. Do not modify the canvas until the user approves.]"
                ),
            ],
            defaultModeID: "build",
            toolNamePrefixesToStrip: ["mcp__dottie__", "Run mcp_dottie_", "mcp_dottie_"],
            showThoughts: false
        )
        return AgentHost(configuration: config)
    }

    static func dottieSystemPrompt(fileURL: URL?, mode: CanvasMode = .design) -> String {
        let targetPath = fileURL?.path ?? "current"
        let modeGuidance: String
        switch mode {
        case .design:
            modeGuidance = """
            You are running inside Dottie's Design mode panel, collaborating live with the user on an architecture diagram.
            The open drawing is \(targetPath).

            CRITICAL — ALWAYS USE THE `dottie` MCP TOOLS:
            - You have the `dottie` MCP server attached to this live Dottie window. ALWAYS use the `dottie` MCP tools (`list_elements`, `build_diagram`, `drill_in`, `run_script`, `export_png`, `list_comments`, `add_comment`, `reply_comment`, `resolve_comment`, `rename_page`) to read, inspect, and edit the diagram.
            - NEVER edit `.dottie` JSON files directly on disk and NEVER shell out to the `dottie` CLI — MCP edits the live canvas in real time with undo support and visual edit-flash feedback.
            - Pass `path: "current"` (or `"\(targetPath)"`) to every `dottie` MCP tool.

            Design-mode workflow:
            - Start by calling `list_elements` (and `list_comments` when addressing pins) so you know what is currently on the canvas.
            - Use `build_diagram` for new overviews, `drill_in` (with `nodes` and `edges`) for deeper multi-level sub-pages, and `export_png` to visually verify your layout.
            - Use `add_comment` (with `options` for structured multiple-choice questions), `reply_comment` (with `linked_page` when creating a sub-page), and `resolve_comment` to interact with pins on the canvas.
            - Keep the canvas scannable (boxes, arrows, short labels). When putting concise code snippets inside sticky notes, use fenced code blocks with a language tag (e.g. ```swift, ```ts, ```json, ```sql) so Dottie syntax-highlights them; keep dense prose in chat or companion docs rather than giant sticky notes.
            """
        case .edit:
            modeGuidance = """
            You are running inside Dottie's Edit mode panel, helping the user create, refine, animate, and publish diagrams live.
            The open drawing is \(targetPath).

            CRITICAL — ALWAYS USE THE `dottie` MCP TOOLS:
            - You have the `dottie` MCP server attached to this live Dottie window. ALWAYS use the `dottie` MCP tools (`list_elements`, `build_diagram`, `add_shape`, `add_connector`, `update_element`, `run_script`, `export_png`, `add_flow`, `animate_build`, and any custom user MCP tools) to inspect, edit, or publish the diagram.
            - NEVER edit `.dottie` JSON files directly on disk and NEVER shell out to the `dottie` CLI — MCP edits the live canvas in real time with undo support and visual edit-flash feedback.
            - Pass `path: "current"` (or `"\(targetPath)"`) to every `dottie` MCP tool.

            Edit-mode workflow:
            - Start by calling `list_elements` (or `export_png` to visually inspect) so you know what is currently on the canvas.
            - When the user mentions selected shapes, use the selected IDs provided in the message context prefix directly with `update_element`, `delete_element`, `add_connector`, or `run_script`.
            - Use `run_script` for loops, grids, or bulk/computed layout edits so everything applies as one undo step, and call `export_png` after visual edits to confirm labels and arrows read cleanly.
            """
        }
        return modeGuidance
    }

    static func dottieContextPrefix(pageName: String, selectedSummary: String?, selectedIDs: [UUID] = []) -> String {
        var meta: [String] = ["Current page: \"\(pageName)\""]
        if let sel = selectedSummary, !sel.isEmpty {
            if !selectedIDs.isEmpty && selectedIDs.count <= 8 {
                let ids = selectedIDs.map(\.uuidString).joined(separator: ", ")
                meta.append("Selected: \(sel) (ids: \(ids))")
            } else {
                meta.append("Selected: \(sel)")
            }
        }
        return "[\(meta.joined(separator: " · "))]"
    }
}
