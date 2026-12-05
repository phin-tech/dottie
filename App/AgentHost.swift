import SwiftUI
import AppKit
import DottieKit

/// A discovered coding agent harness installed on the user's Mac (from `typecase-agent-host`).
struct DiscoveredHarness: Codable, Identifiable, Equatable, Sendable {
    struct ACPConfig: Codable, Equatable, Sendable {
        var label: String
        var command: String
        var args: [String]
        var env: [String: String]?
    }

    var id: String
    var label: String
    var kind: String
    var acp: ACPConfig?
    var available: Bool
}

/// One message turn in the in-app Agent panel.
struct AgentChatMessage: Identifiable, Equatable {
    enum Role: Equatable { case user, assistant, error }

    struct ToolCall: Identifiable, Equatable {
        enum State: Equatable { case running, done, failed }
        var id: String
        var name: String
        var input: String
        var state: State = .running
    }

    var id = UUID()
    var role: Role
    var text: String
    var thought: String = ""
    var tools: [ToolCall] = []
    var createdAt: Date = Date()
}

/// Manages a `typecase-agent-host` subprocess for a Dottie window so the user can chat with their
/// installed coding agent harness (Claude Code, Pi, oh-my-pi, OpenCode, etc.) directly inside Dottie.
@MainActor
final class AgentHost: ObservableObject {
    @Published private(set) var harnesses: [DiscoveredHarness] = []
    @Published var selectedHarnessID: String = UserDefaults.standard.string(forKey: "designAgentHarnessID") ?? "claude" {
        didSet {
            UserDefaults.standard.set(selectedHarnessID, forKey: "designAgentHarnessID")
            if oldValue != selectedHarnessID, isSessionStarted {
                resetSession()
            }
        }
    }
    @Published var readsFolder: URL? {
        didSet {
            if oldValue != readsFolder, isSessionStarted {
                resetSession()
            }
        }
    }
    @Published private(set) var messages: [AgentChatMessage] = []
    @Published private(set) var isAnswering = false
    @Published private(set) var isSessionStarted = false
    @Published private(set) var helperMissing = false
    @Published private(set) var statusText: String?

    private var process: Process?
    private var stdinHandle: FileHandle?
    private var readTask: Task<Void, Never>?
    private var sessionID: String?
    private var activeAssistantID: UUID?

    var availableHarnesses: [DiscoveredHarness] { harnesses.filter(\.available) }
    var selectedHarness: DiscoveredHarness? {
        availableHarnesses.first(where: { $0.id == selectedHarnessID }) ?? availableHarnesses.first
    }

    nonisolated deinit {
        // Process cleanup happens in terminateHost() via window teardown; best-effort fallback.
    }

    /// Locates the bundled `typecase-agent-host` helper binary.
    private static func helperURL() -> URL? {
        let bundled = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/typecase-agent-host")
        if FileManager.default.isExecutableFile(atPath: bundled.path) { return bundled }
        let appSupport = (NSHomeDirectory() as NSString)
            .appendingPathComponent("Library/Application Support/Dottie/Helpers/typecase-agent-host")
        if FileManager.default.isExecutableFile(atPath: appSupport) { return URL(fileURLWithPath: appSupport) }
        return nil
    }

    /// Locates Dottie's bundled `dottie-mcp` server binary.
    private static func mcpServerPath() -> String? {
        let bundled = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/dottie-mcp")
        if FileManager.default.isExecutableFile(atPath: bundled.path) { return bundled.path }
        return nil
    }

