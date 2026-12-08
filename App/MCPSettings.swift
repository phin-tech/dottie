import SwiftUI
import AppKit
import DottieKit

/// Settings ▸ MCP: where the agent server is, whether the app is accepting live edits, the
/// command that registers it with an MCP client, agent skills, and custom script MCP tools.
struct MCPSettings: View {
    @AppStorage(Pref.mcpBinaryPath) private var customPath = ""
    @ObservedObject private var customTools = CustomToolHost.shared
    @State private var clientRefresh = 0
    @State private var clientMessage: String?

    static let skillInstallCommand = "npx skills add phin-tech/dottie"

    /// Bundled helper inside `Dottie.app`, with SwiftPM build fallbacks in Debug builds.
    static var guessedPath: String {
        let bundled = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/dottie-mcp").path
        #if DEBUG
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let candidates = [
            bundled,
            root.appendingPathComponent(".build/release/dottie-mcp").path,
            root.appendingPathComponent(".build/debug/dottie-mcp").path,
        ]
        return candidates.first { FileManager.default.isExecutableFile(atPath: $0) } ?? candidates[1]
        #else
        return bundled
        #endif
    }

    static var resolvedBinaryPath: String {
        let custom = UserDefaults.standard.string(forKey: Pref.mcpBinaryPath) ?? ""
        return custom.isEmpty ? guessedPath : custom
    }

    static func claudeAddCommand(for path: String = resolvedBinaryPath) -> String {
        "claude mcp add dottie -- \(shellQuoted(path))"
    }

    static func jsonConfig(for path: String = resolvedBinaryPath) -> String {
        "{\n  \"mcpServers\": {\n    \"dottie\": { \"command\": \(jsonQuoted(path)) }\n  }\n}"
    }

    private var binaryPath: String { customPath.isEmpty ? Self.guessedPath : customPath }
    private var binaryExists: Bool { FileManager.default.isExecutableFile(atPath: binaryPath) }
    private var addCommand: String { Self.claudeAddCommand(for: binaryPath) }
    private var jsonConfig: String { Self.jsonConfig(for: binaryPath) }

    var body: some View {
        Form {
            Section {
                TimelineView(.periodic(from: .now, by: 2)) { _ in
                    let open = LiveRegistry.shared.openPaths
                    LabeledContent("Status") {
                        Label(LiveServer.shared.isListening ? "Accepting live edits" : "Not listening",
                              systemImage: LiveServer.shared.isListening ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                            .foregroundStyle(LiveServer.shared.isListening ? Color.green : Color.orange)
                    }
                    LabeledContent("Open documents", value: "\(open.count)")
                }
                LabeledContent("Socket") {
                    Text(LiveSocket.path).font(.caption.monospaced()).textSelection(.enabled)
                        .lineLimit(2).truncationMode(.middle)
                }
            } header: {
                Text("Live mode")
            } footer: {
                Text("While a document is open here, agent edits apply to it directly and show up in Edit ▸ Undo. Save to keep them.")
                    .foregroundStyle(.secondary)
            }

            Section {
                LabeledContent("Path") {
                    Text(binaryPath).font(.caption.monospaced()).textSelection(.enabled)
                        .lineLimit(2).truncationMode(.middle)
                }
                LabeledContent("Binary") {
                    Label(binaryExists ? "Found" : "Not built",
                          systemImage: binaryExists ? "checkmark.circle.fill" : "xmark.circle.fill")
                        .foregroundStyle(binaryExists ? Color.green : Color.red)
                }
                HStack {
                    Button("Choose…", action: chooseBinary)
                    if !customPath.isEmpty { Button("Use Default") { customPath = "" } }
                    Spacer()
                    Button("Reveal in Finder") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: binaryPath)]) }
                        .disabled(!binaryExists)
                }
            } header: {
                Text("Server")
            } footer: {
                if !binaryExists {
                    Text("Build it with: swift build -c release --product dottie-mcp").foregroundStyle(.secondary)
                }
            }

            Section("Add to an MCP client") {
                let _ = clientRefresh
                let detected = MCPClientTarget.allCases.filter(\.isInstalled)
                ForEach(detected) { target in
                    let configured = target.isConfigured
                    HStack(spacing: 8) {
                        Image(systemName: target.symbol)
                            .foregroundStyle(target.isGateway ? Color.accentColor : .secondary)
                            .frame(width: 16)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(target.name)
                            Text(target.subtitle)
                                .font(.caption2.monospaced())
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        if configured {
                            Label("Added", systemImage: "checkmark.circle.fill")
                                .font(.caption)
                                .foregroundStyle(.green)
                        }
                        Button(configured ? "Update" : "Add") {
                            do {
                                clientMessage = try target.install(binaryPath: binaryPath)
                            } catch {
                                clientMessage = "Could not update \(target.name): \(error.localizedDescription)"
                            }
                            clientRefresh += 1
                        }
                        .controlSize(.small)
                        .disabled(!binaryExists)
                    }
                }
                if let clientMessage {
                    Text(clientMessage)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                SnippetRow(title: "Claude Code", text: addCommand)
                SnippetRow(title: "JSON config (Claude Desktop and others)", text: jsonConfig)
            }

            Section {
                SnippetRow(title: "Install command", text: Self.skillInstallCommand)
            } header: {
                Text("Agent skills")
            } footer: {
                Text("Installs the Dottie skills for Claude Code, Codex, Cursor, and other assistants.")
                    .foregroundStyle(.secondary)
            }

            Section {
                if customTools.entries.isEmpty {
                    Text("No custom tool scripts installed.")
                        .foregroundStyle(.secondary)
                }
                ForEach(customTools.entries, id: \.id) { tool in
                    CustomToolRow(tool: tool) { on in
                        customTools.setEnabled(tool.id, on)
                    }
                }
                if let error = customTools.storeError {
                    Text(error).font(.caption).foregroundStyle(.red)
                }
                HStack {
                    Button("Open Folder") { customTools.openFolder() }
                    Button("Reload") { customTools.reload() }
                    Spacer()
                }
            } header: {
                Text("Custom tool scripts")
            } footer: {
                Text("Executable scripts (.sh, .py, etc.) and Dottie .js scripts in Application Support/Dottie/MCPTools are exposed as MCP tools. Optional metadata: # @mcp-description, # @mcp-param name:type=default, or a <script>.json sidecar. Executables receive DOTTIE_SNAPSHOT_PATH, DOTTIE_FILE_PATH, DOTTIE_CLI, DOTTIE_ARGS_JSON, and JSON on stdin.")
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .frame(height: 640)
        .onAppear { customTools.reload() }
    }

    private func chooseBinary() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.message = "Choose the dottie-mcp executable"
        if panel.runModal() == .OK, let url = panel.url { customPath = url.path }
    }

    static func shellQuoted(_ s: String) -> String {
        s.contains(where: { " '\"\\$`".contains($0) }) ? "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'" : s
    }

    static func jsonQuoted(_ s: String) -> String {
        (try? JSONEncoder().encode(s)).flatMap { String(data: $0, encoding: .utf8) } ?? "\"\(s)\""
    }
}

