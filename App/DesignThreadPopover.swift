import SwiftUI
import AppKit
import DottieKit

/// Floating Figma/Cursor-style comment composer and thread card anchored to a canvas pin.
struct DesignThreadPopover: View {
    @ObservedObject var document: DrawingDocument
    @ObservedObject var design: DesignModeState
    var fileURL: URL? = nil
    @Binding var popoverSize: CGSize
    @Binding var dragOffset: CGSize
    var maxSize: CGSize = CGSize(width: 720, height: 640)
    var undoManager: UndoManager?
    var onJumpToPage: (UUID) -> Void

    @State private var draftText = ""
    @State private var draftIntent: DesignThread.Intent?
    @State private var replyText = ""
    @State private var selectedOptions: Set<String> = []
    @State private var dragStartSize: CGSize?
    @State private var moveStartOffset: CGSize?
    @State private var hoveringResize = false
    @FocusState private var composerFocused: Bool
    @FocusState private var replyFocused: Bool

    static let minSize = CGSize(width: 300, height: 240)
    static let compactSize = CGSize(width: 360, height: 300)
    static let expandedSize = CGSize(width: 560, height: 500)

    private var isExpanded: Bool { popoverSize.width > 440 || popoverSize.height > 380 }

    private var effectiveMaxWidth: CGFloat { max(Self.minSize.width, maxSize.width) }
    private var effectiveMaxHeight: CGFloat { max(Self.minSize.height, maxSize.height) }
    private var clampedWidth: CGFloat { min(max(popoverSize.width, Self.minSize.width), effectiveMaxWidth) }
    private var clampedHeight: CGFloat { min(max(popoverSize.height, Self.minSize.height), effectiveMaxHeight) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let anchor = design.draftAnchor, let pageID = design.draftPageID {
                composerView(anchor: anchor, pageID: pageID)
            } else if let thread = design.activeThread {
                threadView(thread)
            }
        }
        .frame(width: clampedWidth, height: clampedHeight)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.11), lineWidth: 0.75)
        )
        .overlay(alignment: .bottomTrailing) {
            resizeHandle
        }
        .shadow(color: .black.opacity(0.08), radius: 2, y: 1)
        .shadow(color: .black.opacity(0.16), radius: 18, y: 8)
        .onAppear {
            if design.draftAnchor != nil {
                draftText = design.draftPresetText ?? ""
                draftIntent = design.draftPresetIntent
                DispatchQueue.main.async { composerFocused = true }
            }
        }
        .onDisappear {
            if hoveringResize {
                hoveringResize = false
                NSCursor.pop()
            }
        }
        .onChange(of: design.draftAnchor) { _, next in
            if next != nil {
                dragOffset = .zero
                draftText = design.draftPresetText ?? ""
                draftIntent = design.draftPresetIntent
                DispatchQueue.main.async { composerFocused = true }
            }
        }
        .onChange(of: design.activeThreadID) { _, _ in
            dragOffset = .zero
            replyText = ""
            selectedOptions = []
        }
    }

    private var headerDragGesture: some Gesture {
        DragGesture(minimumDistance: 2, coordinateSpace: .global)
            .onChanged { value in
                let start = moveStartOffset ?? dragOffset
                if moveStartOffset == nil { moveStartOffset = start }
                dragOffset = CGSize(
                    width: start.width + value.translation.width,
                    height: start.height + value.translation.height
                )
            }
            .onEnded { _ in moveStartOffset = nil }
    }

    private var expandButton: some View {
        PopoverIconButton(
            systemImage: isExpanded ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right",
            help: isExpanded ? "Compact comment box" : "Expand comment box"
        ) {
            withAnimation(.snappy(duration: 0.18)) {
                popoverSize = isExpanded
                    ? Self.compactSize
                    : CGSize(
                        width: min(Self.expandedSize.width, effectiveMaxWidth),
                        height: min(Self.expandedSize.height, effectiveMaxHeight)
                    )
            }
        }
    }

    private var closeButton: some View {
        PopoverIconButton(systemImage: "xmark", help: "Close (Esc)") {
            design.dismissPopover()
        }
        .keyboardShortcut(.escape, modifiers: [])
    }

    private var resizeHandle: some View {
        ResizeGripShape()
            .stroke(
                Color.primary.opacity(hoveringResize || dragStartSize != nil ? 0.45 : 0.2),
                style: StrokeStyle(lineWidth: 1.25, lineCap: .round)
            )
            .frame(width: 9, height: 9)
            .padding(5)
            .frame(width: 19, height: 19, alignment: .bottomTrailing)
            .contentShape(Rectangle())
            .onHover { inside in
                if inside, !hoveringResize {
                    hoveringResize = true
                    pushResizeCursor()
                } else if !inside, hoveringResize {
                    hoveringResize = false
                    NSCursor.pop()
                }
            }
            .gesture(
                DragGesture(minimumDistance: 1, coordinateSpace: .global)
                    .onChanged { value in
                        let start = dragStartSize ?? CGSize(width: clampedWidth, height: clampedHeight)
                        if dragStartSize == nil { dragStartSize = start }
                        popoverSize = CGSize(
                            width: min(max(start.width + value.translation.width, Self.minSize.width), effectiveMaxWidth),
                            height: min(max(start.height + value.translation.height, Self.minSize.height), effectiveMaxHeight)
                        )
                    }
                    .onEnded { _ in dragStartSize = nil }
            )
            .help("Drag to resize")
    }

    private func pushResizeCursor() {
        if #available(macOS 15.0, *) {
            NSCursor.frameResize(position: .bottomRight, directions: .all).push()
        } else {
            NSCursor.crosshair.push()
        }
    }

    // MARK: - New Comment Composer

    @ViewBuilder
    private func composerView(anchor: DesignThread.Anchor, pageID: UUID) -> some View {
        let preview = DesignThread(pageID: pageID, anchor: anchor, fallbackPoint: design.draftFallbackPoint)
            .resolvedTarget(in: document.file)
        let targetTitle = targetDescription(preview)
        let isEmpty = draftText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty

        HStack(spacing: 6) {
            Image(systemName: targetIcon(preview))
                .foregroundStyle(.secondary)
                .font(.caption)
            Text(targetTitle)
                .font(.caption)
                .fontWeight(.semibold)
                .lineLimit(1)
            Spacer(minLength: 4)
            expandButton
            closeButton
        }
        .padding(.horizontal, 12)
        .padding(.top, 9)
        .padding(.bottom, 8)
        .contentShape(Rectangle())
        .gesture(headerDragGesture)

        Divider()

        // Quick-action intent chips
        HStack(spacing: 6) {
            quickChip(.explain, icon: "questionmark.circle", prefill: "Explain what this does and how it fits into the system.")
            quickChip(.drillDown, icon: "arrow.down.right.square", prefill: drillDownPrompt(for: preview))
            quickChip(.change, icon: "wand.and.stars", prefill: "")
        }
        .padding(.horizontal, 12)
        .padding(.top, 9)

        TextEditor(text: $draftText)
            .font(.callout)
            .scrollContentBackground(.hidden)
            .frame(minHeight: 72, maxHeight: .infinity)
            .padding(6)
            .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(composerFocused ? Color.accentColor.opacity(0.35) : Color.primary.opacity(0.07), lineWidth: 1)
            )
            .overlay(alignment: .topLeading) {
                if draftText.isEmpty {
                    Text("Ask about this or request a change…")
                        .font(.callout)
                        .foregroundStyle(.tertiary)
                        .padding(.horizontal, 11)
                        .padding(.vertical, 7)
                        .allowsHitTesting(false)
                }
            }
            .focused($composerFocused)
            .padding(.horizontal, 12)
            .padding(.top, 8)

        HStack(spacing: 8) {
            Text("⌘↩ to send")
                .font(.caption2)
                .foregroundStyle(.tertiary)
            Spacer()
            Button("Save Draft") {
                _ = design.createThread(body: draftText, intent: draftIntent, submitImmediately: false)
                draftText = ""
            }
            .controlSize(.small)
            .disabled(isEmpty)
            .help("Save without notifying the agent yet")

            Button("Post & Send") {
                _ = design.createThread(body: draftText, intent: draftIntent, submitImmediately: true)
                draftText = ""
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
            .keyboardShortcut(.return, modifiers: .command)
            .disabled(isEmpty)
            .help("Post comment and notify the agent (⌘↩)")
        }
        .padding(.leading, 12)
        .padding(.trailing, 20)
        .padding(.top, 9)
        .padding(.bottom, 10)
    }

    private func quickChip(_ intent: DesignThread.Intent, icon: String, prefill: String) -> some View {
        QuickIntentChip(
            title: intent.title,
            icon: icon,
            isSelected: draftIntent == intent
        ) {
            let selected = draftIntent == intent
            draftIntent = selected ? nil : intent
            if !selected, !prefill.isEmpty, draftText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                draftText = prefill
            }
            composerFocused = true
        }
    }

    // MARK: - Existing Thread View

    @ViewBuilder
    private func threadView(_ thread: DesignThread) -> some View {
        let target = thread.resolvedTarget(in: document.file)
        let visualState = ThreadVisualState(thread: thread)
        let replyEmpty = replyText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty

        HStack(spacing: 6) {
            statusPill(visualState)
            Text(targetDescription(target))
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Spacer(minLength: 4)

            if visualState == .draft {
                Button {
                    design.submitThread(thread.id, fileURL: fileURL)
                } label: {
                    HStack(spacing: 3) {
                        Image(systemName: "paperplane.fill")
                            .font(.system(size: 9))
                        Text("Send")
                            .font(.caption2)
                            .fontWeight(.semibold)
                    }
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(Color.accentColor.opacity(0.15), in: Capsule())
                    .foregroundStyle(Color.accentColor)
                }
                .buttonStyle(.plain)
                .help("Send this draft comment to the agent")
            }

            PopoverIconButton(
                systemImage: thread.status == .resolved ? "arrow.uturn.backward.circle" : "checkmark.circle",
                help: thread.status == .resolved ? "Reopen comment" : "Resolve comment",
                tint: thread.status == .answered ? .green : nil
            ) {
                design.setStatus(thread.status == .resolved ? .open : .resolved, for: thread.id)
            }

            PopoverIconButton(systemImage: "trash", help: "Delete comment") {
                design.deleteThread(thread.id)
            }

            expandButton
            closeButton
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .contentShape(Rectangle())
        .gesture(headerDragGesture)

        Divider()

        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(thread.messages) { msg in
                        messageCard(msg, thread: thread, isResolved: thread.status == .resolved)
                    }
                    if design.sendingThreadIDs.contains(thread.id) {
                        HStack(spacing: 6) {
                            ProgressView()
                                .controlSize(.mini)
                            Text("Sending to agent…")
                                .font(.caption)
                                .fontWeight(.medium)
                                .foregroundStyle(Color.accentColor)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(Color.accentColor.opacity(0.10), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    } else if visualState == .working {
                        HStack(spacing: 6) {
                            ProgressView()
                                .controlSize(.mini)
                            Text("Agent is working…")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(Color.orange.opacity(0.08), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    } else if visualState == .waiting {
                        HStack(spacing: 6) {
                            if design.agentListening {
                                ProgressView()
                                    .controlSize(.mini)
                                Text("Sent to agent · Waiting for reply…")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            } else {
                                Image(systemName: "clock")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                Text("Queued for agent")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                Spacer(minLength: 4)
                                Button("Copy Prompt") {
                                    design.copyPromptToPasteboard(fileURL: fileURL)
                                }
                                .font(.caption2)
                                .buttonStyle(.bordered)
                                .controlSize(.mini)
                            }
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    }
                    Color.clear
                        .frame(height: 1)
                        .id("thread-bottom")
                }
                .padding(10)
            }
            .frame(maxHeight: .infinity)
            .onAppear {
                proxy.scrollTo("thread-bottom", anchor: .bottom)
            }
            .onChange(of: thread.messages.count) { _, _ in
                withAnimation(.easeOut(duration: 0.2)) {
                    proxy.scrollTo("thread-bottom", anchor: .bottom)
                }
            }
            .onChange(of: design.activeThreadID) { _, _ in
                proxy.scrollTo("thread-bottom", anchor: .bottom)
            }
        }

        Divider()

        HStack(spacing: 6) {
            TextField("Reply…", text: $replyText)
                .textFieldStyle(.plain)
                .font(.callout)
                .focused($replyFocused)
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
                .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .strokeBorder(replyFocused ? Color.accentColor.opacity(0.35) : Color.primary.opacity(0.07), lineWidth: 1)
                )
                .onSubmit {
                    submitReply(for: thread.id)
                }

            Button {
                submitReply(for: thread.id)
            } label: {
                Image(systemName: "arrow.up.circle.fill")
                    .font(.system(size: 19))
                    .foregroundStyle(replyEmpty ? Color.secondary.opacity(0.38) : Color.accentColor)
            }
            .buttonStyle(.plain)
            .keyboardShortcut(.return, modifiers: .command)
            .disabled(replyEmpty)
            .help("Send reply (Return or ⌘↩)")
        }
        .padding(.leading, 10)
        .padding(.trailing, 20)
        .padding(.vertical, 9)
    }

    private func submitReply(for threadID: UUID) {
        let trimmed = replyText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        design.appendUserReply(to: threadID, body: trimmed, submitImmediately: true)
        replyText = ""
    }

    @ViewBuilder
    private func messageCard(_ msg: DesignThread.Message, thread: DesignThread, isResolved: Bool) -> some View {
        let isAgent = msg.author == .agent
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 5) {
                Image(systemName: isAgent ? "sparkles" : "person.fill")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(isAgent ? Color.accentColor : .secondary)
                Text(isAgent ? "Agent" : "You")
                    .font(.caption)
                    .fontWeight(.semibold)
                if !isAgent, let intent = thread.intent, msg.id == thread.messages.first?.id {
                    Text(intent.title)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(Color.primary.opacity(0.06), in: Capsule())
                }
                Spacer()
                CopyMessageButton(text: msg.body)
                if isAgent {
                    PinAsNoteButton {
                        pinAsNote(msg.body, near: thread)
                    }
                }
            }

            MarkdownMessageView(markdown: msg.body)

            if let opts = msg.options, !opts.isEmpty, isAgent {
                let isLatest = msg.id == thread.messages.last?.id && thread.status != .resolved
                let isMulti = msg.multiSelect == true
                VStack(alignment: .leading, spacing: 5) {
                    ForEach(opts, id: \.self) { opt in
                        let picked = selectedOptions.contains(opt)
                        Button {
                            guard isLatest else { return }
                            if isMulti {
                                if picked { selectedOptions.remove(opt) } else { selectedOptions.insert(opt) }
                            } else {
                                design.appendUserReply(to: thread.id, body: opt, submitImmediately: true)
                            }
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: isMulti
                                      ? (picked ? "checkmark.square.fill" : "square")
                                      : "circle")
                                    .font(.caption)
                                    .foregroundStyle(picked ? Color.accentColor : .secondary)
                                Text(opt)
                                    .font(.callout)
                                    .foregroundStyle(.primary)
                                    .multilineTextAlignment(.leading)
                                Spacer(minLength: 4)
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 5)
                            .background(
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .fill(picked ? Color.accentColor.opacity(0.14) : Color.primary.opacity(0.05))
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .strokeBorder(picked ? Color.accentColor.opacity(0.45) : Color.primary.opacity(0.09), lineWidth: 0.75)
                            )
                        }
                        .buttonStyle(.plain)
                        .disabled(!isLatest)
                        .opacity(isLatest ? 1 : 0.6)
                    }
                    if isLatest && isMulti && !selectedOptions.isEmpty {
                        Button("Send Selection (\(selectedOptions.count))") {
                            let ordered = opts.filter { selectedOptions.contains($0) }
                            design.appendUserReply(to: thread.id, body: ordered.joined(separator: ", "), submitImmediately: true)
                            selectedOptions = []
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                        .padding(.top, 2)
                    }
                }
                .padding(.top, 2)
            }

            if let linkedID = msg.linkedPageID, let page = document.file.page(linkedID) {
                Button {
                    design.pushBreadcrumb(from: document.currentPageID, to: page.id, in: document.file)
                    onJumpToPage(page.id)
                    design.dismissPopover()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "arrow.down.right.square")
                        Text("Open \(page.name)")
                    }
                    .font(.caption)
                    .fontWeight(.medium)
                    .foregroundStyle(Color.accentColor)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(Color.accentColor.opacity(0.13), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                }
                .buttonStyle(.plain)
                .help("Navigate to \(page.name)")
            }
        }
        .padding(9)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(isAgent ? Color.accentColor.opacity(0.065) : Color.primary.opacity(0.04))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(isAgent ? Color.accentColor.opacity(0.12) : Color.clear, lineWidth: 0.5)
        )
        .opacity(isResolved ? 0.72 : 1)
    }

    // MARK: - Helpers

    private enum ThreadVisualState: Equatable {
        case draft
        case waiting
        case working
        case answered
        case resolved

        init(thread: DesignThread) {
            switch thread.status {
            case .open:
                self = thread.submittedAt == nil ? .draft : .waiting
            case .working:
                self = .working
            case .answered:
                self = .answered
            case .resolved:
                self = .resolved
            }
        }

        var title: String {
            switch self {
            case .draft: "Draft"
            case .waiting: "Waiting"
            case .working: "Working"
            case .answered: "Answered"
            case .resolved: "Resolved"
            }
        }

        var icon: String {
            switch self {
            case .draft: "pencil"
            case .waiting: "clock"
            case .working: "sparkles"
            case .answered: "checkmark.circle.fill"
            case .resolved: "checkmark"
            }
        }

        var color: Color {
            switch self {
            case .draft: .secondary
            case .waiting: .accentColor
            case .working: .orange
            case .answered: .green
            case .resolved: .secondary
            }
        }
    }

    @ViewBuilder
    private func statusPill(_ state: ThreadVisualState) -> some View {
        HStack(spacing: 4) {
            if state == .working {
                ProgressView()
                    .controlSize(.mini)
                    .scaleEffect(0.7)
                    .frame(width: 9, height: 9)
            } else {
                Image(systemName: state.icon)
                    .font(.system(size: 8.5, weight: .bold))
            }
            Text(state.title)
                .font(.caption2)
                .fontWeight(.semibold)
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 2.5)
        .background(state.color.opacity(state == .draft ? 0.12 : 0.16), in: Capsule())
        .overlay(
            Capsule()
                .strokeBorder(
                    state.color.opacity(state == .draft ? 0.35 : 0),
                    style: StrokeStyle(lineWidth: 0.75, dash: [2.5, 2])
                )
        )
        .foregroundStyle(state.color)
    }

    private func targetIcon(_ target: ResolvedThreadTarget) -> String {
        switch target.kind {
        case "element": "square"
        case "region": "rectangle.dashed"
        case "lasso": "lasso"
        default: "mappin"
        }
    }

    private func targetDescription(_ target: ResolvedThreadTarget) -> String {
        switch target.kind {
        case "element":
            if let el = target.elements.first {
                let label = el.text?.split(separator: "\n").first.map(String.init) ?? el.kind.rawValue.capitalized
                return label
            }
            return "Deleted element"
        case "region":
            return "Region · \(target.elements.count) element\(target.elements.count == 1 ? "" : "s")"
        case "lasso":
            return "Lasso · \(target.elements.count) element\(target.elements.count == 1 ? "" : "s")"
        default:
            return "Canvas note"
        }
    }

    private func drillDownPrompt(for target: ResolvedThreadTarget) -> String {
        if target.kind == "element", let el = target.elements.first, let name = el.text?.split(separator: "\n").first {
            return "Drill into \"\(name)\" by creating a detailed sub-page with drill_in."
        }
        return "Create a detailed sub-diagram for this area using drill_in."
    }

    private func pinAsNote(_ markdown: String, near thread: DesignThread) {
        var page = document.page
        let pin = thread.pinPoint(in: page)
        let origin = CGPoint(x: pin.x + 28, y: pin.y)
        guard (try? DiagramOps.addShape(&page, kind: .note, frame: CGRect(x: origin.x, y: origin.y, width: 260, height: 180),
                                        at: origin, text: markdown, fill: nil, stroke: nil, roughness: nil)) != nil else { return }
        document.commit(page, actionName: "Pin Comment as Note", undoManager: undoManager)
    }
}

