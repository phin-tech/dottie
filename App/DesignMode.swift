import SwiftUI
import AppKit
import DottieKit

/// Whether the window is in standard drawing mode or interactive system-design review mode.
enum CanvasMode: String, CaseIterable {
    case edit
    case design

    var title: String {
        switch self {
        case .edit: "Edit"
        case .design: "Design"
        }
    }
}

/// Actions dispatched from the Design-mode-specific right-click context menu on the canvas.
enum DesignMenuAction {
    case openThread(UUID)
    case toggleResolveThread(UUID)
    case deleteThread(UUID)
    case startComment(anchor: DesignThread.Anchor, fallback: CGPoint, presetIntent: DesignThread.Intent?, presetText: String?)
    case submitPending
    case copyPrompt
    case toggleThreadsDrawer
    case switchToEditMode
}

/// One live event in the Design mode Activity feed (agent canvas edits, replies, or questions).
struct DesignActivityItem: Identifiable, Equatable {
    enum Kind: Equatable { case edit, question, reply, resolved }
    var id = UUID()
    var kind: Kind
    var title: String
    var detail: String?
    var pageID: UUID?
    var pageName: String?
    var threadID: UUID?
    var timestamp: Date = Date()
}

/// Floating notification toast shown at the top-right of the canvas when the agent acts.
struct DesignNotification: Identifiable, Equatable {
    var id = UUID()
    var icon: String
    var tint: Color
    var title: String
    var detail: String?
    var actionTitle: String?
    var pageID: UUID?
    var threadID: UUID?
}

/// Per-window state for Design mode: comment threads backed by an append-only JSONL log,
/// active composer/popover, breadcrumb navigation stack, and live agent-listening heartbeat.
@MainActor
final class DesignModeState: ObservableObject {
    @Published private(set) var threads: [DesignThread] = []
    @Published var activeThreadID: UUID?
    @Published var draftAnchor: DesignThread.Anchor?
    @Published var draftPageID: UUID?
    @Published var draftFallbackPoint: CGPoint = .zero
    @Published var draftPresetIntent: DesignThread.Intent?
    @Published var draftPresetText: String?
    @Published var showResolved = false
    @Published var showThreadsDrawer = false
    @Published var commentArmed = false {
        didSet { if commentArmed && lassoArmed { lassoArmed = false } }
    }
    @Published var lassoArmed = false {
        didSet { if lassoArmed && commentArmed { commentArmed = false } }
    }
    /// Ordered page IDs representing the user's drill-down trail.
    @Published var breadcrumbStack: [UUID] = []
    /// Brief toast confirmation after submitting or copying a prompt.
    @Published var statusBanner: String?
    /// Threads currently in the brief "Sending to agent…" handoff state right after clicking Send.
    @Published private(set) var sendingThreadIDs: Set<UUID> = []
    /// True while a terminal agent is actively polling `wait_for_comments`.
    @Published private(set) var agentListening = false
    /// Session feed of live agent edits, replies, and questions.
    @Published private(set) var activity: [DesignActivityItem] = []
    /// Floating notification toast on the canvas for incoming agent questions, replies, and edits.
    @Published var activeNotification: DesignNotification?
    /// Optional hook to dispatch (or queue) submitted comments to Dottie's in-app `AgentHost`.
    /// Returns a user-facing delivery/queue status string if handled, or `nil` if no in-app agent is active.
    var onDispatchToLocalAgent: ((_ prompt: String, _ label: String) -> String?)?

    var isSending: Bool { !sendingThreadIDs.isEmpty }

    private var logURL: URL?
    private var lastAgentPoll: Date?
    private var listeningResetTask: Task<Void, Never>?
    private var bannerResetTask: Task<Void, Never>?
    private var sendingResetTask: Task<Void, Never>?
    private var notificationResetTask: Task<Void, Never>?