/// Monospaced command or config block with a click-to-copy button and brief confirmation state.
private struct SnippetRow: View {
    let title: String
    let text: String
    @State private var copied = false
    @State private var resetTask: Task<Void, Never>?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(title)
                Spacer()
                Button {
                    copyToPasteboard()
                } label: {
                    Label(copied ? "Copied" : "Copy", systemImage: copied ? "checkmark" : "doc.on.doc")
                }
                .foregroundStyle(copied ? .green : .primary)
                .help("Click to copy")
            }
            Text(text)
                .font(.caption.monospaced())
                .textSelection(.enabled)
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(.quaternary, in: RoundedRectangle(cornerRadius: 6))
        }
        .onDisappear {
            resetTask?.cancel()
            resetTask = nil
        }
    }

    private func copyToPasteboard() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        copied = true
        resetTask?.cancel()
        resetTask = Task {
            try? await Task.sleep(for: .seconds(1.4))
            guard !Task.isCancelled else { return }
            copied = false
        }
    }
}

private struct CustomToolRow: View {
    let tool: CustomToolDefinition
    let setEnabled: (Bool) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(tool.name).font(.body.monospaced()).fontWeight(.medium)
                Text(tool.kind == .script ? "JS" : "Shell")
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1)
                    .background(.quaternary, in: RoundedRectangle(cornerRadius: 4))
                Spacer()
                Toggle("On", isOn: Binding(get: { tool.enabled }, set: setEnabled))
                    .labelsHidden()
                    .toggleStyle(.switch)
            }
            Text(tool.id)
                .font(.caption.monospaced())
                .foregroundStyle(.secondary)
            if !tool.enabled {
                Text("Off").font(.caption).foregroundStyle(.secondary)
            } else if let error = tool.error {
                Text(error).font(.caption).foregroundStyle(.red).textSelection(.enabled)
            } else {
                Text(tool.description).font(.caption).foregroundStyle(.secondary)
                if !tool.parameters.isEmpty {
                    let paramList = tool.parameters.map { $0.required == true ? "\($0.name)*" : $0.name }.joined(separator: ", ")
                    Text("Parameters: \(paramList)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding(.vertical, 2)
    }
}