// MARK: - Block-Aware Markdown Message Renderer

/// Renders multi-line agent & user Markdown with proper block structure:
/// headings, bullet & numbered lists with hanging indents, fenced code blocks, blockquotes, and inline formatting.
private struct MarkdownMessageView: View {
    let markdown: String

    private enum Block: Identifiable {
        case heading(id: Int, level: Int, text: String)
        case bullet(id: Int, indent: Int, text: String)
        case ordered(id: Int, indent: Int, marker: String, text: String)
        case quote(id: Int, text: String)
        case codeBlock(id: Int, language: String?, code: String)
        case table(id: Int, headers: [String], rows: [[String]])
        case rule(id: Int)
        case paragraph(id: Int, text: String)

        var id: Int {
            switch self {
            case .heading(let id, _, _),
                 .bullet(let id, _, _),
                 .ordered(let id, _, _, _),
                 .quote(let id, _),
                 .codeBlock(let id, _, _),
                 .table(let id, _, _),
                 .rule(let id),
                 .paragraph(let id, _):
                return id
            }
        }
    }

    private enum Segment: Identifiable {
        case prose(id: Int, attributed: AttributedString)
        case codeBlock(id: Int, language: String?, code: String)
        case table(id: Int, headers: [String], rows: [[String]])
        case rule(id: Int)

