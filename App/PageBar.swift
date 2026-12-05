import SwiftUI
import DottieKit

/// The page tabs and canvas status strip under the canvas. Click a tab to show a page, double-click to rename,
/// drag to reorder; the right side offers grid/snapping controls and interactive zoom.
struct PageBar: View {
    @ObservedObject var document: DrawingDocument
    var undoManager: UndoManager?
    var selectionSummary: String? = nil
    var zoom: CGFloat = 1
    var onZoomIn: () -> Void = {}
    var onZoomOut: () -> Void = {}
    var onZoomActual: () -> Void = {}
    var onZoomToFit: () -> Void = {}
    var onSetZoom: (CGFloat) -> Void = { _ in }

    @State private var renaming: UUID?
    @State private var draft = ""
    @State private var hoveredPage: UUID?
    @State private var showGridPopover = false
    @FocusState private var fieldFocused: Bool

    @AppStorage(Pref.showGrid) private var showGrid = true
    @AppStorage(Pref.snapToGrid) private var snapToGrid = false
    @AppStorage(Pref.gridSize) private var gridSize = Pref.gridSizeDefault
    @AppStorage(Pref.snapToObjects) private var snapToObjects = true
    @AppStorage(Pref.showRulers) private var showRulers = false

    private static let dragPrefix = "dottie-page:"
    private static let zoomPresets: [CGFloat] = [0.5, 0.75, 1.0, 1.5, 2.0]

    var body: some View {
        HStack(spacing: 6) {
            ScrollViewReader { scroller in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 3) {
                        ForEach(document.file.pages) { page in tab(page).id(page.id) }
                        IconButton("plus", help: "New Page (⌥⌘N)") { document.addPage(undoManager: undoManager) }
                            .padding(.leading, 2)
                    }
                    .padding(.horizontal, 6)
                }
                .onChange(of: document.currentPageID) { _, id in withAnimation { scroller.scrollTo(id) } }
            }

            Spacer(minLength: 8)

            if let summary = selectionSummary {
                Text(summary)
                    .font(.caption)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                BarDivider()
            }

            gridControl

            BarDivider()

            zoomControl
        }
        .padding(.trailing, 8)
        .frame(height: 30)
        .background(.bar)
        .onChange(of: document.renamingPage) { _, id in
            guard let id, let page = document.file.page(id) else { return }
            document.renamingPage = nil
            beginRename(page)
        }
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
                Toggle("Show dot grid", isOn: $showGrid)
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
        .font(.callout)
        .padding(.horizontal, 10)
        .padding(.vertical, 4)
        .foregroundStyle(current ? .primary : .secondary)
        .background(
            RoundedRectangle(cornerRadius: 5)
                .fill(current ? Color.accentColor.opacity(0.18) : (hovered ? Color.primary.opacity(0.06) : .clear))
        )
        .contentShape(Rectangle())
        .onHover { hoveredPage = $0 ? page.id : (hoveredPage == page.id ? nil : hoveredPage) }
        .onTapGesture(count: 2) { beginRename(page) }
        .simultaneousGesture(TapGesture().onEnded { document.currentPageID = page.id })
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
