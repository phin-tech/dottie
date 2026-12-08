import SwiftUI
import DottieKit

/// Floating bottom-left page dock over the canvas. Click a tab to show a page, double-click to rename,
/// drag to reorder. Uses concentric frosted-glass chrome so the canvas bleeds edge-to-edge.
struct FloatingPageDock: View {
    @ObservedObject var document: DrawingDocument
    var undoManager: UndoManager?
    var onOpenOverview: () -> Void = {}

    @State private var renaming: UUID?
    @State private var draft = ""
    @State private var hoveredPage: UUID?
    @State private var previewPageID: UUID?
    @State private var hoverTask: Task<Void, Never>?
    @FocusState private var fieldFocused: Bool
    @Namespace private var activeTab

    private static let dragPrefix = "dottie-page:"

    private var tabsRow: some View {
        HStack(spacing: 3) {
            ForEach(document.file.pages) { page in tab(page).id(page.id) }
        }
    }

    var body: some View {
        HStack(spacing: 3) {
            ViewThatFits(in: .horizontal) {
                tabsRow
                ScrollViewReader { scroller in
                    ScrollView(.horizontal, showsIndicators: false) {
                        tabsRow
                    }
                    .onChange(of: document.currentPageID) { _, id in
                        withAnimation(.spring(duration: 0.24, bounce: 0.1)) { scroller.scrollTo(id) }
                    }
                }
            }
            IconButton("plus", help: "New Page (⌥⌘N)") { document.addPage(undoManager: undoManager) }
            IconButton("square.grid.2x2", help: "Page Overview (⇧⌘P)", action: onOpenOverview)
        }
        .padding(4)
        .floatingChrome(cornerRadius: 12)
        .overlay(alignment: .topLeading) {
            if document.file.pages.count > 1,
               let id = previewPageID,
               let page = document.file.page(id) {
                PageThumbnailCard(page: page, isCurrent: id == document.currentPageID)
                    .offset(y: -128)
                    .allowsHitTesting(false)
                    .transition(.opacity.combined(with: .scale(scale: 0.94, anchor: .bottomLeading)))
            }
        }
        .animation(.spring(duration: 0.18, bounce: 0.08), value: previewPageID)
        .onChange(of: document.renamingPage) { _, id in
            guard let id, let page = document.file.page(id) else { return }
            document.renamingPage = nil
            beginRename(page)
        }
    }

    @ViewBuilder
    private func tab(_ page: DottieDocument) -> some View {
        let current = page.id == document.currentPageID
        let hovered = hoveredPage == page.id
        Group {
            if renaming == page.id {
                TextField("Page", text: $draft)
                    .textFieldStyle(.plain)
                    .focused($fieldFocused)
                    .frame(width: max(60, CGFloat(draft.count) * 7.5))
                    .onSubmit { finishRename() }
                    .onExitCommand { renaming = nil }
                    .onChange(of: fieldFocused) { _, now in if !now { finishRename() } }
            } else {
                Text(page.name).lineLimit(1)
            }
        }
        .font(.callout.weight(current ? .medium : .regular))
        .padding(.horizontal, 10)
        .padding(.vertical, 4)
        .foregroundStyle(current ? .primary : .secondary)
        .background {
            if current {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Color.accentColor.opacity(0.16))
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(Color.accentColor.opacity(0.26), lineWidth: 0.5)
                    )
                    .matchedGeometryEffect(id: "activePageTab", in: activeTab)
            } else if hovered {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Color.primary.opacity(0.06))
            }
        }
        .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .onHover { inside in
            hoveredPage = inside ? page.id : (hoveredPage == page.id ? nil : hoveredPage)
            hoverTask?.cancel()
            if inside && document.file.pages.count > 1 {
                hoverTask = Task {
                    try? await Task.sleep(for: .milliseconds(220))
                    guard !Task.isCancelled else { return }
                    await MainActor.run {
                        if hoveredPage == page.id { previewPageID = page.id }
                    }
                }
            } else if previewPageID == page.id {
                previewPageID = nil
            }
        }
        .onTapGesture(count: 2) { beginRename(page) }
        .simultaneousGesture(TapGesture().onEnded {
            withAnimation(.spring(duration: 0.24, bounce: 0.1)) {
                document.currentPageID = page.id
            }
        })
        .draggable(Self.dragPrefix + page.id.uuidString)
        .dropDestination(for: String.self) { items, _ in
            guard let s = items.first, s.hasPrefix(Self.dragPrefix),
                  let dragged = UUID(uuidString: String(s.dropFirst(Self.dragPrefix.count))), dragged != page.id,
                  let to = document.file.index(of: page.id) else { return false }
            document.movePage(dragged, to: to, undoManager: undoManager)
            return true
        }
        .contextMenu {
            Button("Rename…") { beginRename(page) }
            Button("Duplicate") { document.duplicatePage(page.id, undoManager: undoManager) }
            Button("New Page After") { document.currentPageID = page.id; document.addPage(undoManager: undoManager) }
            Divider()
            let i = document.file.index(of: page.id) ?? 0
            Button("Move Left") { document.movePage(page.id, to: i - 1, undoManager: undoManager) }.disabled(i == 0)
            Button("Move Right") { document.movePage(page.id, to: i + 1, undoManager: undoManager) }
                .disabled(i == document.file.pages.count - 1)
            Divider()
            Button("Delete Page") { document.deletePage(page.id, undoManager: undoManager) }
                .disabled(document.file.pages.count < 2)
        }
        .help(page.name)
    }

    private func beginRename(_ page: DottieDocument) {
        document.currentPageID = page.id
        draft = page.name
        renaming = page.id
        DispatchQueue.main.async { fieldFocused = true }
    }

    private func finishRename() {
        guard let id = renaming else { return }
        renaming = nil
        document.renamePage(id, to: draft, undoManager: undoManager)
    }
}