    /// Starts the host helper if needed and discovers installed harnesses.
    func ensureReady() {
        guard process == nil else {
            if harnesses.isEmpty { sendRaw(["op": "discover"]) }
            return
        }
        guard let url = Self.helperURL() else {
            helperMissing = true
            return
        }
        helperMissing = false

        let proc = Process()
        proc.executableURL = url
        let inPipe = Pipe()
        let outPipe = Pipe()
        proc.standardInput = inPipe
        proc.standardOutput = outPipe
        proc.standardError = FileHandle.nullDevice

        do {
            try proc.run()
        } catch {
            statusText = "Couldn't launch agent host: \(error.localizedDescription)"
            return
        }

        process = proc
        stdinHandle = inPipe.fileHandleForWriting

        let stdoutHandle = outPipe.fileHandleForReading
        readTask = Task.detached(priority: .userInitiated) { [weak self] in
            var buffer = Data()
            while !Task.isCancelled {
                let chunk = stdoutHandle.availableData
                if chunk.isEmpty { break }
                buffer.append(chunk)
                while let nl = buffer.firstIndex(of: 0x0A) {
                    let lineData = buffer[..<nl]
                    buffer.removeSubrange(...nl)
                    guard !lineData.isEmpty else { continue }
                    let copied = Data(lineData)
                    await self?.handleHostLine(copied)
                }
            }
            await self?.handleHostClosed()
        }

        sendRaw(["op": "discover"])
    }

