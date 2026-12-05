import SwiftUI
import DottieKit

/// In-app Agent chat panel inside Dottie's Design mode drawer.
/// Drives the user's installed coding agent harness (Claude Code, Pi, oh-my-pi, OpenCode, etc.)
/// via `AgentHost` (`typecase-agent-host`) with Dottie's bundled `dottie-mcp` server attached.
struct DesignAgentPanel: View {
    @ObservedObject var document: DrawingDocument
    @ObservedObject var design: DesignModeState
    @ObservedObject var agentHost: AgentHost
    var fileURL: URL?
    var selectedSummary: String?

    @State private var draft = ""
    @State private var expandedToolIDs: Set<String> = []
    @State private var expandedThoughtIDs: Set<UUID> = []
    @FocusState private var composerFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
            harnessToolbar
            Divider()
            transcriptArea
            Divider()
            composerArea
        }
        .onAppear {
            agentHost.ensureReady()
        }
    }

    // MARK: - Top Harness Toolbar

    @ViewBuilder
    private var harnessToolbar: some View {
        HStack(spacing: 6) {
            Menu {
                if agentHost.availableHarnesses.isEmpty {
                    Text("No harnesses found on PATH")
                } else {
                    ForEach(agentHost.availableHarnesses) { h in
                        Button {
                            agentHost.selectedHarnessID = h.id
                        } label: {
                            HStack {
                                Text(h.label)
                                if h.id == agentHost.selectedHarness?.id {
                                    Image(systemName: "checkmark")
                                }
                            }
                        }
                    }
                }
                let unavailable = agentHost.harnesses.filter { !$0.available }
                if !unavailable.isEmpty {
                    Divider()
                    Section("Not installed") {
                        ForEach(unavailable) { h in
                            Text(h.label)
                        }
                    }
                }
            } label: {
                HStack(spacing: 5) {
                    Circle()
                        .fill(agentHost.isSessionStarted ? Color.green : Color.secondary.opacity(0.45))
                        .frame(width: 6, height: 6)
                    Text(agentHost.selectedHarness?.label ?? "No Agent")
                        .font(.caption.weight(.medium))
                        .lineLimit(1)
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.system(size: 8.5, weight: .semibold))
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 7)
                .padding(.vertical, 4)
                .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .help("Choose installed coding agent harness")

            if let folder = agentHost.readsFolder {
                HStack(spacing: 3) {
                    Image(systemName: "folder")
                        .font(.system(size: 9.5))
                    Text(folder.lastPathComponent)
                        .font(.caption2)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Button {
                        agentHost.readsFolder = nil
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 8, weight: .bold))
                    }
                    .buttonStyle(.plain)
                    .help("Remove read-only folder access")
                }
                .foregroundStyle(.secondary)
                .padding(.horizontal, 6)
                .padding(.vertical, 3)
                .background(Color.primary.opacity(0.055), in: Capsule())
                .help("Read-only folder: \(folder.path)")
            } else {
                Button {
                    agentHost.pickReadsFolder()
                } label: {
                    Image(systemName: "folder.badge.plus")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help("Grant read-only access to a project folder")
            }

            Spacer(minLength: 4)

            Button {
                agentHost.resetSession()
            } label: {
                Image(systemName: "arrow.counterclockwise")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .disabled(agentHost.messages.isEmpty && !agentHost.isSessionStarted)
            .help("Start a fresh agent session")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
    }

    // MARK: - Transcript

    @ViewBuilder
    private var transcriptArea: some View {
        if agentHost.helperMissing {
            VStack(spacing: 8) {
                Spacer()
                Image(systemName: "wrench.and.screwdriver")
                    .font(.title2)
                    .foregroundStyle(.tertiary)
                Text("Agent host helper not bundled")
                    .font(.callout.weight(.medium))
                    .foregroundStyle(.secondary)
                Text("Build `typecase-agent-host` (`just agent-host`) and rebuild Dottie.app to run your installed agent harnesses here.")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 18)
                Spacer()
            }
            .frame(maxWidth: .infinity)
        } else if agentHost.availableHarnesses.isEmpty {
            VStack(spacing: 8) {
                Spacer()
                Image(systemName: "terminal")
                    .font(.title2)
                    .foregroundStyle(.tertiary)
                Text("No coding agent found")
                    .font(.callout.weight(.medium))
                    .foregroundStyle(.secondary)
                Text("Install Claude Code, Pi, oh-my-pi, or OpenCode on your PATH, then retry.")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 18)
                Button("Retry Discovery") {
                    agentHost.ensureReady()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .padding(.top, 2)
                Spacer()
            }
            .frame(maxWidth: .infinity)
        } else if agentHost.messages.isEmpty {
            emptyWelcomeView
        } else {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 10) {
                        ForEach(agentHost.messages) { msg in
                            messageRow(msg)
                        }
                        Color.clear
                            .frame(height: 1)
                            .id("agent-transcript-bottom")
                    }
                    .padding(10)
                }
                .onChange(of: agentHost.messages.count) { _, _ in
                    withAnimation(.easeOut(duration: 0.15)) {
                        proxy.scrollTo("agent-transcript-bottom", anchor: .bottom)
                    }
                }
                .onChange(of: agentHost.messages.last?.text.count ?? 0) { _, _ in
                    proxy.scrollTo("agent-transcript-bottom", anchor: .bottom)
                }
                .onChange(of: agentHost.messages.last?.tools.count ?? 0) { _, _ in
                    proxy.scrollTo("agent-transcript-bottom", anchor: .bottom)
                }
            }
        }
    }

    @ViewBuilder
    private var emptyWelcomeView: some View {
        VStack(spacing: 10) {
            Spacer()
            Image(systemName: "sparkles")
                .font(.title2)
                .foregroundStyle(Color.accentColor.opacity(0.8))
            Text("Chat with \(agentHost.selectedHarness?.label ?? "Agent")")
                .font(.callout.weight(.semibold))
            Text("Dottie MCP is pre-wired to this drawing. Ask to draft an architecture, drill into a component, or review your layout.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 16)

            VStack(spacing: 6) {
                starterChip("Review this diagram for gaps or bottlenecks")
                if !design.activePrompts.isEmpty {
                    starterChip("Check list_comments and address all open comments")
                } else {
                    starterChip("Suggest which components should drill down into sub-pages")
                }
                starterChip("Clean up the layout and align spacing")
            }
            .padding(.top, 4)
            .padding(.horizontal, 14)

            Spacer()
        }
        .frame(maxWidth: .infinity)
    }

    @ViewBuilder
    private func starterChip(_ prompt: String) -> some View {
        Button {
            sendPrompt(prompt)
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "arrow.up.right")
                    .font(.caption2)
                    .foregroundStyle(Color.accentColor)
                Text(prompt)
                    .font(.caption)
                    .foregroundStyle(.primary)
                    .multilineTextAlignment(.leading)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.07), lineWidth: 0.5)
            )
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private func messageRow(_ msg: AgentChatMessage) -> some View {
        switch msg.role {
        case .user:
            HStack {
                Spacer(minLength: 24)
                Text(msg.text)
                    .font(.callout)
                    .textSelection(.enabled)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .background(Color.accentColor.opacity(0.14), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(Color.accentColor.opacity(0.24), lineWidth: 0.5)
                    )
            }

        case .assistant:
            let isStreamingThis = agentHost.isAnswering && msg.id == agentHost.messages.last?.id
            VStack(alignment: .leading, spacing: 6) {
                if !msg.thought.isEmpty {
                    let expanded = expandedThoughtIDs.contains(msg.id)
                    Button {
                        withAnimation(.easeOut(duration: 0.14)) {
                            if expanded { expandedThoughtIDs.remove(msg.id) } else { expandedThoughtIDs.insert(msg.id) }
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: expanded ? "chevron.down" : "chevron.right")
                                .font(.system(size: 8.5, weight: .semibold))
                            Text("Thinking")
                                .font(.caption2.weight(.medium))
                        }
                        .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)

                    if expanded {
                        Text(msg.thought)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                            .padding(7)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                    }
                }

                if !msg.tools.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(msg.tools) { tool in
                            toolPill(tool)
                        }
                    }
                }

                if !msg.text.isEmpty {
                    MarkdownMessageView(markdown: msg.text)
                } else if isStreamingThis && msg.tools.isEmpty {
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.mini)
                        Text("Thinking…")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 2)
                }

                if !msg.text.isEmpty && !isStreamingThis {
                    HStack(spacing: 6) {
                        CopyMessageButton(text: msg.text)
                        Spacer()
                    }
                }
            }
            .padding(9)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.07), lineWidth: 0.5)
            )

        case .error:
            HStack(alignment: .top, spacing: 7) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .padding(.top, 1)
                Text(msg.text)
                    .font(.caption)
                    .foregroundStyle(.primary)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(9)
            .background(Color.orange.opacity(0.10), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(Color.orange.opacity(0.28), lineWidth: 0.75)
            )
        }
    }

    @ViewBuilder
    private func toolPill(_ tool: AgentChatMessage.ToolCall) -> some View {
        let expanded = expandedToolIDs.contains(tool.id)
        VStack(alignment: .leading, spacing: 4) {
            Button {
                guard !tool.input.isEmpty else { return }
                withAnimation(.easeOut(duration: 0.12)) {
                    if expanded { expandedToolIDs.remove(tool.id) } else { expandedToolIDs.insert(tool.id) }
                }
            } label: {
                HStack(spacing: 5) {
                    switch tool.state {
                    case .running:
                        ProgressView()
                            .controlSize(.mini)
                            .scaleEffect(0.75)
                            .frame(width: 11, height: 11)
                    case .done:
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 10))
                            .foregroundStyle(.green)
                    case .failed:
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 10))
                            .foregroundStyle(.red)
                    }
                    Text(tool.name)
                        .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    if !tool.input.isEmpty {
                        Image(systemName: expanded ? "chevron.down" : "chevron.right")
                            .font(.system(size: 8))
                            .foregroundStyle(.tertiary)
                    }
                }
                .padding(.horizontal, 7)
                .padding(.vertical, 3.5)
                .background(Color.primary.opacity(0.055), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            }
            .buttonStyle(.plain)

            if expanded && !tool.input.isEmpty {
                Text(tool.input)
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                    .lineLimit(8)
                    .padding(6)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
            }
        }
    }

    // MARK: - Composer

    @ViewBuilder
    private var composerArea: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 5) {
                Label(document.page.name, systemImage: "doc.plaintext")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                if let sel = selectedSummary, !sel.isEmpty {
                    Text("·")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                    Text(sel)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer()
                if let status = agentHost.statusText, !status.isEmpty {
                    Text(status)
                        .font(.caption2)
                        .foregroundStyle(.orange)
                        .lineLimit(1)
                }
            }

            ZStack(alignment: .topLeading) {
                if draft.isEmpty {
                    Text("Ask \(agentHost.selectedHarness?.label ?? "agent") about this diagram…")
                        .font(.callout)
                        .foregroundStyle(.tertiary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 6)
                        .allowsHitTesting(false)
                }
                TextEditor(text: $draft)
                    .font(.callout)
                    .scrollContentBackground(.hidden)
                    .focused($composerFocused)
                    .frame(minHeight: 44, maxHeight: 110)
                    .padding(2)
            }
            .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(composerFocused ? Color.accentColor.opacity(0.5) : Color.primary.opacity(0.09), lineWidth: 0.75)
            )

            HStack(spacing: 6) {
                Text("⌘↩ to send")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                Spacer()
                if agentHost.isAnswering {
                    Button {
                        agentHost.stopAnswering()
                    } label: {
                        Label("Stop", systemImage: "stop.fill")
                            .font(.caption.weight(.medium))
                    }
                    .buttonStyle(.bordered)
                    .tint(.red)
                    .controlSize(.small)
                } else {
                    Button {
                        sendDraft()
                    } label: {
                        Label("Send", systemImage: "arrow.up.circle.fill")
                            .font(.caption.weight(.medium))
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .keyboardShortcut(.return, modifiers: .command)
                    .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || agentHost.availableHarnesses.isEmpty)
                }
            }
        }
        .padding(10)
    }

    private func sendDraft() {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        draft = ""
        sendPrompt(text)
    }

    private func sendPrompt(_ prompt: String) {
        agentHost.send(prompt, fileURL: fileURL, currentPageName: document.page.name, selectedSummary: selectedSummary)
    }
}