/// Miniature live vector preview card shown above a hovered page tab in multi-page drawings.
private struct PageThumbnailCard: View {
    var page: DottieDocument
    var isCurrent: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            PageVectorPreview(page: page, cornerRadius: 6)
                .frame(width: 156, height: 92)

            HStack {
                Text(page.name)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(isCurrent ? Color.accentColor : .primary)
                    .lineLimit(1)
                Spacer(minLength: 6)
                Text(page.elements.isEmpty ? "Empty" : "\(page.elements.count)")
                    .font(.caption2)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 2)
        }
        .padding(6)
        .floatingChrome(cornerRadius: 10)
    }
}

/// Floating bottom-right navigation & canvas status pill: selection count, grid/snapping popover,
/// minimap toggle, and interactive zoom controls.
struct FloatingViewportControls: View {
    var selectionSummary: String? = nil
    var zoom: CGFloat = 1
    @Binding var showMinimap: Bool
    var onZoomIn: () -> Void = {}
    var onZoomOut: () -> Void = {}
    var onZoomActual: () -> Void = {}
    var onZoomToFit: () -> Void = {}
    var onSetZoom: (CGFloat) -> Void = { _ in }

    @State private var showGridPopover = false
    @AppStorage(Pref.showGrid) private var showGrid = true
    @AppStorage(Pref.gridStyle) private var gridStyleRaw = CanvasGridStyle.dots.rawValue
    @AppStorage(Pref.paperGrain) private var paperGrain = false
    @AppStorage(Pref.snapToGrid) private var snapToGrid = false
    @AppStorage(Pref.gridSize) private var gridSize = Pref.gridSizeDefault
    @AppStorage(Pref.snapToObjects) private var snapToObjects = true
    @AppStorage(Pref.showRulers) private var showRulers = false

    private static let zoomPresets: [CGFloat] = [0.5, 0.75, 1.0, 1.5, 2.0]

    var body: some View {
        HStack(spacing: 4) {
            if let summary = selectionSummary {
                Text(summary)
                    .font(.caption.weight(.medium))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .padding(.horizontal, 6)
                BarDivider()
            }

            gridControl

            IconButton("map", help: showMinimap ? "Hide Minimap (⌥⌘M)" : "Show Minimap (⌥⌘M)", isActive: showMinimap) {
                withAnimation(.spring(duration: 0.24, bounce: 0.1)) {
                    showMinimap.toggle()
                }
            }

            BarDivider()

            zoomControl
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 4)
        .floatingChrome(cornerRadius: 12)
    }

    private var gridControl: some View {
        IconButton("grid", help: "Grid, Snapping & Rulers", isActive: showGrid || snapToGrid) {
            showGridPopover.toggle()
        }
        .popover(isPresented: $showGridPopover, arrowEdge: .top) {
            VStack(alignment: .leading, spacing: 10) {
                Text("Canvas Guides")
                    .font(.caption)
                    .fontWeight(.semibold)
                    .foregroundStyle(.secondary)
                    .textCase(.uppercase)
                Toggle("Show grid", isOn: $showGrid)
                if showGrid {
                    Picker("Style", selection: $gridStyleRaw) {
                        ForEach(CanvasGridStyle.allCases) { style in
                            Text(style.label).tag(style.rawValue)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                }
                Toggle("Subtle paper grain", isOn: $paperGrain)
                Divider()
                Toggle("Snap to grid", isOn: $snapToGrid)
                Stepper(value: $gridSize, in: 4...100, step: 2) {
                    HStack {
                        Text("Grid size")
                        Spacer()
                        Text("\(Int(gridSize)) pt")
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                }
                .disabled(!showGrid && !snapToGrid)
                Divider()
                Toggle("Snap to other shapes", isOn: $snapToObjects)
                Toggle("Show rulers & guides", isOn: $showRulers)
            }
            .controlSize(.small)
            .padding(12)
            .frame(width: 220)
        }
    }

    private var zoomControl: some View {
        HStack(spacing: 2) {
            IconButton("minus", help: "Zoom Out (⌘-)", action: onZoomOut)
            Menu {
                Button("Zoom to Fit (⌘9)", action: onZoomToFit)
                Button("Actual Size (⌘0)", action: onZoomActual)
                Divider()
                ForEach(Self.zoomPresets, id: \.self) { level in
                    Button("\(Int((level * 100).rounded()))%") { onSetZoom(level) }
                }
            } label: {
                Text("\(Int((zoom * 100).rounded()))%")
                    .font(.caption)
                    .fontWeight(.medium)
                    .monospacedDigit()
                    .foregroundStyle(.primary)
                    .frame(minWidth: 42)
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("Zoom level")
            IconButton("plus", help: "Zoom In (⌘+)", action: onZoomIn)
        }
    }
}