    var openThreads: [DesignThread] { threads.filter { $0.status != .resolved } }
    var unsubmittedOpenThreads: [DesignThread] { threads.filter { $0.status == .open && $0.submittedAt == nil } }
    /// Active prompts sent (or drafted) by the user that the agent has not yet answered or resolved.
    var activePrompts: [DesignThread] {
        threads.filter { t in
            guard t.status == .open || t.status == .working else { return false }
            return t.messages.contains(where: { $0.author == .user })
        }.sorted { $0.updatedAt > $1.updatedAt }
    }
    /// Unresolved threads where the agent asked a question (structured options or open-ended) awaiting user input.
    var agentQuestions: [DesignThread] {
        threads.filter { t in
            guard t.status != .resolved, let last = t.messages.last, last.author == .agent else { return false }
            return (last.options?.isEmpty == false) || t.intent == .question || t.status == .open
        }
    }
    var activeThread: DesignThread? { activeThreadID.flatMap { id in threads.first(where: { $0.id == id }) } }

    func visibleThreads(on pageID: UUID) -> [DesignThread] {
        threads.filter { $0.pageID == pageID && (showResolved || $0.status != .resolved) }
    }

    /// Loads threads for `fileURL` (or keeps in-memory threads for unsaved windows).
    func bind(fileURL: URL?) {
        let nextURL = fileURL.map { DesignThreadLog.storageURL(forFilePath: $0.path) }
        guard nextURL != logURL else { return }
        logURL = nextURL
        if let nextURL {
            let loaded = DesignThreadLog.load(from: nextURL)
            if !loaded.isEmpty || threads.isEmpty {
                threads = loaded
            } else {
                // Window was just saved for the first time: flush in-memory threads to the new JSONL log.
                for t in threads { try? DesignThreadLog.append(.create(t), to: nextURL) }
            }
        }
    }

    // MARK: - Breadcrumbs

    func syncBreadcrumb(for pageID: UUID, in file: DottieFile) {
        if let idx = breadcrumbStack.firstIndex(of: pageID) {
            breadcrumbStack = Array(breadcrumbStack.prefix(idx + 1))
        } else {
            breadcrumbStack = file.breadcrumbTrail(to: pageID)
        }
    }

    func pushBreadcrumb(from sourcePageID: UUID, to targetPageID: UUID, in file: DottieFile) {
        if breadcrumbStack.isEmpty {
            breadcrumbStack = file.breadcrumbTrail(to: sourcePageID)
        }
        if let idx = breadcrumbStack.firstIndex(of: targetPageID) {
            breadcrumbStack = Array(breadcrumbStack.prefix(idx + 1))
        } else {
            if breadcrumbStack.last != sourcePageID { breadcrumbStack.append(sourcePageID) }
            breadcrumbStack.append(targetPageID)
        }
    }

    // MARK: - Composing & Opening Threads

    func startDraft(anchor: DesignThread.Anchor, fallbackPoint: CGPoint, on pageID: UUID,
                    presetIntent: DesignThread.Intent? = nil, presetText: String? = nil) {
        activeThreadID = nil
        draftAnchor = anchor
        draftFallbackPoint = fallbackPoint
        draftPageID = pageID
        draftPresetIntent = presetIntent
        draftPresetText = presetText
        commentArmed = false
        lassoArmed = false
    }

    func openThread(_ id: UUID) {
        draftAnchor = nil
        draftPageID = nil
        activeThreadID = id
    }

    func dismissPopover() {
        activeThreadID = nil
        draftAnchor = nil
        draftPageID = nil
    }