        var id: Int {
            switch self {
            case .prose(let id, _), .codeBlock(let id, _, _), .table(let id, _, _), .rule(let id):
                return id
            }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            ForEach(Self.buildSegments(markdown)) { segment in
                switch segment {
                case .prose(_, let attr):
                    Text(attr)
                        .font(.callout)
                        .lineSpacing(2.5)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)

                case .codeBlock(_, let language, let code):
                    CodeBlockView(language: language, code: code)

                case .table(_, let headers, let rows):
                    ScrollView(.horizontal, showsIndicators: false) {
                        Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 5) {
                            GridRow {
                                ForEach(Array(headers.enumerated()), id: \.offset) { _, h in
                                    Text(Self.inlineAttributed(h))
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(.primary)
                                }
                            }
                            Divider().gridCellUnsizedAxes(.horizontal)
                            ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                                GridRow {
                                    ForEach(Array(row.enumerated()), id: \.offset) { _, cell in
                                        Text(Self.inlineAttributed(cell))
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                            }
                        }
                        .padding(8)
                    }
                    .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5)
                    )

                case .rule:
                    Divider().padding(.vertical, 2)
                }
            }
        }
        .textSelection(.enabled)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// Merges consecutive prose/heading/list/quote blocks into a single `AttributedString` so macOS
    /// drag-selection works smoothly across paragraphs and bullet points without breaking at each line.
    private static func buildSegments(_ raw: String) -> [Segment] {
        let blocks = parseBlocks(raw)
        var segments: [Segment] = []
        var buffer: AttributedString?
        var bufferID = 0

        func flush() {
            if let attr = buffer {
                segments.append(.prose(id: bufferID, attributed: attr))
                buffer = nil
            }
        }

        func appendProse(_ part: AttributedString, id: Int, gap: String) {
            if var existing = buffer {
                existing.append(AttributedString(gap))
                existing.append(part)
                buffer = existing
            } else {
                buffer = part
                bufferID = id
            }
        }

        var prevWasList = false
        for block in blocks {
            switch block {
            case .heading(let id, let level, let text):
                var attr = inlineAttributed(text)
                attr.font = level <= 2 ? .callout.weight(.semibold) : .callout.weight(.medium)
                attr.foregroundColor = .primary
                appendProse(attr, id: id, gap: "\n\n")
                prevWasList = false

            case .bullet(let id, let indent, let text):
                let pad = String(repeating: "  ", count: indent)
                var prefix = AttributedString("\(pad)• ")
                prefix.foregroundColor = .secondary
                var item = inlineAttributed(text)
                prefix.append(item)
                item = prefix
                appendProse(item, id: id, gap: prevWasList ? "\n" : "\n\n")
                prevWasList = true

            case .ordered(let id, let indent, let marker, let text):
                let pad = String(repeating: "  ", count: indent)
                var prefix = AttributedString("\(pad)\(marker) ")
                prefix.foregroundColor = .secondary
                prefix.font = .callout.monospacedDigit()
                prefix.append(inlineAttributed(text))
                appendProse(prefix, id: id, gap: prevWasList ? "\n" : "\n\n")
                prevWasList = true

            case .quote(let id, let text):
                var prefix = AttributedString("▎ ")
                prefix.foregroundColor = .secondary
                var q = inlineAttributed(text)
                q.foregroundColor = .secondary
                prefix.append(q)
                appendProse(prefix, id: id, gap: "\n\n")
                prevWasList = false

            case .paragraph(let id, let text):
                appendProse(inlineAttributed(text), id: id, gap: "\n\n")
                prevWasList = false

            case .codeBlock(let id, let language, let code):
                flush()
                segments.append(.codeBlock(id: id, language: language, code: code))
                prevWasList = false

            case .table(let id, let headers, let rows):
                flush()
                segments.append(.table(id: id, headers: headers, rows: rows))
                prevWasList = false

            case .rule(let id):
                flush()
                segments.append(.rule(id: id))
                prevWasList = false
            }
        }
        flush()
        return segments
    }

    private static func inlineAttributed(_ raw: String) -> AttributedString {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        if var attr = try? AttributedString(markdown: raw, options: options) {
            for run in attr.runs {
                if run.inlinePresentationIntent?.contains(.code) == true {
                    attr[run.range].font = .system(.caption, design: .monospaced)
                    attr[run.range].backgroundColor = Color.primary.opacity(0.08)
                    attr[run.range].foregroundColor = .primary
                }
            }
            return attr
        }
        return AttributedString(raw)
    }

    private static func parseBlocks(_ raw: String) -> [Block] {
        let lines = raw.components(separatedBy: .newlines)
        var blocks: [Block] = []
        var nextID = 0
        var i = 0

        while i < lines.count {
            let line = lines[i]
            let trimmed = line.trimmingCharacters(in: .whitespaces)

            if trimmed.isEmpty {
                i += 1
                continue
            }

            // Fenced code block (with optional language tag)
            if trimmed.hasPrefix("```") {
                let lang = String(trimmed.dropFirst(3)).trimmingCharacters(in: .whitespaces)
                i += 1
                var codeLines: [String] = []
                while i < lines.count, !lines[i].trimmingCharacters(in: .whitespaces).hasPrefix("```") {
                    codeLines.append(lines[i])
                    i += 1
                }
                if i < lines.count { i += 1 } // consume closing fence
                blocks.append(.codeBlock(id: nextID, language: lang.isEmpty ? nil : lang, code: codeLines.joined(separator: "\n")))
                nextID += 1
                continue
            }

            // Horizontal rule (--- or ***)
            if trimmed == "---" || trimmed == "***" || trimmed == "___" {
                blocks.append(.rule(id: nextID))
                nextID += 1
                i += 1
                continue
            }

            // Pipe table (header row + separator row)
            if trimmed.contains("|"), i + 1 < lines.count, isTableSeparator(lines[i + 1]) {
                let headers = splitTableRow(trimmed)
                i += 2
                var rows: [[String]] = []
                while i < lines.count {
                    let rt = lines[i].trimmingCharacters(in: .whitespaces)
                    guard !rt.isEmpty, rt.contains("|") else { break }
                    rows.append(splitTableRow(rt))
                    i += 1
                }
                blocks.append(.table(id: nextID, headers: headers, rows: rows))
                nextID += 1
                continue
            }

            // ATX Heading (# .. ####)
            if let heading = parseHeading(trimmed) {
                blocks.append(.heading(id: nextID, level: heading.level, text: heading.text))
                nextID += 1
                i += 1
                continue
            }

            // Bullet list item (- , * , • )
            if let bullet = parseBullet(line) {
                blocks.append(.bullet(id: nextID, indent: bullet.indent, text: bullet.text))
                nextID += 1
                i += 1
                continue
            }

            // Ordered list item (1. , 2) )
            if let ordered = parseOrdered(line) {
                blocks.append(.ordered(id: nextID, indent: ordered.indent, marker: ordered.marker, text: ordered.text))
                nextID += 1
                i += 1
                continue
            }

            // Blockquote (> )
            if trimmed.hasPrefix(">") {
                var quoteLines: [String] = []
                while i < lines.count {
                    let qt = lines[i].trimmingCharacters(in: .whitespaces)
                    guard qt.hasPrefix(">") else { break }
                    let rest = qt.dropFirst().trimmingCharacters(in: .whitespaces)
                    quoteLines.append(rest)
                    i += 1
                }
                blocks.append(.quote(id: nextID, text: quoteLines.joined(separator: "\n")))
                nextID += 1
                continue
            }

            // Plain paragraph: group consecutive non-block lines
            var paraLines: [String] = [line]
            i += 1
            while i < lines.count {
                let next = lines[i]
                let nt = next.trimmingCharacters(in: .whitespaces)
                if nt.isEmpty || nt.hasPrefix("```") || nt.hasPrefix(">")
                    || nt == "---" || nt == "***" || nt == "___"
                    || (nt.contains("|") && i + 1 < lines.count && isTableSeparator(lines[i + 1]))
                    || parseHeading(nt) != nil || parseBullet(next) != nil || parseOrdered(next) != nil {
                    break
                }
                paraLines.append(next)
                i += 1
            }
            blocks.append(.paragraph(id: nextID, text: paraLines.joined(separator: "\n")))
            nextID += 1
        }

        return blocks
    }

    private static func parseHeading(_ trimmed: String) -> (level: Int, text: String)? {
        var hashes = 0
        for ch in trimmed {
            if ch == "#" { hashes += 1 } else { break }
        }
        guard (1...6).contains(hashes) else { return nil }
        let rest = trimmed.dropFirst(hashes)
        guard rest.first == " " else { return nil }
        let text = rest.trimmingCharacters(in: .whitespaces)
        return text.isEmpty ? nil : (hashes, text)
    }

    private static func parseBullet(_ line: String) -> (indent: Int, text: String)? {
        let leadingSpaces = line.prefix(while: { $0 == " " || $0 == "\t" })
        let rest = line.dropFirst(leadingSpaces.count)
        guard let first = rest.first, first == "-" || first == "*" || first == "•" else { return nil }
        let afterMarker = rest.dropFirst()
        guard afterMarker.first == " " else { return nil }
        let text = afterMarker.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty else { return nil }
        let indent = min(3, leadingSpaces.reduce(0) { $0 + ($1 == "\t" ? 2 : 1) } / 2)
        return (indent, text)
    }

    private static func parseOrdered(_ line: String) -> (indent: Int, marker: String, text: String)? {
        let leadingSpaces = line.prefix(while: { $0 == " " || $0 == "\t" })
        let rest = line.dropFirst(leadingSpaces.count)
        let digits = rest.prefix(while: \.isNumber)
        guard !digits.isEmpty, digits.count <= 3 else { return nil }
        let afterDigits = rest.dropFirst(digits.count)
        guard let sep = afterDigits.first, sep == "." || sep == ")" else { return nil }
        let afterSep = afterDigits.dropFirst()
        guard afterSep.first == " " else { return nil }
        let text = afterSep.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty else { return nil }
        let indent = min(3, leadingSpaces.reduce(0) { $0 + ($1 == "\t" ? 2 : 1) } / 2)
        return (indent, "\(digits)\(sep)", text)
    }

    private static func isTableSeparator(_ line: String) -> Bool {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard trimmed.contains("-") && trimmed.contains("|") else { return false }
        let allowed = CharacterSet(charactersIn: "|-: \t")
        return trimmed.unicodeScalars.allSatisfy { allowed.contains($0) }
    }

    private static func splitTableRow(_ line: String) -> [String] {
        var s = line.trimmingCharacters(in: .whitespaces)
        if s.hasPrefix("|") { s.removeFirst() }
        if s.hasSuffix("|") { s.removeLast() }
        return s.split(separator: "|", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
    }
}

