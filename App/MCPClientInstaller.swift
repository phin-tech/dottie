import Foundation

/// Detects installed MCP gateways (Patchbay) and coding agents on this Mac, checks whether
/// `dottie-mcp` is already configured in each, and registers it cleanly without disturbing existing settings.
enum MCPClientTarget: String, CaseIterable, Identifiable, Sendable {
    case patchbay
    case claudeCode
    case claudeDesktop
    case codex
    case cursor
    case vsCode
    case geminiCLI
    case openCode
    case antigravity

    var id: String { rawValue }

    var name: String {
        switch self {
        case .patchbay: "Patchbay"
        case .claudeCode: "Claude Code"
        case .claudeDesktop: "Claude Desktop"
        case .codex: "Codex"
        case .cursor: "Cursor"
        case .vsCode: "VS Code"
        case .geminiCLI: "Gemini CLI"
        case .openCode: "opencode"
        case .antigravity: "Antigravity"
        }
    }

    var subtitle: String {
        switch self {
        case .patchbay: "Gateway — share with every tool"
        case .claudeCode: "~/.claude.json"
        case .claudeDesktop: "claude_desktop_config.json"
        case .codex: "~/.codex/config.toml"
        case .cursor: "~/.cursor/mcp.json"
        case .vsCode: "Code/User/mcp.json"
        case .geminiCLI: "~/.gemini/settings.json"
        case .openCode: "~/.config/opencode/opencode.json"
        case .antigravity: "~/.gemini/antigravity/mcp_config.json"
        }
    }

    var symbol: String {
        switch self {
        case .patchbay: "cable.connector"
        case .claudeCode: "terminal"
        case .claudeDesktop: "desktopcomputer"
        case .codex: "chevron.left.forwardslash.chevron.right"
        case .cursor: "cursorarrow.rays"
        case .vsCode: "curlybraces.square"
        case .geminiCLI: "sparkles"
        case .openCode: "apple.terminal"
        case .antigravity: "wand.and.stars"
        }
    }

    var isGateway: Bool { self == .patchbay }

    var configURL: URL {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let support = home.appendingPathComponent("Library/Application Support")
        switch self {
        case .patchbay:
            let legacy = support.appendingPathComponent("Patchbay/patchbay.toml")
            let xdg = home.appendingPathComponent(".config/patchbay/patchbay.toml")
            return (!FileManager.default.fileExists(atPath: xdg.path) && FileManager.default.fileExists(atPath: legacy.path)) ? legacy : xdg
        case .claudeCode:
            return home.appendingPathComponent(".claude.json")
        case .claudeDesktop:
            return support.appendingPathComponent("Claude/claude_desktop_config.json")
        case .codex:
            return home.appendingPathComponent(".codex/config.toml")
        case .cursor:
            return home.appendingPathComponent(".cursor/mcp.json")
        case .vsCode:
            return support.appendingPathComponent("Code/User/mcp.json")
        case .geminiCLI:
            return home.appendingPathComponent(".gemini/settings.json")
        case .openCode:
            return home.appendingPathComponent(".config/opencode/opencode.json")
        case .antigravity:
            return home.appendingPathComponent(".gemini/antigravity/mcp_config.json")
        }
    }

    /// Best-effort check for whether this app, CLI, or config directory exists on this Mac.
    var isInstalled: Bool {
        let fm = FileManager.default
        let home = fm.homeDirectoryForCurrentUser
        if fm.fileExists(atPath: configURL.path) { return true }

        switch self {
        case .patchbay:
            return Self.appExists("Patchbay.app")
                || Self.cliExists("patchbay")
                || fm.fileExists(atPath: home.appendingPathComponent(".config/patchbay").path)
                || fm.fileExists(atPath: home.appendingPathComponent("Library/Application Support/Patchbay").path)
        case .claudeCode:
            return Self.cliExists("claude")
                || fm.fileExists(atPath: home.appendingPathComponent(".claude").path)
        case .claudeDesktop:
            return Self.appExists("Claude.app")
                || fm.fileExists(atPath: configURL.deletingLastPathComponent().path)
        case .codex:
            return Self.cliExists("codex")
                || fm.fileExists(atPath: home.appendingPathComponent(".codex").path)
        case .cursor:
            return Self.appExists("Cursor.app")
                || fm.fileExists(atPath: home.appendingPathComponent(".cursor").path)
        case .vsCode:
            return Self.appExists("Visual Studio Code.app")
                || Self.cliExists("code")
                || fm.fileExists(atPath: configURL.deletingLastPathComponent().path)
        case .geminiCLI:
            return Self.cliExists("gemini")
                || fm.fileExists(atPath: home.appendingPathComponent(".gemini").path)
        case .openCode:
            return Self.cliExists("opencode")
                || fm.fileExists(atPath: configURL.deletingLastPathComponent().path)
        case .antigravity:
            return Self.cliExists("agy")
                || fm.fileExists(atPath: home.appendingPathComponent(".gemini/antigravity").path)
        }
    }