    @discardableResult
    func createThread(body: String, intent: DesignThread.Intent?, submitImmediately: Bool) -> DesignThread? {
        let trimmed = body.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let anchor = draftAnchor, let pageID = draftPageID else { return nil }
        let now = Date()
        let thread = DesignThread(
            pageID: pageID,
            anchor: anchor,
            fallbackPoint: draftFallbackPoint,
            intent: intent,
            status: .open,
            messages: [.init(author: .user, body: trimmed, createdAt: now)],
            createdAt: now,
            updatedAt: now,
            submittedAt: submitImmediately ? now : nil
        )
        apply(.create(thread))
        draftAnchor = nil
        draftPageID = nil
        activeThreadID = thread.id
        if submitImmediately {
            let label = shortLabel(for: trimmed)
            let localStatus = !agentListening ? onDispatchToLocalAgent?(singleThreadPrompt(thread, fileURL: nil), label) : nil
            let msg = agentListening
                ? "Sent to terminal agent"
                : (localStatus ?? "Queued (\(openThreads.count) open) · open Agent tab or paste in terminal")
            beginSending([thread.id], deliveredMessage: msg)
        }
        return thread
    }

    func appendUserReply(to threadID: UUID, body: String, submitImmediately: Bool) {
        let trimmed = body.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, threads.contains(where: { $0.id == threadID }) else { return }
        let now = Date()
        apply(.appendMessage(threadID: threadID, message: .init(author: .user, body: trimmed, createdAt: now)))
        apply(.setStatus(threadID: threadID, status: .open, at: now))
        if submitImmediately {
            apply(.markSubmitted(threadIDs: [threadID], at: now))
            let thread = threads.first(where: { $0.id == threadID })
            let label = "Reply: \(shortLabel(for: trimmed))"
            let prompt = thread.map { singleThreadPrompt($0, fileURL: nil) } ?? promptText(fileURL: nil, count: 1)
            let localStatus = !agentListening ? onDispatchToLocalAgent?(prompt, label) : nil
            let msg = agentListening
                ? "Sent follow-up to terminal agent"
                : (localStatus ?? "Follow-up queued (\(openThreads.count) open) · open Agent tab or paste in terminal")
            beginSending([threadID], deliveredMessage: msg)
        }
    }

    func setStatus(_ status: DesignThread.Status, for threadID: UUID) {
        guard threads.contains(where: { $0.id == threadID }) else { return }
        apply(.setStatus(threadID: threadID, status: status, at: Date()))
        if status == .resolved && !showResolved && activeThreadID == threadID {
            activeThreadID = nil
        }
    }

    func deleteThread(_ threadID: UUID) {
        guard threads.contains(where: { $0.id == threadID }) else { return }
        apply(.delete(threadID: threadID))
        if activeThreadID == threadID { activeThreadID = nil }
    }

    /// Marks a single thread as submitted (waking any `wait_for_comments` MCP call). If no agent is
    /// currently polling, dispatches/queues to the in-app agent if running, or copies a terminal prompt.
    func submitThread(_ threadID: UUID, fileURL: URL?) {
        guard let thread = threads.first(where: { $0.id == threadID }) else { return }
        apply(.markSubmitted(threadIDs: [threadID], at: Date()))
        let body = thread.messages.last(where: { $0.author == .user })?.body ?? "Open comment"
        if agentListening {
            beginSending([threadID], deliveredMessage: "Sent comment to terminal agent")
        } else if let localStatus = onDispatchToLocalAgent?(singleThreadPrompt(thread, fileURL: fileURL), shortLabel(for: body)) {
            beginSending([threadID], deliveredMessage: localStatus)
        } else {
            copyPromptToPasteboard(fileURL: fileURL, count: 1)
            beginSending([threadID], deliveredMessage: "Copied prompt · paste in terminal or open Agent tab")
        }
    }