    /// Picks a read-only project folder so the agent can inspect code while diagramming.
    func pickReadsFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "Allow Read Access"
        panel.message = "Choose a project folder the agent may read (read-only) while designing."
        if panel.runModal() == .OK {
            readsFolder = panel.url
        }
    }

    /// Sends a user message to the active harness, starting a session automatically if needed.
    func send(_ text: String, fileURL: URL?, currentPageName: String, selectedSummary: String?) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        ensureReady()
        guard process != nil else { return }

        if !isSessionStarted {
            guard startSession(fileURL: fileURL) else { return }
        }

        messages.append(AgentChatMessage(role: .user, text: trimmed))
        let assistant = AgentChatMessage(role: .assistant, text: "")
        activeAssistantID = assistant.id
        messages.append(assistant)
        isAnswering = true
        statusText = nil

        var contextual = trimmed
        var meta: [String] = ["Current page: \"\(currentPageName)\""]
        if let sel = selectedSummary, !sel.isEmpty { meta.append("Selected: \(sel)") }
        contextual = "[\(meta.joined(separator: " · "))]\n\n\(trimmed)"
        sendRaw(["op": "say", "message": contextual])
    }

    func stopAnswering() {
        guard isAnswering else { return }
        sendRaw(["op": "stop"])
        isAnswering = false
        activeAssistantID = nil
    }

    func resetSession() {
        sendRaw(["op": "stop"])
        isSessionStarted = false
        isAnswering = false
        sessionID = nil
        activeAssistantID = nil
        messages.removeAll()
        statusText = nil
    }

    func shutdown() {
        readTask?.cancel()
        readTask = nil
        sendRaw(["op": "quit"])
        stdinHandle?.closeFile()
        stdinHandle = nil
        if let proc = process, proc.isRunning { proc.terminate() }
        process = nil
        isSessionStarted = false
        isAnswering = false
    }

    // MARK: - Private

    private func startSession(fileURL: URL?) -> Bool {
        guard let harness = selectedHarness else {
            messages.append(AgentChatMessage(role: .error, text: "No supported coding agent harness found on your shell PATH (install Claude Code, Pi, oh-my-pi, or OpenCode)."))
            return false
        }
        guard let mcpPath = Self.mcpServerPath() else {
            messages.append(AgentChatMessage(role: .error, text: "Bundled dottie-mcp helper not found inside Dottie.app."))
            return false
        }

        let workDir = (NSHomeDirectory() as NSString)
            .appendingPathComponent("Library/Application Support/Dottie/AgentWork")
        let targetPath = fileURL?.path ?? "current"
        let prompt = """
        You are running inside Dottie's Design mode panel, collaborating live with the user on an architecture diagram.
        The open drawing is \(targetPath) (you can also pass path: "current" to any Dottie MCP tool).
        - Use build_diagram for new overviews, drill_in (with nodes and edges) for deeper multi-level sub-pages, and export_png to inspect your layout.
        - Use list_comments, add_comment (with optional options for structured multiple-choice questions), reply_comment (with linked_page when creating a sub-page), and resolve_comment to interact with pins on the canvas.
        - Keep the canvas scannable (boxes, arrows, short labels); keep dense config details concise or in chat/companion docs rather than huge sticky notes.
        """

        var payload: [String: Any] = [
            "op": "start",
            "kind": harness.kind,
            "work_dir": workDir,
            "mcp_name": "dottie",
            "mcp_command": mcpPath,
            "mcp_args": [String](),
            "prompt": prompt,
            "begun": false,
        ]
        if let customSock = ProcessInfo.processInfo.environment["DOTTIE_LIVE_SOCKET"], !customSock.isEmpty {
            payload["mcp_env"] = ["DOTTIE_LIVE_SOCKET": customSock]
        }
        if let acp = harness.acp {
            var acpDict: [String: Any] = [
                "label": acp.label,
                "command": acp.command,
                "args": acp.args,
            ]
            if let env = acp.env { acpDict["env"] = env }
            payload["acp"] = acpDict
        }
        if let reads = readsFolder {
            payload["reads"] = reads.path
        }

        sendRaw(payload)
        isSessionStarted = true
        return true
    }

    private func sendRaw(_ obj: [String: Any]) {
        guard let handle = stdinHandle,
              var data = try? JSONSerialization.data(withJSONObject: obj) else { return }
        data.append(0x0A)
        try? handle.write(contentsOf: data)
    }

    private func handleHostLine(_ data: Data) {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let event = json["event"] as? String else { return }

        switch event {
        case "discovered":
            if let agentsObj = json["agents"],
               let agentsData = try? JSONSerialization.data(withJSONObject: agentsObj),
               let decoded = try? JSONDecoder().decode([DiscoveredHarness].self, from: agentsData) {
                harnesses = decoded
                if selectedHarness == nil, let first = decoded.first(where: \.available) {
                    selectedHarnessID = first.id
                }
            }

        case "started":
            if let sid = json["session_id"] as? String { sessionID = sid }
            isSessionStarted = true

        case "session":
            if let sid = json["id"] as? String { sessionID = sid }

        case "text":
            guard let chunk = json["text"] as? String else { return }
            mutateActiveAssistant { $0.text += chunk }

        case "thought":
            guard let chunk = json["text"] as? String else { return }
            mutateActiveAssistant { $0.thought += chunk }

        case "tool":
            let id = json["id"] as? String ?? UUID().uuidString
            let name = (json["name"] as? String ?? "tool")
                .replacingOccurrences(of: "mcp__dottie__", with: "")
            let input = json["input"] as? String ?? ""
            mutateActiveAssistant { msg in
                if let idx = msg.tools.firstIndex(where: { $0.id == id }) {
                    msg.tools[idx].name = name
                    msg.tools[idx].input = input
                } else {
                    msg.tools.append(.init(id: id, name: name, input: input, state: .running))
                }
            }

        case "tool_ended":
            guard let id = json["id"] as? String else { return }
            let failed = json["failed"] as? Bool ?? false
            mutateActiveAssistant { msg in
                if let idx = msg.tools.firstIndex(where: { $0.id == id }) {
                    msg.tools[idx].state = failed ? .failed : .done
                }
            }

        case "done":
            isAnswering = false
            // Drop empty trailing assistant bubble if the agent only ran tools without text.
            if let aid = activeAssistantID,
               let idx = messages.firstIndex(where: { $0.id == aid }),
               messages[idx].text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
               messages[idx].tools.isEmpty {
                messages.remove(at: idx)
            }
            activeAssistantID = nil

        case "failed":
            let message = json["message"] as? String ?? "Agent failed"
            isAnswering = false
            activeAssistantID = nil
            messages.append(AgentChatMessage(role: .error, text: message))

        case "exited":
            isAnswering = false
            isSessionStarted = false
            activeAssistantID = nil

        default:
            break
        }
    }

    private func handleHostClosed() {
        process = nil
        stdinHandle = nil
        isAnswering = false
        isSessionStarted = false
        activeAssistantID = nil
    }

    private func mutateActiveAssistant(_ body: (inout AgentChatMessage) -> Void) {
        if let aid = activeAssistantID, let idx = messages.firstIndex(where: { $0.id == aid }) {
            body(&messages[idx])
        } else {
            var fresh = AgentChatMessage(role: .assistant, text: "")
            body(&fresh)
            activeAssistantID = fresh.id
            messages.append(fresh)
        }
    }
}
