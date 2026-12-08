import SwiftUI
import AppKit
import DottieKit
import TypecaseAgentKit

/// Interactive Welcome & Setup guide shown on first launch (and re-openable via Help ▸ Welcome & Setup…).
/// Walks through canvas feel, `dottie` CLI installation, MCP server & skills setup, and coding agent confirmation.
struct OnboardingView: View {
    @ObservedObject var agentHost: AgentHost
    var onFinish: () -> Void

    enum Step: Int, CaseIterable, Identifiable {
        case canvas, cli, mcp, agents
        var id: Int { rawValue }
        var title: String {
            switch self {
            case .canvas: "Canvas Feel"
            case .cli: "Command Line"
            case .mcp: "MCP & Skills"
            case .agents: "Coding Agents"
            }
        }
        var subtitle: String {
            switch self {
            case .canvas: "Appearance & grid"
            case .cli: "dottie CLI tool"
            case .mcp: "Server & skills"
            case .agents: "Confirm harnesses"
            }
        }
        var symbol: String {
            switch self {
            case .canvas: "paintbrush.pointed"
            case .cli: "terminal"
            case .mcp: "point.3.connected.trianglepath.dotted"
            case .agents: "sparkles"
            }
        }
    }

    @State private var step: Step = .canvas
    @State private var cliRefresh = 0
    @State private var cliMessage: String?
    @State private var mcpRefresh = 0
    @State private var mcpStatus: (ok: Bool, text: String)?
    @State private var showAllClients = false
    @State private var skillRunning = false
    @State private var skillStatus: (ok: Bool, text: String)?
    @State private var copiedKey: String?

    @AppStorage(Pref.appearance) private var appearance = AppearanceMode.system.rawValue
    @AppStorage(Pref.gridStyle) private var gridStyleRaw = CanvasGridStyle.dots.rawValue
    @AppStorage(Pref.paperGrain) private var paperGrain = false
    @AppStorage(Pref.showGrid) private var showGrid = true

    private var cliInstalledPath: String? {
        let _ = cliRefresh
        return CommandLineSettings.homebrewLink?.path ?? CommandLineSettings.installedLink?.path
    }

    private var mcpBinaryPath: String { MCPSettings.resolvedBinaryPath }
    private var mcpBinaryExists: Bool { FileManager.default.isExecutableFile(atPath: mcpBinaryPath) }

    private func isStepReady(_ s: Step) -> Bool {
        switch s {
        case .canvas: true
        case .cli: cliInstalledPath != nil
        case .mcp: mcpBinaryExists && LiveServer.shared.isListening
        case .agents: !agentHost.availableHarnesses.isEmpty
        }
    }