    /// Marks all open threads as submitted (waking any `wait_for_comments` MCP call). If no agent is
    /// currently polling, dispatches/queues to the in-app agent if running, or copies a terminal prompt.
    func submitAll(fileURL: URL?) {
        let targets = unsubmittedOpenThreads
        guard !targets.isEmpty else {
            showBanner("No pending comments to send")
            return
        }
        let targetIDs = targets.map(\.id)
        apply(.markSubmitted(threadIDs: targetIDs, at: Date()))
        if agentListening {
            beginSending(targetIDs, deliveredMessage: "Sent \(targets.count) comment\(targets.count == 1 ? "" : "s") to terminal agent")
        } else if let dispatch = onDispatchToLocalAgent {
            // Enqueue each submitted comment in chronological order so the agent addresses them one by one.
            var lastStatus: String?
            for t in targets.sorted(by: { $0.createdAt < $1.createdAt }) {
                let body = t.messages.last(where: { $0.author == .user })?.body ?? "Open comment"
                if let status = dispatch(singleThreadPrompt(t, fileURL: fileURL), shortLabel(for: body)) {
                    lastStatus = status
                }
            }
            if let lastStatus {
                beginSending(targetIDs, deliveredMessage: lastStatus)
            } else {
                copyPromptToPasteboard(fileURL: fileURL, count: targets.count)
                beginSending(targetIDs, deliveredMessage: "Copied prompt (\(targets.count) open) · paste in terminal")
            }
        } else {
            copyPromptToPasteboard(fileURL: fileURL, count: targets.count)
            beginSending(targetIDs, deliveredMessage: "Copied prompt (\(targets.count) open) · paste in terminal")
        }
    }

    private func shortLabel(for body: String) -> String {
        let oneLine = body
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .first(where: { !$0.isEmpty }) ?? "Comment"
        if oneLine.count <= 48 { return oneLine }
        return String(oneLine.prefix(47)) + "…"
    }

    private func singleThreadPrompt(_ thread: DesignThread, fileURL: URL?) -> String {
        let target = fileURL.map { "\"\($0.path)\"" } ?? "\"current\""
        let body = thread.messages.last(where: { $0.author == .user })?.body ?? ""
        let snippet = shortLabel(for: body)
        return "Address open comment \(thread.id.uuidString) on \(target) in Dottie (\"\(snippet)\"): call list_comments, update the diagram live, and reply with reply_comment."
    }

    private func promptText(fileURL: URL?, count: Int) -> String {
        let target = fileURL.map { "\"\($0.path)\"" } ?? "\"current\""
        return count > 0
            ? "Check list_comments on \(target) in Dottie and address the \(count) open comment\(count == 1 ? "" : "s") (reply with reply_comment and update the diagram live)."
            : "Check list_comments on \(target) in Dottie."
    }

    func copyPromptToPasteboard(fileURL: URL?, count: Int? = nil) {
        let n = count ?? openThreads.count
        let prompt = promptText(fileURL: fileURL, count: n)
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(prompt, forType: .string)
        showBanner("Copied agent prompt")
    }

    // MARK: - Live Socket Handler

