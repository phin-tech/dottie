import SwiftUI
import DottieKit

/// Top bar shown in Design mode: multi-level drill-down breadcrumbs, comment controls, and agent handoff.
struct DesignBreadcrumbBar: View {
    @ObservedObject var document: DrawingDocument
    @ObservedObject var design: DesignModeState
    var fileURL: URL?
    var onBack: () -> Void
    var onForward: () -> Void
    var onSelectPage: (UUID) -> Void

    private var trailPages: [DottieDocument] {
        let ids = design.breadcrumbStack.isEmpty
            ? document.file.breadcrumbTrail(to: document.currentPageID)
            : design.breadcrumbStack
        let resolved = ids.compactMap { document.file.page($0) }
        return resolved.isEmpty ? [document.page] : resolved
    }

    private var resolvedCount: Int {
        design.threads.filter { $0.status == .resolved }.count
    }

    var body: some View {
        HStack(spacing: 8) {
            HStack(spacing: 2) {
                IconButton("chevron.left", help: "Back (⌘[)") { onBack() }
                IconButton("chevron.right", help: "Forward (⌘])") { onForward() }
            }

            BarDivider()

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 3) {
                    ForEach(Array(trailPages.enumerated()), id: \.element.id) { idx, page in
                        if idx > 0 {
                            Image(systemName: "chevron.right")
                                .font(.system(size: 9, weight: .semibold))
                                .foregroundStyle(.tertiary)
                                .padding(.horizontal, 1)
                        }
                        BreadcrumbSegmentButton(
                            title: page.name,
                            isCurrent: page.id == document.currentPageID
                        ) {
                            onSelectPage(page.id)
                        }
                    }
                }
                .padding(.vertical, 2)
            }

            Spacer(minLength: 8)

            if design.isSending {
                HStack(spacing: 6) {
                    ProgressView()
                        .controlSize(.mini)
                    Text("Sending to agent…")
                        .font(.caption)
                        .fontWeight(.medium)
                        .foregroundStyle(Color.accentColor)
                        .lineLimit(1)
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 3)
                .background(Color.accentColor.opacity(0.12), in: Capsule())
                .transition(.opacity.combined(with: .scale(scale: 0.96)))
            } else if let banner = design.statusBanner {
                HStack(spacing: 5) {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.caption2)
                        .foregroundStyle(Color.accentColor)
                    Text(banner)
                        .font(.caption)
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(Color.primary.opacity(0.06), in: Capsule())
                .transition(.opacity.combined(with: .scale(scale: 0.96)))
            } else if design.agentListening {
                AgentListeningBadge()
                    .transition(.opacity)
            }

            BarDivider()

            Toggle(isOn: $design.commentArmed) {
                Label("Comment", systemImage: "bubble.left.and.text.bubble.right")
            }
            .toggleStyle(.button)
            .tint(.accentColor)
            .help("Click any shape or canvas point to drop a comment (C)")

            Toggle(isOn: $design.lassoArmed) {
                Label("Lasso", systemImage: "lasso")
            }
            .toggleStyle(.button)
            .tint(.accentColor)
            .help("Draw a freehand loop around shapes to comment on them (L)")

            Toggle(isOn: $design.showResolved) {
                Image(systemName: design.showResolved ? "checkmark.circle.fill" : "checkmark.circle")
            }
            .toggleStyle(.button)
            .help(resolvedTooltip)

            let pendingCount = design.unsubmittedOpenThreads.count
            Button {
                design.submitAll(fileURL: fileURL)
            } label: {
                HStack(spacing: 4) {
                    if design.isSending {
                        ProgressView()
                            .controlSize(.mini)
                        Text("Sending…")
                    } else {
                        Image(systemName: "paperplane.fill")
                            .font(.caption2)
                        Text(pendingCount > 0 ? "Send (\(pendingCount))" : "Send")
                            .monospacedDigit()
                    }
                }
            }
            .buttonStyle(.borderedProminent)
            .disabled(pendingCount == 0 && !design.isSending)
            .help(design.agentListening
                  ? "Send pending comments to the listening terminal agent"
                  : "Queue pending comments and copy a prompt for your terminal agent")