    var body: some View {
        HStack(spacing: 0) {
            sidebar
            Divider()
            VStack(spacing: 0) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        stepContent
                    }
                    .padding(24)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                Divider()
                footer
            }
        }
        .frame(width: 660, height: 480)
        .onAppear {
            agentHost.ensureReady()
        }
    }

    // MARK: - Left Step Rail

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Image(nsImage: NSApp.applicationIconImage)
                        .resizable()
                        .frame(width: 28, height: 28)
                    Text("Welcome to Dottie")
                        .font(.headline)
                }
                Text("Quick setup for canvas, CLI, MCP, and agents.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 6)

            VStack(spacing: 4) {
                ForEach(Step.allCases) { item in
                    let selected = step == item
                    let ready = isStepReady(item)
                    Button {
                        withAnimation(.spring(duration: 0.22, bounce: 0.08)) { step = item }
                    } label: {
                        HStack(spacing: 9) {
                            Image(systemName: item.symbol)
                                .font(.system(size: 12.5, weight: .semibold))
                                .foregroundStyle(selected ? Color.accentColor : .secondary)
                                .frame(width: 18)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(item.title)
                                    .font(.callout.weight(selected ? .semibold : .regular))
                                    .foregroundStyle(selected ? .primary : .secondary)
                                Text(item.subtitle)
                                    .font(.caption2)
                                    .foregroundStyle(.tertiary)
                            }
                            Spacer(minLength: 4)
                            if ready && item != .canvas {
                                Image(systemName: "checkmark.circle.fill")
                                    .font(.caption)
                                    .foregroundStyle(.green)
                            }
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 8)
                        .background(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(selected ? Color.accentColor.opacity(0.14) : .clear)
                        )
                        .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    }
                    .buttonStyle(TactilePressButtonStyle())
                }
            }

            Spacer()

            Text("Re-open anytime from\nHelp ▸ Welcome & Setup…")
                .font(.caption2)
                .foregroundStyle(.tertiary)
                .padding(.horizontal, 6)
        }
        .padding(16)
        .frame(width: 196)
        .background(.regularMaterial)
    }

    // MARK: - Step Content

    @ViewBuilder
    private var stepContent: some View {
        switch step {
        case .canvas: canvasStep
        case .cli: cliStep
        case .mcp: mcpStep
        case .agents: agentsStep
        }
    }

    private var canvasStep: some View {
        VStack(alignment: .leading, spacing: 16) {
            stepHeader(
                title: "Make the canvas yours",
                detail: "Pick your default appearance and spatial grid. You can change these anytime from the bottom-right guides popover."
            )

            // Live miniature canvas preview
            OnboardingGridPreview(
                gridStyle: CanvasGridStyle(rawValue: gridStyleRaw) ?? .dots,
                showGrid: showGrid,
                paperGrain: paperGrain
            )
            .frame(height: 112)

            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("Appearance")
                        .font(.callout.weight(.medium))
                        .frame(width: 96, alignment: .leading)
                    Picker("Appearance", selection: $appearance) {
                        ForEach(AppearanceMode.allCases) { Text($0.label).tag($0.rawValue) }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .onChange(of: appearance) { _, v in
                        (AppearanceMode(rawValue: v) ?? .system).apply()
                    }
                }

                HStack {
                    Text("Grid style")
                        .font(.callout.weight(.medium))
                        .frame(width: 96, alignment: .leading)
                    Picker("Grid style", selection: $gridStyleRaw) {
                        ForEach(CanvasGridStyle.allCases) { Text($0.label).tag($0.rawValue) }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .onChange(of: gridStyleRaw) { _, _ in showGrid = true }
                }

                Toggle("Subtle paper grain texture", isOn: $paperGrain)
                    .padding(.leading, 104)
            }
        }
    }

    private var cliStep: some View {
        let binary = CommandLineSettings.binaryURL
        let brew = CommandLineSettings.homebrewLink
        let link = CommandLineSettings.installedLink
        let _ = cliRefresh

        return VStack(alignment: .leading, spacing: 16) {
            stepHeader(
                title: "Install the dottie CLI",
                detail: "Render .dottie drawings to PNG, SVG, PDF, GIF, MP4, or standalone HTML straight from your terminal and CI."
            )

            statusCard {
                HStack(spacing: 10) {
                    Image(systemName: cliInstalledPath != nil ? "checkmark.circle.fill" : "terminal")
                        .font(.title3)
                        .foregroundStyle(cliInstalledPath != nil ? .green : .secondary)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(cliInstalledPath != nil ? "dottie CLI is installed" : "dottie CLI not on PATH yet")
                            .font(.callout.weight(.semibold))
                        if let installed = cliInstalledPath {
                            Text(installed + (brew != nil ? " (via Homebrew)" : ""))
                                .font(.caption.monospaced())
                                .foregroundStyle(.secondary)
                        } else if binary == nil {
                            Text("Bundled CLI binary not found in this build.")
                                .font(.caption)
                                .foregroundStyle(.orange)
                        } else {
                            Text("Creates a symlink pointing to Dottie.app so updates carry over.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    Spacer()
                }
            }

            if brew == nil {
                HStack(spacing: 8) {
                    Button {
                        cliMessage = CommandLineSettings.installBinary(binary, into: CommandLineSettings.candidateDirectories[0], admin: true)
                        cliRefresh += 1
                    } label: {
                        Label("Install in /usr/local/bin…", systemImage: "arrow.down.circle")
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(binary == nil)

                    Button {
                        cliMessage = CommandLineSettings.installBinary(binary, into: CommandLineSettings.candidateDirectories[1], admin: false)
                        cliRefresh += 1
                    } label: {
                        Text("Install in ~/.local/bin")
                    }
                    .buttonStyle(.bordered)
                    .disabled(binary == nil)
                }

                if let cliMessage {
                    Text(cliMessage)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            if link != nil || brew != nil || binary != nil {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Example")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .textCase(.uppercase)
                    copyableBlock(key: "cli-example", text: "dottie render diagram.dottie -o diagram.svg")
                }
            }
        }
    }

    private var mcpStep: some View {
        let _ = mcpRefresh
        let skillCmd = MCPSettings.skillInstallCommand
        let patchbayInstalled = MCPClientTarget.patchbay.isInstalled
        let patchbayConfigured = MCPClientTarget.patchbay.isConfigured
        let agentTargets = MCPClientTarget.allCases.filter { !$0.isGateway }
        let detectedAgents = agentTargets.filter(\.isInstalled)
        let otherAgents = agentTargets.filter { !$0.isInstalled }
        let unconfiguredDetected = detectedAgents.filter { !$0.isConfigured }

        return VStack(alignment: .leading, spacing: 14) {
            stepHeader(
                title: "Connect MCP Server & Agent Skills",
                detail: "Register dottie-mcp so your coding agents can inspect and edit your open Dottie canvas live with undo support."
            )

            // Live server & binary health
            statusCard {
                HStack(spacing: 16) {
                    HStack(spacing: 6) {
                        Image(systemName: LiveServer.shared.isListening ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                            .foregroundStyle(LiveServer.shared.isListening ? .green : .orange)
                        Text(LiveServer.shared.isListening ? "Live socket ready" : "Live socket offline")
                            .font(.caption.weight(.medium))
                    }
                    HStack(spacing: 6) {
                        Image(systemName: mcpBinaryExists ? "checkmark.circle.fill" : "xmark.circle.fill")
                            .foregroundStyle(mcpBinaryExists ? .green : .red)
                        Text(mcpBinaryExists ? "dottie-mcp found" : "dottie-mcp missing")
                            .font(.caption.weight(.medium))
                    }
                    Spacer()
                    Button {
                        copyText(MCPSettings.jsonConfig(for: mcpBinaryPath), key: "mcp-json")
                    } label: {
                        Label(copiedKey == "mcp-json" ? "Copied JSON" : "Copy JSON", systemImage: copiedKey == "mcp-json" ? "checkmark" : "curlybraces")
                    }
                    .controlSize(.mini)
                    .buttonStyle(.bordered)
                }
            }

            // Patchbay gateway (highlighted when installed)
            if patchbayInstalled {
                HStack(spacing: 10) {
                    Image(systemName: MCPClientTarget.patchbay.symbol)
                        .font(.title3)
                        .foregroundStyle(Color.accentColor)
                        .frame(width: 24)
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text("Patchbay")
                                .font(.callout.weight(.semibold))
                            Text("Recommended")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(Color.accentColor)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 1)
                                .background(Color.accentColor.opacity(0.14), in: Capsule())
                        }
                        Text("Add once to Patchbay to share Dottie with all your connected tools.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 8)
                    Button {
                        installMCPTarget(.patchbay)
                    } label: {
                        Label(patchbayConfigured ? "Update" : "Add to Patchbay", systemImage: patchbayConfigured ? "checkmark.circle.fill" : "plus.circle.fill")
                    }
                    .controlSize(.small)
                    .buttonStyle(.borderedProminent)
                    .disabled(!mcpBinaryExists)
                }
                .padding(12)
                .background(Color.accentColor.opacity(0.08), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(Color.accentColor.opacity(0.28), lineWidth: 1)
                )
            }

            // Detected coding agents
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text(patchbayInstalled ? "Or add directly to individual agents" : "Add to your coding agents")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .textCase(.uppercase)
                    Spacer()
                    if !unconfiguredDetected.isEmpty {
                        Button("Add to All Detected (\(unconfiguredDetected.count))") {
                            installAllMCPTargets(unconfiguredDetected)
                        }
                        .controlSize(.mini)
                        .buttonStyle(.bordered)
                        .disabled(!mcpBinaryExists)
                    }
                }

                if detectedAgents.isEmpty {
                    Text("No supported agent configs detected yet. Use Copy JSON above or expand all agents below.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    VStack(spacing: 5) {
                        ForEach(detectedAgents) { target in
                            mcpTargetRow(target)
                        }
                    }
                }

                if !otherAgents.isEmpty {
                    DisclosureGroup("Other agents (\(otherAgents.count))", isExpanded: $showAllClients) {
                        VStack(spacing: 5) {
                            ForEach(otherAgents) { target in
                                mcpTargetRow(target)
                            }
                        }
                        .padding(.top, 4)
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }

                if let mcpStatus {
                    Label(mcpStatus.text, systemImage: mcpStatus.ok ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(mcpStatus.ok ? .green : .orange)
                }
            }

            // Agent Skills
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("Agent Skills")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .textCase(.uppercase)
                    Spacer()
                    Button {
                        runShellSetup(skillCmd)
                    } label: {
                        if skillRunning {
                            ProgressView().controlSize(.mini)
                        } else {
                            Label("Install Skills", systemImage: "arrow.down.circle")
                        }
                    }
                    .controlSize(.small)
                    .buttonStyle(.bordered)
                    .disabled(skillRunning)
                }
                copyableBlock(key: "skill-cmd", text: skillCmd)
                if let skillStatus {
                    Label(skillStatus.text, systemImage: skillStatus.ok ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(skillStatus.ok ? .green : .orange)
                }
            }
        }
    }

    private func mcpTargetRow(_ target: MCPClientTarget) -> some View {
        let configured = target.isConfigured
        return HStack(spacing: 8) {
            Image(systemName: target.symbol)
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(width: 16)
            VStack(alignment: .leading, spacing: 1) {
                Text(target.name)
                    .font(.callout.weight(.medium))
                Text(target.subtitle)
                    .font(.caption2.monospaced())
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            if configured {
                Label("Added", systemImage: "checkmark.circle.fill")
                    .font(.caption)
                    .foregroundStyle(.green)
            }
            Button(configured ? "Update" : "Add") {
                installMCPTarget(target)
            }
            .controlSize(.mini)
            .buttonStyle(.bordered)
            .disabled(!mcpBinaryExists)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(Color.primary.opacity(0.03), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.07), lineWidth: 0.5)
        )
    }

    private func installMCPTarget(_ target: MCPClientTarget) {
        do {
            let msg = try target.install(binaryPath: mcpBinaryPath)
            mcpStatus = (true, msg)
        } catch {
            mcpStatus = (false, "Could not update \(target.name): \(error.localizedDescription)")
        }
        mcpRefresh += 1
    }

    private func installAllMCPTargets(_ targets: [MCPClientTarget]) {
        var added: [String] = []
        var failed: [String] = []
        for t in targets {
            do {
                _ = try t.install(binaryPath: mcpBinaryPath)
                added.append(t.name)
            } catch {
                failed.append(t.name)
            }
        }
        if failed.isEmpty {
            mcpStatus = (true, "Added dottie MCP to \(added.joined(separator: ", ")).")
        } else {
            mcpStatus = (false, "Added \(added.count), failed: \(failed.joined(separator: ", ")).")
        }
        mcpRefresh += 1
    }

    private var agentsStep: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .top) {
                stepHeader(
                    title: "Confirm your coding agents",
                    detail: "Dottie's built-in Agent panel (⌥⌘A) pre-wires the dottie MCP server automatically. Pick your default agent below."
                )
                Button {
                    agentHost.ensureReady()
                } label: {
                    Label("Refresh", systemImage: "arrow.clockwise")
                }
                .controlSize(.small)
                .buttonStyle(.bordered)
            }

            if agentHost.helperMissing {
                statusCard {
                    HStack(spacing: 10) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                        Text("Agent host helper is not bundled in this build. You can still use external MCP clients from the previous step.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            } else if agentHost.harnesses.isEmpty {
                statusCard {
                    HStack(spacing: 10) {
                        ProgressView().controlSize(.small)
                        Text("Scanning for installed coding agents…")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                }
            } else {
                VStack(spacing: 8) {
                    ForEach(agentHost.harnesses) { harness in
                        let isSelected = agentHost.selectedHarnessID == harness.id
                        Button {
                            if harness.available {
                                agentHost.selectedHarnessID = harness.id
                            }
                        } label: {
                            HStack(spacing: 10) {
                                Image(systemName: harness.available ? (isSelected ? "checkmark.circle.fill" : "circle") : "minus.circle")
                                    .foregroundStyle(harness.available ? (isSelected ? Color.accentColor : Color.secondary) : Color.secondary.opacity(0.45))
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(harness.label)
                                        .font(.callout.weight(isSelected ? .semibold : .medium))
                                        .foregroundStyle(harness.available ? .primary : .secondary)
                                    Text(harness.available ? "Detected and ready" : "Not found on PATH")
                                        .font(.caption2)
                                        .foregroundStyle(harness.available ? .green : .secondary)
                                }
                                Spacer()
                                if isSelected && harness.available {
                                    Text("Default")
                                        .font(.caption2.weight(.semibold))
                                        .foregroundStyle(Color.accentColor)
                                        .padding(.horizontal, 7)
                                        .padding(.vertical, 2)
                                        .background(Color.accentColor.opacity(0.14), in: Capsule())
                                }
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 9)
                            .background(
                                RoundedRectangle(cornerRadius: 9, style: .continuous)
                                    .fill(isSelected ? Color.accentColor.opacity(0.10) : Color.primary.opacity(0.03))
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 9, style: .continuous)
                                    .strokeBorder(isSelected ? Color.accentColor.opacity(0.6) : Color.primary.opacity(0.08), lineWidth: isSelected ? 1.25 : 0.75)
                            )
                            .contentShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                        }
                        .buttonStyle(.plain)
                        .disabled(!harness.available)
                    }
                }
            }
        }
    }

    // MARK: - Footer

    private var footer: some View {
        HStack {
            if step.rawValue > 0 {
                Button("Back") {
                    if let prev = Step(rawValue: step.rawValue - 1) {
                        withAnimation(.spring(duration: 0.22, bounce: 0.08)) { step = prev }
                    }
                }
                .keyboardShortcut(.leftArrow, modifiers: .command)
            } else {
                Button("Skip Setup") { onFinish() }
                    .foregroundStyle(.secondary)
            }

            Spacer()

            if step == .agents {
                Button("Start Sketching") { onFinish() }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.return, modifiers: [])
            } else {
                Button("Continue") {
                    if let next = Step(rawValue: step.rawValue + 1) {
                        withAnimation(.spring(duration: 0.22, bounce: 0.08)) { step = next }
                    }
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.return, modifiers: [])
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
    }

    // MARK: - Helpers

    private func stepHeader(title: String, detail: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.title3.weight(.semibold))
            Text(detail)
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func statusCard<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        content()
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5)
            )
    }

    private func copyableBlock(key: String, text: String) -> some View {
        HStack(spacing: 8) {
            Text(text)
                .font(.caption.monospaced())
                .textSelection(.enabled)
                .lineLimit(2)
                .truncationMode(.middle)
            Spacer(minLength: 4)
            Button {
                copyText(text, key: key)
            } label: {
                Image(systemName: copiedKey == key ? "checkmark" : "doc.on.doc")
                    .font(.caption)
                    .foregroundStyle(copiedKey == key ? .green : .secondary)
            }
            .buttonStyle(.plain)
            .help("Copy command")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(.quaternary.opacity(0.6), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
    }

    private func copyText(_ text: String, key: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        copiedKey = key
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
            if copiedKey == key { copiedKey = nil }
        }
    }

    private func runShellSetup(_ command: String) {
        skillRunning = true
        skillStatus = nil

        Task.detached(priority: .userInitiated) {
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: "/bin/zsh")
            proc.arguments = ["-lc", command]
            let pipe = Pipe()
            proc.standardOutput = pipe
            proc.standardError = pipe
            var env = ProcessInfo.processInfo.environment
            let extra = "/opt/homebrew/bin:/usr/local/bin:\(NSHomeDirectory())/.local/bin"
            env["PATH"] = extra + ":" + (env["PATH"] ?? "/usr/bin:/bin")
            proc.environment = env

            let outcome: (Bool, String)
            do {
                try proc.run()
                proc.waitUntilExit()
                let data = pipe.fileHandleForReading.readDataToEndOfFile()
                let out = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                if proc.terminationStatus == 0 {
                    outcome = (true, "Installed Dottie agent skills.")
                } else {
                    let firstLine = out.split(separator: "\n").last.map(String.init) ?? "Command exited with status \(proc.terminationStatus)."
                    outcome = (false, firstLine)
                }
            } catch {
                outcome = (false, error.localizedDescription)
            }

            await MainActor.run {
                skillRunning = false
                skillStatus = outcome
            }
        }
    }
}