    /// Whether a `dottie` server entry is already present in this target's config file.
    var isConfigured: Bool {
        guard let data = try? Data(contentsOf: configURL) else { return false }
        switch self {
        case .patchbay:
            let text = String(data: data, encoding: .utf8) ?? ""
            return Self.tomlHasSection(text, header: "[servers.dottie]")
        case .codex:
            let text = String(data: data, encoding: .utf8) ?? ""
            return Self.tomlHasSection(text, header: "[mcp_servers.dottie]")
        case .vsCode:
            guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
                  let servers = root["servers"] as? [String: Any] else { return false }
            return servers["dottie"] != nil
        case .openCode:
            guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
                  let mcp = root["mcp"] as? [String: Any] else { return false }
            return mcp["dottie"] != nil
        case .claudeCode, .claudeDesktop, .cursor, .geminiCLI, .antigravity:
            guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
                  let servers = root["mcpServers"] as? [String: Any] else { return false }
            return servers["dottie"] != nil
        }
    }

    /// Registers `dottie-mcp` at `binaryPath` into this client's config file.
    func install(binaryPath: String) throws -> String {
        let fm = FileManager.default
        let url = configURL
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)

        switch self {
        case .patchbay:
            try Self.upsertTomlSection(
                at: url,
                header: "[servers.dottie]",
                body: "command = \(Self.tomlString(binaryPath))"
            )
            return "Added to Patchbay (\(url.lastPathComponent)). Press ⌘R in Patchbay to reload."

        case .codex:
            try Self.upsertTomlSection(
                at: url,
                header: "[mcp_servers.dottie]",
                body: "command = \(Self.tomlString(binaryPath))"
            )
            return "Added to Codex (~/.codex/config.toml)."

        case .vsCode:
            try Self.upsertJsonServer(
                at: url,
                containerKey: "servers",
                entry: ["type": "stdio", "command": binaryPath]
            )
            return "Added to VS Code."

        case .openCode:
            try Self.upsertJsonServer(
                at: url,
                containerKey: "mcp",
                entry: ["type": "local", "command": [binaryPath], "enabled": true]
            )
            return "Added to opencode."

        case .claudeCode:
            try Self.upsertJsonServer(
                at: url,
                containerKey: "mcpServers",
                entry: ["type": "stdio", "command": binaryPath, "args": []]
            )
            return "Added to Claude Code (~/.claude.json)."

        case .claudeDesktop, .cursor, .geminiCLI, .antigravity:
            try Self.upsertJsonServer(
                at: url,
                containerKey: "mcpServers",
                entry: ["command": binaryPath]
            )
            return "Added to \(name)."
        }
    }

    // MARK: - Helpers

    private static func appExists(_ appName: String) -> Bool {
        let fm = FileManager.default
        let userApps = fm.homeDirectoryForCurrentUser.appendingPathComponent("Applications/\(appName)").path
        return fm.fileExists(atPath: "/Applications/\(appName)") || fm.fileExists(atPath: userApps)
    }

    private static func cliExists(_ name: String) -> Bool {
        let fm = FileManager.default
        let home = fm.homeDirectoryForCurrentUser.path
        let dirs = [
            "/opt/homebrew/bin",
            "/usr/local/bin",
            "\(home)/.local/bin",
            "\(home)/.cargo/bin",
            "\(home)/.bun/bin",
            "\(home)/.npm-global/bin",
        ]
        return dirs.contains { fm.isExecutableFile(atPath: "\($0)/\(name)") }
    }

    private static func tomlHasSection(_ text: String, header: String) -> Bool {
        text.split(separator: "\n", omittingEmptySubsequences: false).contains {
            $0.trimmingCharacters(in: .whitespaces) == header
        }
    }

    private static func tomlString(_ value: String) -> String {
        let escaped = value
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        return "\"\(escaped)\""
    }

    private static func upsertTomlSection(at url: URL, header: String, body: String) throws {
        let existing = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
        var lines = existing.isEmpty ? [] : existing.components(separatedBy: "\n")

        if let startIndex = lines.firstIndex(where: { $0.trimmingCharacters(in: .whitespaces) == header }) {
            var endIndex = startIndex + 1
            while endIndex < lines.count {
                let trimmed = lines[endIndex].trimmingCharacters(in: .whitespaces)
                if trimmed.hasPrefix("[") && trimmed.hasSuffix("]") { break }
                endIndex += 1
            }
            lines.replaceSubrange(startIndex..<endIndex, with: [header, body, ""])
        } else {
            if !lines.isEmpty, !(lines.last?.trimmingCharacters(in: .whitespaces).isEmpty ?? true) {
                lines.append("")
            }
            lines.append(header)
            lines.append(body)
        }

        let updated = lines.joined(separator: "\n").trimmingCharacters(in: .newlines) + "\n"
        try updated.write(to: url, atomically: true, encoding: .utf8)
    }

    private static func upsertJsonServer(at url: URL, containerKey: String, entry: [String: Any]) throws {
        var root: [String: Any] = [:]
        if let data = try? Data(contentsOf: url), !data.isEmpty {
            guard let parsed = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                throw NSError(
                    domain: "DottieMCPInstaller",
                    code: 1,
                    userInfo: [NSLocalizedDescriptionKey: "\(url.lastPathComponent) is not a JSON object."]
                )
            }
            root = parsed
        }
        var servers = (root[containerKey] as? [String: Any]) ?? [:]
        servers["dottie"] = entry
        root[containerKey] = servers

        let encoded = try JSONSerialization.data(
            withJSONObject: root,
            options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        )
        var out = encoded
        out.append(0x0A)
        try out.write(to: url, options: .atomic)
    }
}