            IconButton("doc.on.doc", help: "Copy agent prompt for open comments to clipboard") {
                design.copyPromptToPasteboard(fileURL: fileURL)
            }

            let qCount = design.agentQuestions.count
            let totalCount = design.openThreads.count
            let drawerOpen = design.showThreadsDrawer
            Toggle(isOn: Binding(
                get: { design.showThreadsDrawer },
                set: { next in withAnimation(.snappy(duration: 0.18)) { design.showThreadsDrawer = next } }
            )) {
                HStack(spacing: 4) {
                    Image(systemName: "sidebar.trailing")
                    if qCount > 0 {
                        Text("\(qCount) Q")
                            .font(.caption2.weight(.semibold))
                            .monospacedDigit()
                            .foregroundStyle(drawerOpen ? Color.white : Color.purple)
                    } else if totalCount > 0 {
                        Text("\(totalCount)")
                            .font(.caption2.weight(.semibold))
                            .monospacedDigit()
                            .foregroundStyle(drawerOpen ? Color.white.opacity(0.9) : Color.secondary)
                    }
                }
            }
            .toggleStyle(.button)
            .help(design.showThreadsDrawer ? "Hide Threads & Questions list" : "Show running list of Threads & Questions")
        }
        .padding(.horizontal, 12)
        .frame(height: 36)
        .controlSize(.small)
        .background(.bar)
        .animation(.easeOut(duration: 0.16), value: design.statusBanner)
        .animation(.easeOut(duration: 0.16), value: design.agentListening)
    }

    private var resolvedTooltip: String {
        if resolvedCount == 0 {
            return design.showResolved ? "Hide resolved comments" : "Show resolved comments"
        }
        let noun = resolvedCount == 1 ? "resolved comment" : "resolved comments"
        return design.showResolved ? "Hide \(resolvedCount) \(noun)" : "Show \(resolvedCount) \(noun)"
    }
}

private struct BreadcrumbSegmentButton: View {
    let title: String
    let isCurrent: Bool
    let action: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.callout)
                .fontWeight(isCurrent ? .semibold : .regular)
                .foregroundStyle(isCurrent ? .primary : (isHovered ? .primary : .secondary))
                .lineLimit(1)
                .padding(.horizontal, 6)
                .padding(.vertical, 3)
                .background(
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .fill(backgroundColor)
                )
                .contentShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .animation(.easeOut(duration: 0.12), value: isHovered)
        .help(isCurrent ? title : "Jump to \(title)")
    }

    private var backgroundColor: Color {
        if isCurrent { return Color.accentColor.opacity(0.13) }
        return isHovered ? Color.primary.opacity(0.07) : .clear
    }
}

private struct AgentListeningBadge: View {
    @State private var pulsing = false

    var body: some View {
        HStack(spacing: 6) {
            ZStack {
                Circle()
                    .fill(Color.green.opacity(0.28))
                    .frame(width: 11, height: 11)
                    .scaleEffect(pulsing ? 1.15 : 0.8)
                    .opacity(pulsing ? 0.35 : 0.85)
                Circle()
                    .fill(Color.green)
                    .frame(width: 6, height: 6)
            }
            Text("Agent listening")
                .font(.caption)
                .fontWeight(.medium)
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background(Color.green.opacity(0.09), in: Capsule())
        .overlay(Capsule().strokeBorder(Color.green.opacity(0.22), lineWidth: 0.5))
        .help("A terminal agent is actively listening for submitted comments")
        .onAppear {
            withAnimation(.easeInOut(duration: 1.4).repeatForever(autoreverses: true)) {
                pulsing = true
            }
        }
    }
}