// MARK: - Syntax-Highlighted Code Block

private struct CodeBlockView: View {
    let language: String?
    let code: String
    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                Text((language ?? "code").lowercased())
                    .font(.system(size: 10, weight: .medium, design: .monospaced))
                    .foregroundStyle(.secondary)
                Spacer()
                Button {
                    let pb = NSPasteboard.general
                    pb.clearContents()
                    pb.setString(code, forType: .string)
                    copied = true
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.4) { copied = false }
                } label: {
                    HStack(spacing: 3) {
                        Image(systemName: copied ? "checkmark" : "doc.on.doc")
                            .font(.system(size: 9.5))
                        Text(copied ? "Copied" : "Copy")
                            .font(.system(size: 10))
                    }
                    .foregroundStyle(copied ? Color.green : .secondary)
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(Color.primary.opacity(0.04))

            Divider().opacity(0.5)

            ScrollView(.horizontal, showsIndicators: false) {
                Text(SyntaxHighlighter.highlight(code, language: language))
                    .font(.system(.caption, design: .monospaced))
                    .lineSpacing(2)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 6)
            }
        }
        .background(Color.primary.opacity(0.055), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.09), lineWidth: 0.5)
        )
    }
}

/// Lightweight, zero-dependency syntax highlighter for fenced code blocks in comment replies.
private enum SyntaxHighlighter {
    private static let keywords: Set<String> = [
        "func", "let", "var", "struct", "class", "enum", "protocol", "extension", "actor",
        "import", "return", "if", "else", "switch", "case", "default", "for", "while", "guard",
        "async", "await", "try", "catch", "throw", "throws", "private", "public", "internal",
        "static", "final", "override", "init", "self", "nil", "true", "false", "in", "where",
        "const", "function", "export", "from", "interface", "type", "new", "null", "undefined",
        "def", "lambda", "with", "as", "pass", "yield", "None", "True", "False", "and", "or", "not",
        "fn", "pub", "mut", "impl", "match", "use", "mod", "package", "go", "defer", "chan",
        "SELECT", "FROM", "WHERE", "INSERT", "INTO", "UPDATE", "DELETE", "CREATE", "TABLE",
        "JOIN", "LEFT", "RIGHT", "INNER", "ON", "GROUP", "BY", "ORDER", "LIMIT", "AS", "AND", "OR",
    ]