/// Live miniature canvas preview for the first onboarding step.
private struct OnboardingGridPreview: View {
    var gridStyle: CanvasGridStyle
    var showGrid: Bool
    var paperGrain: Bool
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Canvas { ctx, size in
            let bg = colorScheme == .dark ? Color(white: 0.13) : Color(white: 0.98)
            ctx.fill(Path(roundedRect: CGRect(origin: .zero, size: size), cornerRadius: 10), with: .color(bg))

            let ink: Color = colorScheme == .dark ? .white : .black
            if showGrid {
                let step: CGFloat = 18
                switch gridStyle {
                case .dots:
                    var y = step
                    while y < size.height {
                        var x = step
                        while x < size.width {
                            ctx.fill(Path(ellipseIn: CGRect(x: x - 0.9, y: y - 0.9, width: 1.8, height: 1.8)),
                                     with: .color(ink.opacity(0.16)))
                            x += step
                        }
                        y += step
                    }
                case .graph:
                    var p = Path()
                    var x = step
                    while x < size.width { p.move(to: CGPoint(x: x, y: 0)); p.addLine(to: CGPoint(x: x, y: size.height)); x += step }
                    var y = step
                    while y < size.height { p.move(to: CGPoint(x: 0, y: y)); p.addLine(to: CGPoint(x: size.width, y: y)); y += step }
                    ctx.stroke(p, with: .color(ink.opacity(0.09)), lineWidth: 0.75)
                case .isometric:
                    var p = Path()
                    let slope: CGFloat = tan(.pi / 6)
                    var c: CGFloat = -size.height
                    while c < size.height + size.width * slope {
                        p.move(to: CGPoint(x: 0, y: c)); p.addLine(to: CGPoint(x: size.width, y: size.width * slope + c))
                        p.move(to: CGPoint(x: 0, y: c)); p.addLine(to: CGPoint(x: size.width, y: -size.width * slope + c))
                        c += 22
                    }
                    ctx.stroke(p, with: .color(ink.opacity(0.10)), lineWidth: 0.75)
                case .blueprint:
                    let major: CGFloat = 36
                    var p = Path()
                    var y = major
                    while y < size.height {
                        var x = major
                        while x < size.width {
                            p.move(to: CGPoint(x: x - 4, y: y)); p.addLine(to: CGPoint(x: x + 4, y: y))
                            p.move(to: CGPoint(x: x, y: y - 4)); p.addLine(to: CGPoint(x: x, y: y + 4))
                            x += major
                        }
                        y += major
                    }
                    ctx.stroke(p, with: .color(ink.opacity(0.24)), lineWidth: 0.9)
                }
            }

            // Sketchy sample boxes + connector
            let box1 = CGRect(x: size.width * 0.20 - 44, y: size.height / 2 - 20, width: 88, height: 40)
            let box2 = CGRect(x: size.width * 0.56 - 46, y: size.height / 2 - 20, width: 92, height: 40)
            let pill = Path(roundedRect: box1, cornerRadius: 8)
            ctx.fill(pill, with: .color(Color.accentColor.opacity(0.18)))
            ctx.stroke(pill, with: .color(Color.accentColor.opacity(0.85)), lineWidth: 1.6)

            let pill2 = Path(roundedRect: box2, cornerRadius: 8)
            ctx.fill(pill2, with: .color(Color.green.opacity(0.16)))
            ctx.stroke(pill2, with: .color(ink.opacity(0.70)), lineWidth: 1.5)

            var arrow = Path()
            arrow.move(to: CGPoint(x: box1.maxX + 4, y: size.height / 2))
            arrow.addLine(to: CGPoint(x: box2.minX - 4, y: size.height / 2))
            ctx.stroke(arrow, with: .color(ink.opacity(0.75)), lineWidth: 1.5)
        }
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.10), lineWidth: 0.75)
        )
    }
}