    func handleLiveRequest(_ req: LiveThreadRequest, document: DrawingDocument, selection: Set<UUID>, mode: CanvasMode) -> LiveResponse {
        if req.waiting == true { noteAgentPoll() }
        switch req.action {
        case .list:
            return LiveResponse(open: true, threadContext: makeContext(document: document, selection: selection, mode: mode))
        case .add:
            guard let body = req.body, !body.isEmpty else {
                return LiveResponse(open: true, error: "Missing body")
            }
            let now = Date()
            let pageID = req.pageID ?? document.page.id
            let fallback = req.fallbackPoint ?? .zero
            let anchor = req.anchor ?? .point(fallback)
            let thread = DesignThread(
                id: req.threadID ?? UUID(),
                pageID: pageID,
                anchor: anchor,
                fallbackPoint: fallback,
                intent: req.intent,
                status: req.status ?? .open,
                messages: [.init(author: .agent, body: body, createdAt: now, linkedPageID: req.linkedPageID,
                                 options: req.options, multiSelect: req.multiSelect)],
                createdAt: now,
                updatedAt: now
            )
            apply(.create(thread))
            let pageName = document.file.page(pageID)?.name
            let isQuestion = (req.options?.isEmpty == false) || req.intent == .question || (req.status ?? .open) == .open
            recordActivity(DesignActivityItem(
                kind: isQuestion ? .question : .reply,
                title: isQuestion ? "Agent asked a question" : "Agent added a note",
                detail: body.replacingOccurrences(of: "\n", with: " "),
                pageID: pageID,
                pageName: pageName,
                threadID: thread.id
            ))
            notify(DesignNotification(
                icon: isQuestion ? "questionmark.bubble.fill" : "sparkles",
                tint: isQuestion ? .purple : .accentColor,
                title: isQuestion ? "Agent asked a question" : "Agent added a comment",
                detail: pageName.map { "\($0) · \(body.prefix(72))" } ?? String(body.prefix(72)),
                actionTitle: "View",
                pageID: pageID,
                threadID: thread.id
            ))
            return LiveResponse(open: true, threadContext: makeContext(document: document, selection: selection, mode: mode))
        case .reply:
            guard let id = req.threadID, let body = req.body, !body.isEmpty else {
                return LiveResponse(open: true, error: "Missing threadID or body")
            }
            guard let existing = threads.first(where: { $0.id == id }) else {
                return LiveResponse(open: true, error: "No comment \(id.uuidString)")
            }
            let now = Date()
            apply(.appendMessage(threadID: id, message: .init(author: .agent, body: body, createdAt: now,
                                                              linkedPageID: req.linkedPageID, options: req.options,
                                                              multiSelect: req.multiSelect)))
            apply(.setStatus(threadID: id, status: req.status ?? .answered, at: now))
            let pageName = document.file.page(existing.pageID)?.name
            let hasChoices = req.options?.isEmpty == false
            recordActivity(DesignActivityItem(
                kind: hasChoices ? .question : .reply,
                title: hasChoices ? "Agent asked a follow-up" : "Agent replied",
                detail: body.replacingOccurrences(of: "\n", with: " "),
                pageID: existing.pageID,
                pageName: pageName,
                threadID: id
            ))
            if activeThreadID != id || document.currentPageID != existing.pageID {
                notify(DesignNotification(
                    icon: hasChoices ? "questionmark.bubble.fill" : "checkmark.bubble.fill",
                    tint: hasChoices ? .purple : .green,
                    title: hasChoices ? "Agent asked a follow-up" : "Agent replied",
                    detail: pageName.map { "\($0) · \(body.prefix(72))" } ?? String(body.prefix(72)),
                    actionTitle: "View",
                    pageID: existing.pageID,
                    threadID: id
                ))
            }
            return LiveResponse(open: true, threadContext: makeContext(document: document, selection: selection, mode: mode))
        case .setStatus:
            guard let id = req.threadID, let status = req.status else {
                return LiveResponse(open: true, error: "Missing threadID or status")
            }
            guard let existing = threads.first(where: { $0.id == id }) else {
                return LiveResponse(open: true, error: "No comment \(id.uuidString)")
            }
            apply(.setStatus(threadID: id, status: status, at: Date()))
            if status == .resolved {
                recordActivity(DesignActivityItem(
                    kind: .resolved,
                    title: "Agent resolved comment",
                    detail: existing.messages.first?.body.replacingOccurrences(of: "\n", with: " "),
                    pageID: existing.pageID,
                    pageName: document.file.page(existing.pageID)?.name,
                    threadID: id
                ))
            }
            return LiveResponse(open: true, threadContext: makeContext(document: document, selection: selection, mode: mode))
        case .delete:
            guard let id = req.threadID else { return LiveResponse(open: true, error: "Missing threadID") }
            deleteThread(id)
            return LiveResponse(open: true, threadContext: makeContext(document: document, selection: selection, mode: mode))
        }
    }

