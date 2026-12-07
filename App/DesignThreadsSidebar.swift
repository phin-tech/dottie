import SwiftUI
import DottieKit
import TypecaseAgentKit

/// Tabs shared by the Edit mode Agent drawer (`agent`, `activity`) and Design mode drawer (`agent`, `threads`, `activity`).
enum AgentDrawerTab: String, CaseIterable {
    case agent = "Agent"
    case threads = "Threads"
    case activity = "Activity"
}

/// Right-side drawer in Edit mode matching the Design mode Agent/Activity drawer UX.
struct EditAgentSidebar: View {
    @ObservedObject var document: DrawingDocument
    @ObservedObject var design: DesignModeState
    @ObservedObject var agentHost: AgentHost
    var fileURL: URL?
    var selectedSummary: String?
    var selectedIDs: [UUID]
    var onSelectPage: (UUID) -> Void
    var onClose: () -> Void

    @State private var tab: AgentDrawerTab = .agent

    var body: some View {
        VStack(spacing: 0) {
            AgentDrawerHeader(
                tabs: [.agent, .activity],
                selection: $tab,
                agentHost: agentHost,
                questionCount: 0,
                closeHelp: "Hide Agent Drawer (⌥⌘A)",
                onClose: onClose
            )

            switch tab {
            case .agent:
                DesignAgentPanel(
                    document: document,
                    design: design,
                    agentHost: agentHost,
                    fileURL: fileURL,
                    selectedSummary: selectedSummary,
                    selectedIDs: selectedIDs,
                    mode: .edit
                )
            case .threads:
                EmptyView()
            case .activity:
                AgentActivityFeed(design: design, onSelectThread: { _ in }, onSelectPage: onSelectPage)
            }
        }
        .frame(width: tab == .agent ? 320 : 288)
        .clipped()
        .background(.bar)
    }
}

/// Right-side drawer in Design mode with three tabs:
/// - **Agent**: live chat with the user's installed coding agent harness (Claude Code, Pi, OpenCode, etc.).
/// - **Threads**: running list of all threads & agent questions across every page.
/// - **Activity**: live feed of agent canvas edits, replies, and questions with click-to-jump.
struct DesignThreadsSidebar: View {
    @ObservedObject var document: DrawingDocument
    @ObservedObject var design: DesignModeState
    @ObservedObject var agentHost: AgentHost
    var fileURL: URL?
    var selectedSummary: String?
    var selectedIDs: [UUID] = []
    var onSelectThread: (DesignThread) -> Void
    var onSelectPage: (UUID) -> Void

    enum Filter: String, CaseIterable {
        case all = "All"
        case prompts = "Prompts"
        case questions = "Questions"
        case resolved = "Resolved"
    }

    @State private var tab: AgentDrawerTab = .agent
    @State private var filter: Filter = .all

    private var filteredThreads: [DesignThread] {
        let base: [DesignThread]
        switch filter {
        case .all:
            base = design.threads
        case .prompts:
            base = design.activePrompts
        case .questions:
            base = design.agentQuestions
        case .resolved:
            base = design.threads.filter { $0.status == .resolved }
        }
        return base.sorted { $0.updatedAt > $1.updatedAt }
    }

    var body: some View {
        VStack(spacing: 0) {
            AgentDrawerHeader(
                tabs: AgentDrawerTab.allCases,
                selection: $tab,
                agentHost: agentHost,
                questionCount: design.agentQuestions.count,
                closeHelp: "Hide Drawer"
            ) {
                withAnimation(.snappy(duration: 0.18)) { design.showThreadsDrawer = false }
            }

            switch tab {
            case .agent:
                DesignAgentPanel(
                    document: document,
                    design: design,
                    agentHost: agentHost,
                    fileURL: fileURL,
                    selectedSummary: selectedSummary,
                    selectedIDs: selectedIDs,
                    mode: .design
                )
            case .threads:
                threadsContent
            case .activity:
                AgentActivityFeed(design: design, onSelectThread: onSelectThread, onSelectPage: onSelectPage)
            }
        }
        .frame(width: tab == .agent ? 320 : 288)
        .clipped()
        .background(.bar)
    }

    // MARK: - Threads Tab