    static func highlight(_ code: String, language: String?) -> AttributedString {
        var result = AttributedString(code)
        result.foregroundColor = .primary
        let lang = (language ?? "").lowercased()
        let isJSON = lang == "json"
        let isHashComment = ["python", "py", "bash", "sh", "zsh", "yaml", "yml", "ruby", "rb", "toml"].contains(lang)

        // Tokenize line by line for predictable performance and clean comments.
        let ns = code as NSString
        var lineStart = 0
        while lineStart < ns.length {
            let lineRange = ns.lineRange(for: NSRange(location: lineStart, length: 0))
            let line = ns.substring(with: lineRange)
            highlightLine(line, offset: lineRange.location, isJSON: isJSON, isHashComment: isHashComment, in: &result, full: code)
            lineStart = NSMaxRange(lineRange)
        }
        return result
    }

    private static func highlightLine(_ line: String, offset: Int, isJSON: Bool, isHashComment: Bool,
                                      in result: inout AttributedString, full: String) {
        let chars = Array(line.utf16)
        var i = 0

        func color(_ localStart: Int, _ localEnd: Int, _ color: Color, bold: Bool = false) {
            guard localEnd > localStart else { return }
            let nsRange = NSRange(location: offset + localStart, length: localEnd - localStart)
            guard let swiftRange = Range(nsRange, in: full),
                  let attrRange = Range(swiftRange, in: result) else { return }
            result[attrRange].foregroundColor = color
            if bold { result[attrRange].font = .system(.caption, design: .monospaced).weight(.semibold) }
        }

        while i < chars.count {
            let c = chars[i]
            // Line comments: // or # or --
            if (c == 47 && i + 1 < chars.count && chars[i + 1] == 47)
                || (isHashComment && c == 35)
                || (c == 45 && i + 1 < chars.count && chars[i + 1] == 45) {
                color(i, chars.count, .secondary)
                return
            }
            // Strings: "...", '...', `...`
            if c == 34 || c == 39 || c == 96 {
                let quote = c
                let start = i
                i += 1
                while i < chars.count {
                    if chars[i] == 92 { i += 2; continue } // escape
                    if chars[i] == quote { i += 1; break }
                    i += 1
                }
                // JSON key vs string value
                var j = i
                while j < chars.count && (chars[j] == 32 || chars[j] == 9) { j += 1 }
                if isJSON && j < chars.count && chars[j] == 58 { // ':'
                    color(start, i, .indigo)
                } else {
                    color(start, i, .orange)
                }
                continue
            }
            // Numbers
            if c >= 48 && c <= 57 {
                let start = i
                while i < chars.count && ((chars[i] >= 48 && chars[i] <= 57) || chars[i] == 46) { i += 1 }
                color(start, i, .blue)
                continue
            }
            // Identifiers / Keywords / Types
            if (c >= 65 && c <= 90) || (c >= 97 && c <= 122) || c == 95 || c == 64 {
                let start = i
                i += 1
                while i < chars.count && ((chars[i] >= 65 && chars[i] <= 90) || (chars[i] >= 97 && chars[i] <= 122)
                                          || (chars[i] >= 48 && chars[i] <= 57) || chars[i] == 95) {
                    i += 1
                }
                let word = String(decoding: chars[start..<i], as: UTF16.self)
                if word.hasPrefix("@") || keywords.contains(word) {
                    color(start, i, .purple, bold: true)
                } else if let first = word.first, first.isUppercase, word.count > 1 {
                    color(start, i, .teal)
                }
                continue
            }
            i += 1
        }
    }
}