    private func makeContext(document: DrawingDocument, selection: Set<UUID>, mode: CanvasMode) -> LiveThreadContext {
        LiveThreadContext(
            threads: threads,
            currentPageID: document.page.id,
            currentPageName: document.page.name,
            selectedElementIDs: Array(selection),
            mode: mode.rawValue
        )
    }

    private func apply(_ event: DesignThreadEvent) {
        DesignThreadLog.apply(event, to: &threads)
        if let logURL {
            try? DesignThreadLog.append(event, to: logURL)
        }
    }

    private func noteAgentPoll() {
        lastAgentPoll = Date()
        if !agentListening { agentListening = true }
        listeningResetTask?.cancel()
        listeningResetTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled, let self else { return }
            if let last = self.lastAgentPoll, Date().timeIntervalSince(last) >= 1.8 {
                self.agentListening = false
            }
        }
    }

    // MARK: - Activity & Notifications

    func recordAgentEdit(actionName: String, oldFile: DottieFile, newFile: DottieFile, currentPageID: UUID) {
        let oldByID = Dictionary(uniqueKeysWithValues: oldFile.pages.map { ($0.id, $0) })
        let addedPage = newFile.pages.first { oldByID[$0.id] == nil }
        let changedPage = addedPage ?? newFile.pages.first { p in oldByID[p.id] != p }
        guard let page = changedPage else { return }

        let detail: String
        if addedPage != nil {
            detail = "Created page \"\(page.name)\" (\(page.elements.count) elements)"
        } else if let prev = oldByID[page.id] {
            let delta = page.elements.count - prev.elements.count
            if delta > 0 { detail = "Updated \"\(page.name)\" (+\(delta) element\(delta == 1 ? "" : "s"))" }
            else if delta < 0 { detail = "Updated \"\(page.name)\" (\(delta) element\(delta == -1 ? "" : "s"))" }
            else { detail = "Updated \"\(page.name)\"" }
        } else {
            detail = "Updated \"\(page.name)\""
        }

        let cleanTitle = actionName.replacingOccurrences(of: "Agent: ", with: "")
        recordActivity(DesignActivityItem(
            kind: .edit,
            title: cleanTitle,
            detail: detail,
            pageID: page.id,
            pageName: page.name
        ))

        if addedPage != nil || page.id != currentPageID {
            notify(DesignNotification(
                icon: addedPage != nil ? "doc.badge.plus" : "sparkles",
                tint: .accentColor,
                title: addedPage != nil ? "New sub-page: \(page.name)" : "Agent updated \(page.name)",
                detail: cleanTitle,
                actionTitle: "Jump",
                pageID: page.id
            ))
        }
    }

    func clearActivity() {
        activity.removeAll()
    }

    func dismissNotification() {
        notificationResetTask?.cancel()
        activeNotification = nil
    }

    private func recordActivity(_ item: DesignActivityItem) {
        activity.insert(item, at: 0)
        if activity.count > 100 { activity.removeLast(activity.count - 100) }
    }

    private func notify(_ note: DesignNotification) {
        activeNotification = note
        notificationResetTask?.cancel()
        notificationResetTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(5.5))
            guard !Task.isCancelled, let self else { return }
            if self.activeNotification?.id == note.id {
                self.activeNotification = nil
            }
        }
    }

    private func beginSending(_ ids: [UUID], deliveredMessage: String) {
        sendingThreadIDs.formUnion(ids)
        bannerResetTask?.cancel()
        statusBanner = "Sending to agent…"
        sendingResetTask?.cancel()
        sendingResetTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(900))
            guard !Task.isCancelled, let self else { return }
            self.sendingThreadIDs.subtract(ids)
            self.showBanner(deliveredMessage)
        }
    }

    private func showBanner(_ text: String) {
        statusBanner = text
        bannerResetTask?.cancel()
        bannerResetTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2.5))
            guard !Task.isCancelled, let self else { return }
            self.statusBanner = nil
        }
    }
}