    @ViewBuilder
    private var threadsContent: some View {
        HStack(spacing: 3) {
            ForEach(Filter.allCases, id: \.self) { f in
                let selected = filter == f
                Button {
                    withAnimation(.easeOut(duration: 0.14)) { filter = f }
                } label: {
                    Text(f.rawValue)
                        .font(.caption2.weight(selected ? .semibold : .medium))
                        .foregroundStyle(selected ? .white : .secondary)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 4)
                        .background(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(selected ? Color.accentColor : Color.clear)
                        )
                }
                .buttonStyle(.plain)
            }
        }
        .padding(3)
        .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .padding(.horizontal, 10)
        .padding(.bottom, 8)

        Divider()

        if filter == .all && !design.activePrompts.isEmpty {
            activePromptsSection
            Divider()
        }

        if filteredThreads.isEmpty {
            VStack(spacing: 8) {
                Spacer()
                Image(systemName: emptyIcon)
                    .font(.title2)
                    .foregroundStyle(.tertiary)
                Text(emptyTitle)
                    .font(.callout)
                    .fontWeight(.medium)
                    .foregroundStyle(.secondary)
                Text(emptySubtitle)
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 16)
                Spacer()
            }
            .frame(maxWidth: .infinity)
        } else {
            ScrollView {
                LazyVStack(spacing: 6) {
                    ForEach(filteredThreads) { thread in
                        if filter == .prompts {
                            activePromptRow(thread)
                        } else {
                            threadRow(thread)
                        }
                    }
                }
                .padding(8)
            }
        }
    }

    // MARK: - Active Agent Prompts Section

    @ViewBuilder
    private var activePromptsSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                if design.isSending || design.activePrompts.contains(where: { $0.status == .working }) {
                    ProgressView()
                        .controlSize(.mini)
                } else {
                    Image(systemName: "paperplane.fill")
                        .font(.caption2)
                        .foregroundStyle(Color.accentColor)
                }
                Text("Active Prompts (\(design.activePrompts.count))")
                    .font(.caption)
                    .fontWeight(.semibold)
                    .monospacedDigit()
                Spacer()
                let drafts = design.unsubmittedOpenThreads.count
                if drafts > 0 {
                    Button("Send All (\(drafts))") {
                        design.submitAll(fileURL: fileURL)
                    }
                    .font(.caption2.weight(.medium))
                    .buttonStyle(.borderedProminent)
                    .controlSize(.mini)
                }
            }

            ForEach(design.activePrompts.prefix(4)) { thread in
                activePromptRow(thread)
            }
        }
        .padding(8)
        .background(Color.accentColor.opacity(0.05))
    }

    @ViewBuilder
    private func activePromptRow(_ thread: DesignThread) -> some View {
        let isSending = design.sendingThreadIDs.contains(thread.id)
        let isDraft = thread.status == .open && thread.submittedAt == nil
        let isWorking = thread.status == .working
        let pageName = document.file.page(thread.pageID)?.name ?? "Page"
        let targetLabel = targetName(thread.resolvedTarget(in: document.file))
        let latestPrompt = thread.messages.last(where: { $0.author == .user })?.body ?? ""

        Button {
            onSelectThread(thread)
        } label: {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 5) {
                    if isSending {
                        ProgressView().controlSize(.mini)
                        Text("Sending…")
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundStyle(Color.accentColor)
                    } else if isWorking {
                        ProgressView().controlSize(.mini)
                        Text("Working")
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundStyle(Color.orange)
                    } else if isDraft {
                        Text("Draft")
                            .font(.system(size: 9.5, weight: .semibold))
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(Color.secondary.opacity(0.16), in: Capsule())
                            .foregroundStyle(.secondary)
                    } else {
                        Text("Waiting")
                            .font(.system(size: 9.5, weight: .semibold))
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(Color.accentColor.opacity(0.16), in: Capsule())
                            .foregroundStyle(Color.accentColor)
                    }

                    Text(targetLabel)
                        .font(.caption)
                        .fontWeight(.semibold)
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    if isDraft {
                        Button("Send") {
                            design.submitThread(thread.id, fileURL: fileURL)
                        }
                        .font(.caption2)
                        .buttonStyle(.bordered)
                        .controlSize(.mini)
                    } else {
                        Text(pageName)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                if !latestPrompt.isEmpty {
                    snippetText(latestPrompt)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .padding(7)
            .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .strokeBorder(isWorking ? Color.orange.opacity(0.35) : Color.accentColor.opacity(isDraft ? 0.12 : 0.25), lineWidth: 0.75)
            )
        }
        .buttonStyle(.plain)
    }

    // MARK: - Helpers

    private var emptyIcon: String {
        switch filter {
        case .prompts: "paperplane"
        case .questions: "questionmark.bubble"
        case .resolved: "checkmark.circle"
        case .all: "bubble.left"
        }
    }

    private var emptyTitle: String {
        switch filter {
        case .prompts: "No active prompts"
        case .questions: "No open questions"
        case .resolved: "No resolved threads"
        case .all: "No threads yet"
        }
    }

    private var emptySubtitle: String {
        switch filter {
        case .prompts: "Comments you draft or send to the agent appear here until answered."
        case .questions: "Questions your agent asks via add_comment or reply_comment will collect here."
        case .resolved: "Resolved comments will appear here."
        case .all: "Click a box, drag a region, or use Lasso (L) in Design mode to start a thread."
        }
    }

    @ViewBuilder
    private func threadRow(_ thread: DesignThread) -> some View {
        let isSelected = design.activeThreadID == thread.id
        let isAgentQuestion = design.agentQuestions.contains(where: { $0.id == thread.id })
        let pageName = document.file.page(thread.pageID)?.name ?? "Page"
        let target = thread.resolvedTarget(in: document.file)
        let targetLabel = targetName(target)
        let last = thread.messages.last

        Button {
            onSelectThread(thread)
        } label: {
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 5) {
                    badge(thread: thread, isAgentQuestion: isAgentQuestion)
                    Text(targetLabel)
                        .font(.caption)
                        .fontWeight(.semibold)
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    Text(pageName)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                if let body = last?.body {
                    snippetText(body)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }

                if let opts = last?.options, !opts.isEmpty, isAgentQuestion {
                    HStack(spacing: 4) {
                        Image(systemName: "list.bullet.circle")
                            .font(.caption2)
                        Text("\(opts.count) choices")
                            .font(.caption2)
                    }
                    .foregroundStyle(Color.purple)
                }
            }
            .padding(9)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(isSelected ? Color.accentColor.opacity(0.14) : Color.primary.opacity(0.035))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(isSelected ? Color.accentColor.opacity(0.45) : Color.primary.opacity(0.07), lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
    }

    private func badge(thread: DesignThread, isAgentQuestion: Bool) -> some View {
        let (title, color): (String, Color) = {
            if isAgentQuestion { return ("Question", .purple) }
            switch thread.status {
            case .open: return thread.submittedAt == nil ? ("Draft", .secondary) : ("Waiting", .accentColor)
            case .working: return ("Working", .orange)
            case .answered: return ("Answered", .green)
            case .resolved: return ("Resolved", .secondary)
            }
        }()
        return Text(title)
            .font(.system(size: 9.5, weight: .semibold))
            .padding(.horizontal, 5)
            .padding(.vertical, 1.5)
            .background(color.opacity(0.16), in: Capsule())
            .foregroundStyle(color)
    }

    private func snippetText(_ raw: String) -> Text {
        let singleLine = raw
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        let opts = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        if let attr = try? AttributedString(markdown: singleLine, options: opts) {
            return Text(attr)
        }
        return Text(singleLine)
    }

    private func targetName(_ target: ResolvedThreadTarget) -> String {
        switch target.kind {
        case "element":
            if let el = target.elements.first {
                return el.text?.split(separator: "\n").first.map(String.init) ?? el.kind.rawValue.capitalized
            }
            return "Deleted element"
        case "region":
            return "Region (\(target.elements.count))"
        case "lasso":
            return "Lasso (\(target.elements.count))"
        default:
            return "Canvas note"
        }
    }
}

/// Shared segmented tab header + close button for both Edit and Design Agent drawers.
private struct AgentDrawerHeader: View {
    let tabs: [AgentDrawerTab]
    @Binding var selection: AgentDrawerTab
    @ObservedObject var agentHost: AgentHost
    let questionCount: Int
    let closeHelp: String
    let onClose: () -> Void

    var body: some View {
        HStack(spacing: 6) {
            HStack(spacing: 2) {
                ForEach(tabs, id: \.self) { t in
                    let selected = selection == t
                    Button {
                        withAnimation(.easeOut(duration: 0.14)) { selection = t }
                    } label: {
                        HStack(spacing: 4) {
                            if t == .agent && agentHost.isAnswering {
                                Circle()
                                    .fill(selected ? Color.white : Color.accentColor)
                                    .frame(width: 5, height: 5)
                            }
                            Text(t.rawValue)
                                .font(.caption.weight(selected ? .semibold : .medium))
                            if t == .agent && !agentHost.queuedPrompts.isEmpty {
                                Text("+\(agentHost.queuedPrompts.count)")
                                    .font(.system(size: 9, weight: .bold))
                                    .monospacedDigit()
                                    .padding(.horizontal, 4)
                                    .padding(.vertical, 0.5)
                                    .background(selected ? Color.white.opacity(0.24) : Color.accentColor.opacity(0.18), in: Capsule())
                                    .foregroundStyle(selected ? .white : Color.accentColor)
                            }
                            if t == .threads && questionCount > 0 {
                                Text("\(questionCount)")
                                    .font(.system(size: 9, weight: .bold))
                                    .monospacedDigit()
                                    .padding(.horizontal, 4)
                                    .padding(.vertical, 0.5)
                                    .background(selected ? Color.white.opacity(0.24) : Color.purple.opacity(0.18), in: Capsule())
                                    .foregroundStyle(selected ? .white : Color.purple)
                            }
                        }
                        .foregroundStyle(selected ? .white : .secondary)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 4)
                        .background(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(selected ? Color.accentColor : Color.clear)
                        )
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(2.5)
            .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 8, style: .continuous))

            IconButton("xmark", help: closeHelp, action: onClose)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
    }
}

/// Shared live Activity feed for both Edit and Design Agent drawers.
private struct AgentActivityFeed: View {
    @ObservedObject var design: DesignModeState
    var onSelectThread: (DesignThread) -> Void
    var onSelectPage: (UUID) -> Void

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("\(design.activity.count) event\(design.activity.count == 1 ? "" : "s") this session")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                Spacer()
                if !design.activity.isEmpty {
                    Button("Clear") {
                        design.clearActivity()
                    }
                    .font(.caption2)
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 12)
            .padding(.bottom, 6)

            Divider()

            if design.activity.isEmpty {
                VStack(spacing: 8) {
                    Spacer()
                    Image(systemName: "waveform.path.ecg")
                        .font(.title2)
                        .foregroundStyle(.tertiary)
                    Text("No agent activity yet")
                        .font(.callout)
                        .fontWeight(.medium)
                        .foregroundStyle(.secondary)
                    Text("Live diagram edits, new sub-pages, replies, and questions from your agent appear here in real time.")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 16)
                    Spacer()
                }
                .frame(maxWidth: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 6) {
                        ForEach(design.activity) { item in
                            activityRow(item)
                        }
                    }
                    .padding(8)
                }
            }
        }
    }

    @ViewBuilder
    private func activityRow(_ item: DesignActivityItem) -> some View {
        let (icon, tint): (String, Color) = switch item.kind {
        case .edit: ("sparkles", .accentColor)
        case .question: ("questionmark.bubble.fill", .purple)
        case .reply: ("checkmark.bubble.fill", .green)
        case .resolved: ("checkmark.circle.fill", .secondary)
        }

        Button {
            if let tid = item.threadID, let thread = design.threads.first(where: { $0.id == tid }) {
                onSelectThread(thread)
            } else if let pid = item.pageID {
                onSelectPage(pid)
            }
        } label: {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: icon)
                    .font(.caption)
                    .foregroundStyle(tint)
                    .frame(width: 16, height: 16)
                    .padding(.top, 1)

                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 4) {
                        Text(item.title)
                            .font(.caption)
                            .fontWeight(.semibold)
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                        Spacer(minLength: 4)
                        Text(item.timestamp, style: .time)
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                            .monospacedDigit()
                    }
                    if let detail = item.detail, !detail.isEmpty {
                        Text(detail)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
            .padding(8)
            .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.06), lineWidth: 0.5)
            )
        }
        .buttonStyle(.plain)
    }
}