// MARK: - Popover Controls

private struct PopoverIconButton: View {
    let systemImage: String
    let help: String
    var tint: Color? = nil
    let action: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(tint ?? (isHovered ? .primary : .secondary))
                .frame(width: 22, height: 22)
                .background(
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .fill(isHovered ? Color.primary.opacity(0.08) : .clear)
                )
                .contentShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
        }
        .buttonStyle(TactilePlainButtonStyle())
        .onHover { isHovered = $0 }
        .animation(.easeOut(duration: 0.12), value: isHovered)
        .help(help)
    }
}

private struct QuickIntentChip: View {
    let title: String
    let icon: String
    let isSelected: Bool
    let action: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            Label(title, systemImage: icon)
                .font(.caption)
                .fontWeight(isSelected ? .medium : .regular)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(
                    Capsule().fill(
                        isSelected
                            ? Color.accentColor.opacity(0.18)
                            : Color.primary.opacity(isHovered ? 0.10 : 0.06)
                    )
                )
                .overlay(
                    Capsule().strokeBorder(
                        isSelected ? Color.accentColor.opacity(0.35) : .clear,
                        lineWidth: 0.75
                    )
                )
                .foregroundStyle(isSelected ? Color.accentColor : Color.primary)
        }
        .buttonStyle(TactilePlainButtonStyle())
        .onHover { isHovered = $0 }
        .animation(.easeOut(duration: 0.12), value: isHovered)
    }
}

private struct CopyMessageButton: View {
    let text: String
    @State private var isHovered = false
    @State private var copied = false

    var body: some View {
        Button {
            let pb = NSPasteboard.general
            pb.clearContents()
            pb.setString(text, forType: .string)
            copied = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.4) { copied = false }
        } label: {
            Label(copied ? "Copied" : "Copy", systemImage: copied ? "checkmark" : "doc.on.doc")
                .font(.caption2)
                .foregroundStyle(copied ? Color.green : (isHovered ? .primary : .secondary))
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .fill(isHovered ? Color.primary.opacity(0.07) : .clear)
                )
        }
        .buttonStyle(TactilePlainButtonStyle())
        .onHover { isHovered = $0 }
        .help("Copy message text")
    }
}

private struct PinAsNoteButton: View {
    let action: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            Label("Pin as Note", systemImage: "pin")
                .font(.caption2)
                .foregroundStyle(isHovered ? .primary : .secondary)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .fill(isHovered ? Color.primary.opacity(0.07) : .clear)
                )
        }
        .buttonStyle(TactilePlainButtonStyle())
        .onHover { isHovered = $0 }
        .help("Insert this reply as a sticky note on the canvas")
    }
}

private struct TactilePlainButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.96 : 1)
            .animation(.easeOut(duration: 0.1), value: configuration.isPressed)
    }
}

/// Classic two-stroke diagonal grip for bottom-right corner resizing.
private struct ResizeGripShape: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: rect.minX + 1, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY + 1))
        path.move(to: CGPoint(x: rect.midX + 1, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.midY + 1))
        return path
    }
}
