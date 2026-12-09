import SwiftUI
import TipKit
import DottieKit
import TypecaseAgentKit
import UniformTypeIdentifiers

struct ContentView: View {
    @ObservedObject var document: DrawingDocument
    var fileURL: URL?
    @Environment(\.undoManager) var undoManager
    @Environment(\.controlActiveState) private var activeState
    @State private var tool: Tool = .select
    @State var selection: Set<UUID> = []
    @State private var newStyle = Style()
    @State private var newRouting: Routing = .straight
    @AppStorage(Pref.newStyle) private var storedStyle = ""
    @AppStorage(Pref.routing) private var prefRouting = Pref.routingDefault
    @State private var showInspector = true
    @State var showLibrary = false
    @State var showAgentPanel = false
    @State var canvasMode: CanvasMode = .edit
    @State private var savedShowInspector = true
    @State private var savedShowLibrary = false
    @StateObject private var designState = DesignModeState()
    @StateObject private var agentHost = AgentHost.dottie()
    @State private var viewportPan: CGPoint = .zero
    @State private var viewportZoom: CGFloat = 1
    @State private var canvasInteracting = false
    @State private var designPopoverSize: CGSize = DesignThreadPopover.compactSize
    @State private var designPopoverOffset: CGSize = .zero
    @State var showCommandPalette = false
    @State var showPageOverview = false
    @State var showOnboarding = false
    @AppStorage(Pref.hasCompletedOnboarding) private var hasCompletedOnboarding = false
    @AppStorage(Pref.showRulers) private var showRulers = false
    @AppStorage(Pref.showGrid) private var showGrid = true
    @AppStorage(Pref.gridStyle) private var gridStyleRaw = CanvasGridStyle.dots.rawValue
    @AppStorage(Pref.paperGrain) private var paperGrain = false
    @AppStorage(Pref.showMinimap) private var showMinimap = true
    @State private var activeLayer: UUID?
    @State private var placeRequest: PlaceRequest?
    @State private var jumpRequest: JumpRequest?
    @State private var zoomRequest: ZoomRequest?
    @State private var flashRequest: FlashRequest?
    @State private var canvasZoom: CGFloat = 1
    @SceneStorage("sidebarTab") private var sidebarTab: SidebarTab = .style
    @SceneStorage("structureSubtab") private var structureSubtab: StructureSubtab = .layers
    /// The posed frame, kept between renders and shared by the context bar and the inspector: every control's
    /// binding reads it, so resolving it each time would cost a full resolve per control.
    @State private var frameCache = FrameCache()
    @Environment(\.colorScheme) private var colorScheme
    @State var showScriptConsole = false
    @State var scriptOutput = ""
    @State var scriptRunning = false
    @AppStorage(Pref.scriptSource) var scriptSource = ""
    /// Seconds into the page's animation while previewing it (see `TimelinePanel`); nil while editing.
    @State var playhead: Double?
    /// Playing through the animation; when paused with a playhead, edits on the canvas pose that frame.
    @State var playing = false
    /// The key picked in the timeline, if any.
    @State var selectedKey: KeyRef?
    /// The timeline's timing popover is open.
    @State var editingTiming = false
    /// An extension command whose parameter form is open.
    @State var pendingCommand: PendingCommand?
    /// A custom MCP tool script whose parameter / run sheet is open.
    @State private var pendingCustomTool: CustomToolDefinition?
    @ObservedObject private var host = ExtensionHost.shared
    @ObservedObject private var customToolHost = CustomToolHost.shared

    var body: some View {
        HStack(spacing: 0) {
            if showLibrary {
                VStack(spacing: 0) {
                    HStack {
                        Label("Library", systemImage: "books.vertical")
                            .font(.callout)
                            .fontWeight(.semibold)
                        Spacer()
                        IconButton("xmark", help: "Hide Library (⌥⌘L)") {
                            withAnimation(.snappy(duration: 0.18)) { showLibrary = false }
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    Divider()
                    LibraryPanel(document: document, selection: selection, place: { item, keep in
                        placeRequest = PlaceRequest(source: .stencil(item, keepOriginalColors: keep))
                    }, placeExtension: { extensionID, shape in
                        placeRequest = PlaceRequest(source: .extensionShape(extensionID: extensionID, shape: shape))
                    })
                }
                .frame(width: 236)
                .background(.bar)
                Divider()
            }
            VStack(spacing: 0) {
                if let id = document.editingSymbol, let symbol = document.page.symbolIndex[id] {
                    SymbolBar(pageName: document.page.name, symbolName: symbol.name,
                              instances: document.page.elements.filter { $0.symbol == id }.count) {
                        document.editingSymbol = nil
                    }
                    Divider()
                }
                if canvasMode == .design {
                    DesignBreadcrumbBar(
                        document: document,
                        design: designState,
                        fileURL: fileURL,
                        onBack: { NSApp.sendAction(#selector(CanvasNSView.jumpBack(_:)), to: nil, from: nil) },
                        onForward: { NSApp.sendAction(#selector(CanvasNSView.jumpForward(_:)), to: nil, from: nil) },
                        onSelectPage: { pid in
                            document.currentPageID = pid
                            designState.syncBreadcrumb(for: pid, in: document.file)
                            designState.dismissPopover()
                        }
                    )
                } else {
                    ContextBar(document: document, style: selectionStyle, tool: tool, undoManager: undoManager,
                               styleInspectorVisible: showInspector && sidebarTab == .style,
                               actions: editorActions,
                               onResetStyle: resetNewStyle,
                               onOpenPalette: { showCommandPalette = true })
                }
                Divider()
                GeometryReader { geo in
                    ZStack(alignment: .topLeading) {
                        CanvasView(document: document, tool: $tool, selection: $selection, style: newStyle, routing: newRouting,
                                   activeLayerID: activeLayer, placeRequest: $placeRequest, showRulers: showRulers,
                                   showGrid: showGrid,
                                   gridStyle: CanvasGridStyle(rawValue: gridStyleRaw) ?? .dots,
                                   paperGrain: paperGrain,
                                   jumpRequest: $jumpRequest, zoomRequest: $zoomRequest,
                                   flashRequest: flashRequest,
                                   onZoomChange: { canvasZoom = $0 },
                                   onViewportChange: { pan, zoom in
                                       viewportPan = pan
                                       viewportZoom = zoom
                                   },
                                   onInteractionChange: { active in
                                       canvasInteracting = active
                                   },
                                   canvasMode: canvasMode,
                                   designCommentArmed: designState.commentArmed,
                                   designLassoArmed: designState.lassoArmed,
                                   designThreads: designState.visibleThreads(on: document.currentPageID),
                                   activeDesignThreadID: designState.activeThreadID,
                                   onOpenDesignThread: { id in designState.openThread(id) },
                                   onStartDesignComment: { anchor, pt in
                                       designState.startDraft(anchor: anchor, fallbackPoint: pt, on: document.currentPageID)
                                   },
                                   onDismissDesignThread: { designState.dismissPopover() },
                                   onDesignDrillIn: { src, dst in
                                       designState.pushBreadcrumb(from: src, to: dst, in: document.file)
                                       designState.dismissPopover()
                                   },
                                   onToggleDesignCommentArmed: { designState.commentArmed.toggle() },
                                   onToggleDesignLassoArmed: { designState.lassoArmed.toggle() },
                                   onDesignMenuAction: handleDesignMenuAction,
                                   fileURL: fileURL,
                                   playhead: document.model.timeline == nil || !playing ? nil : playhead,
                                   pose: poseTime,
                                   onExitPreview: { playing = false; playhead = nil },
                                   editorActions: { editorActions(for: $0) })

                        if document.model.elements.isEmpty, playhead == nil, !canvasInteracting, document.editingSymbol == nil {
                            EmptyCanvasOverlay(
                                onInsertStarter: { starter in
                                    insertStarterDiagram(starter)
                                },
                                onAskAgent: {
                                    if canvasMode == .design {
                                        withAnimation(.snappy(duration: 0.18)) { designState.showThreadsDrawer = true }
                                    } else {
                                        withAnimation(.snappy(duration: 0.18)) { showAgentPanel = true }
                                    }
                                    agentHost.ensureReady()
                                }
                            )
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
                            .transition(.opacity.combined(with: .scale(scale: 0.97)))
                        }

                        if agentHost.isAnswering {
                            AgentPresencePill(agentName: agentHost.selectedHarness?.label ?? "Agent") {
                                if canvasMode == .design {
                                    withAnimation(.snappy(duration: 0.18)) { designState.showThreadsDrawer = true }
                                } else {
                                    withAnimation(.snappy(duration: 0.18)) { showAgentPanel = true }
                                }
                            }
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                            .padding(.top, 12)
                            .transition(.move(edge: .top).combined(with: .opacity))
                        }

                        if canvasMode == .edit, !selection.isEmpty, !canvasInteracting, !playing,
                           let viewRect = selectionViewRect(in: geo.size) {
                            let pillX = min(max(viewRect.midX, 148), max(148, geo.size.width - 148))
                            let aboveY = viewRect.minY - 32
                            let belowY = viewRect.maxY + 34
                            let rawY = aboveY >= 28 ? aboveY : belowY
                            let pillY = min(max(rawY, 28), max(28, geo.size.height - 68))
                            SelectionPill(
                                document: document,
                                style: selectionStyle,
                                actions: editorActions,
                                onAskAgent: {
                                    withAnimation(.snappy(duration: 0.18)) { showAgentPanel = true }
                                    agentHost.ensureReady()
                                }
                            )
                            .position(x: pillX, y: pillY)
                            .transition(.opacity.combined(with: .scale(scale: 0.94)))
                        }

                        if canvasMode == .design, let anchorPt = designPopoverAnchorPoint {
                            let viewPt = CGPoint(x: anchorPt.x * viewportZoom + viewportPan.x,
                                                 y: anchorPt.y * viewportZoom + viewportPan.y)
                            let maxW = max(DesignThreadPopover.minSize.width, geo.size.width - 32)
                            let maxH = max(DesignThreadPopover.minSize.height, geo.size.height - 32)
                            let cardW = min(max(designPopoverSize.width, DesignThreadPopover.minSize.width), maxW)
                            let cardH = min(max(designPopoverSize.height, DesignThreadPopover.minSize.height), maxH)
                            let baseX = min(max(viewPt.x + 18, 16), max(16, geo.size.width - cardW - 16))
                            let baseY = min(max(viewPt.y - 16, 16), max(16, geo.size.height - cardH - 16))
                            let x = min(max(baseX + designPopoverOffset.width, 8), max(8, geo.size.width - cardW - 8))
                            let y = min(max(baseY + designPopoverOffset.height, 8), max(8, geo.size.height - cardH - 8))
                            DesignThreadPopover(
                                document: document,
                                design: designState,
                                fileURL: fileURL,
                                popoverSize: $designPopoverSize,
                                dragOffset: $designPopoverOffset,
                                maxSize: CGSize(width: maxW, height: maxH),
                                undoManager: undoManager,
                                onJumpToPage: { pid in document.currentPageID = pid }
                            )
                            .offset(x: x, y: y)
                            .transition(.opacity.combined(with: .scale(scale: 0.96, anchor: .topLeading)))
                        }

                        if canvasMode == .design || showAgentPanel, let note = designState.activeNotification {
                            HStack(spacing: 8) {
                                Image(systemName: note.icon)
                                    .font(.callout)
                                    .foregroundStyle(note.tint)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(note.title)
                                        .font(.caption)
                                        .fontWeight(.semibold)
                                        .foregroundStyle(.primary)
                                        .lineLimit(1)
                                    if let detail = note.detail, !detail.isEmpty {
                                        Text(detail)
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                    }
                                }
                                if let actionTitle = note.actionTitle {
                                    Button(actionTitle) {
                                        if let pid = note.pageID, document.file.index(of: pid) != nil {
                                            document.currentPageID = pid
                                            designState.syncBreadcrumb(for: pid, in: document.file)
                                        }
                                        if canvasMode == .design, let tid = note.threadID {
                                            designState.openThread(tid)
                                        }
                                        designState.dismissNotification()
                                    }
                                    .buttonStyle(.borderedProminent)
                                    .controlSize(.mini)
                                }
                                Button {
                                    designState.dismissNotification()
                                } label: {
                                    Image(systemName: "xmark")
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                                .buttonStyle(.plain)
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                            .frame(maxWidth: 360)
                            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .strokeBorder(note.tint.opacity(0.28), lineWidth: 1)
                            )
                            .shadow(color: .black.opacity(0.14), radius: 12, y: 4)
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                            .padding(.top, 12)
                            .padding(.trailing, 14)
                            .transition(.move(edge: .top).combined(with: .opacity))
                        }

                        VStack(alignment: .trailing, spacing: 8) {
                            if showMinimap && !document.model.elements.isEmpty {
                                CanvasMinimap(
                                    model: selectionStyle.shown,
                                    selection: selection,
                                    viewportPan: viewportPan,
                                    viewportZoom: viewportZoom,
                                    viewportSize: geo.size,
                                    canvasMode: canvasMode,
                                    designThreads: designState.visibleThreads(on: document.currentPageID),
                                    activeDesignThreadID: designState.activeThreadID,
                                    onPanTo: { pt in
                                        zoomRequest = ZoomRequest(action: .centerOn(pt))
                                    }
                                )
                                .transition(.opacity.combined(with: .scale(scale: 0.92, anchor: .bottomTrailing)))
                            }
                            HStack(alignment: .bottom, spacing: 8) {
                                FloatingPageDock(document: document, undoManager: undoManager) {
                                    withAnimation(.spring(duration: 0.22, bounce: 0.08)) { showPageOverview.toggle() }
                                }
                                Spacer(minLength: 8)
                                FloatingViewportControls(
                                    selectionSummary: selectionSummary,
                                    zoom: canvasZoom,
                                    showMinimap: $showMinimap,
                                    onZoomIn: { zoomRequest = ZoomRequest(action: .zoomIn) },
                                    onZoomOut: { zoomRequest = ZoomRequest(action: .zoomOut) },
                                    onZoomActual: { zoomRequest = ZoomRequest(action: .actualSize) },
                                    onZoomToFit: { zoomRequest = ZoomRequest(action: .zoomToFit) },
                                    onSetZoom: { zoomRequest = ZoomRequest(action: .set($0)) }
                                )
                                .fixedSize()
                            }
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                        .padding(.horizontal, 12)
                        .padding(.bottom, 12)
                    }
                    .animation(.snappy(duration: 0.22), value: designState.activeNotification?.id)
                    .animation(.spring(duration: 0.22, bounce: 0.10), value: showMinimap)
                    .animation(.spring(duration: 0.18, bounce: 0.08), value: canvasInteracting)
                    .animation(.spring(duration: 0.20, bounce: 0.08), value: selection)
                    .animation(.spring(duration: 0.24, bounce: 0.08), value: document.model.elements.isEmpty)
                    .animation(.spring(duration: 0.22, bounce: 0.08), value: agentHost.isAnswering)
                }
                if document.model.timeline != nil {
                    Divider()
                    TimelinePanel(page: document.model, playhead: $playhead, playing: $playing, selectedKey: $selectedKey,
                                  editingTiming: $editingTiming,
                                  onSelect: { id in
                                      playing = false
                                      selection = [id]
                                  },
                                  onEdit: { name, change in editTimeline(name, change) },
                                  onRenameScene: { t, name in
                                      var next = document.model
                                      next.renameScene(at: t, to: name)
                                      guard next != document.model else { return }
                                      document.commit(next, actionName: "Rename Scene", undoManager: undoManager)
                                  })
                }
            }
            if canvasMode == .design && designState.showThreadsDrawer {
                Divider()
                DesignThreadsSidebar(
                    document: document,
                    design: designState,
                    agentHost: agentHost,
                    fileURL: fileURL,
                    selectedSummary: selectionSummary,
                    selectedIDs: Array(selection),
                    onSelectThread: { thread in
                        if document.currentPageID != thread.pageID, document.file.index(of: thread.pageID) != nil {
                            document.currentPageID = thread.pageID
                            designState.syncBreadcrumb(for: thread.pageID, in: document.file)
                        }
                        if thread.status == .resolved && !designState.showResolved {
                            designState.showResolved = true
                        }
                        designState.openThread(thread.id)
                    },
                    onSelectPage: { pid in
                        guard document.file.index(of: pid) != nil else { return }
                        document.currentPageID = pid
                        designState.syncBreadcrumb(for: pid, in: document.file)
                    }
                )
                .transition(.move(edge: .trailing).combined(with: .opacity))
            } else if canvasMode == .edit && showAgentPanel {
                Divider()
                EditAgentSidebar(
                    document: document,
                    design: designState,
                    agentHost: agentHost,
                    fileURL: fileURL,
                    selectedSummary: selectionSummary,
                    selectedIDs: Array(selection),
                    onSelectPage: { pid in
                        guard document.file.index(of: pid) != nil else { return }
                        document.currentPageID = pid
                    },
                    onClose: {
                        withAnimation(.snappy(duration: 0.18)) { showAgentPanel = false }
                    }
                )
                .transition(.move(edge: .trailing).combined(with: .opacity))
            }
        }
            .frame(minWidth: 400)
            .overlay {
                if showCommandPalette {
                    ZStack(alignment: .top) {
                        Color.black.opacity(0.22)
                            .ignoresSafeArea()
                            .onTapGesture { showCommandPalette = false }
                        CommandPalette(actions: paletteActions) {
                            showCommandPalette = false
                        }
                        .padding(.top, 56)
                    }
                    .transition(.opacity)
                }
                if showPageOverview {
                    ZStack {
                        Color.black.opacity(0.28)
                            .ignoresSafeArea()
                            .onTapGesture {
                                withAnimation(.spring(duration: 0.20, bounce: 0.06)) { showPageOverview = false }
                            }
                        PageOverviewGrid(
                            document: document,
                            undoManager: undoManager,
                            onSelectPage: { pid in
                                document.currentPageID = pid
                                designState.syncBreadcrumb(for: pid, in: document.file)
                            },
                            onDismiss: {
                                withAnimation(.spring(duration: 0.20, bounce: 0.06)) { showPageOverview = false }
                            }
                        )
                        .padding(28)
                        .transition(.opacity.combined(with: .scale(scale: 0.95)))
                    }
                    .transition(.opacity)
                }
            }
            .animation(.easeOut(duration: 0.14), value: showCommandPalette)
            .animation(.spring(duration: 0.22, bounce: 0.08), value: showPageOverview)
            .onChange(of: showCommandPalette) { _, shown in
                if shown { customToolHost.reloadIfNeeded() }
            }
            .onChange(of: document.currentPageID) { _, newPage in
                // Keep only what is on the new page: a link picked on another page brings its sources back selected.
                selection = selection.intersection(document.model.elements.map(\.id))
                activeLayer = nil
                playing = false
                playhead = nil
                selectedKey = nil
                designState.syncBreadcrumb(for: newPage, in: document.file)
                if designState.activeThread?.pageID != newPage { designState.dismissPopover() }
            }
            .onChange(of: document.editingSymbol) { old, _ in
                // Into a symbol, or back out of one: nothing selected carries over, except the instance just left.
                selection = old.map { s in Set(document.model.elements.filter { $0.symbol == s }.prefix(1).map(\.id)) } ?? []
                activeLayer = nil
                playing = false
                playhead = nil
                selectedKey = nil
            }
            .onChange(of: document.model.timeline == nil) { _, gone in
                // Undo (or Remove Animation) took the timeline away: stop playing and posing.
                if gone { playing = false; playhead = nil; selectedKey = nil }
            }
            .inspector(isPresented: $showInspector) {
                VStack(spacing: 0) {
                    InspectorTabBar(selection: $sidebarTab)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 8)
                    Divider()
                    switch sidebarTab {
                    case .style, .behavior, .page:
                        Inspector(document: document, tab: sidebarTab, selection: selection, tool: tool, style: selectionStyle,
                                  activeLayer: $activeLayer, undoManager: undoManager, fileURL: fileURL,
                                  actions: editorActions,
                                  onResetStyle: resetNewStyle,
                                  onSelect: { selection = $0 }, onJump: { jumpRequest = JumpRequest(target: $0) },
                                  onOpenOutside: { OutsideLinks.open($0, from: fileURL) })
                    case .layers:
                        VStack(spacing: 0) {
                            Picker("Structure", selection: $structureSubtab) {
                                Text("Layers").tag(StructureSubtab.layers)
                                Text("Anchors").tag(StructureSubtab.anchors)
                            }
                            .pickerStyle(.segmented)
                            .labelsHidden()
                            .controlSize(.small)
                            .padding(.horizontal, 12)
                            .padding(.top, 10)
                            .padding(.bottom, 6)
                            if structureSubtab == .layers {
                                Inspector(document: document, tab: .layers, selection: selection, tool: tool, style: selectionStyle,
                                          activeLayer: $activeLayer, undoManager: undoManager, fileURL: fileURL,
                                          actions: editorActions,
                                          onResetStyle: resetNewStyle,
                                          onSelect: { selection = $0 }, onJump: { jumpRequest = JumpRequest(target: $0) },
                                          onOpenOutside: { OutsideLinks.open($0, from: fileURL) })
                            } else {
                                AnchorsPanel(document: document, fileURL: fileURL) { jumpRequest = JumpRequest(target: $0) }
                            }
                        }
                    }
                }
                .inspectorColumnWidth(min: 256, ideal: 274, max: 360)
            }
        .toolbar(id: "main") {
            ToolbarItem(id: "library", placement: .navigation) {
                Button {
                    withAnimation(.snappy(duration: 0.18)) { showLibrary.toggle() }
                } label: {
                    Label("Library", systemImage: "books.vertical")
                }
                .help(showLibrary ? "Hide Library (⌥⌘L)" : "Show Library (⌥⌘L)")
            }
            ToolbarItem(id: "mode", placement: .navigation) {
                Picker("Mode", selection: Binding(get: { canvasMode }, set: { setCanvasMode($0) })) {
                    Text("Edit").tag(CanvasMode.edit)
                    Text("Design").tag(CanvasMode.design)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 118)
                .help("Switch between Edit and Design mode (⇧⌘D)")
                .popoverTip(DesignModeTip(), arrowEdge: .bottom)
            }
            ToolbarItem(id: "tools", placement: .principal) {
                if canvasMode == .edit {
                    ToolBarStrip(selection: $tool)
                } else {
                    Text("Click to drill in or comment · Drag or L for lasso")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .padding(.horizontal, 12)
                }
            }
            ToolbarItem(id: "commands", placement: .primaryAction) {
                Button { showCommandPalette.toggle() } label: {
                    Label("Commands", systemImage: "command")
                }
                .help("Command Palette (⌘K)")
                .popoverTip(CommandPaletteTip(), arrowEdge: .bottom)
            }
            ToolbarItem(id: "export", placement: .primaryAction) {
                Menu {
                    ForEach(ExportFormat.allCases, id: \.self) { f in
                        Button("Export \(f.rawValue)…") { editorActions.export(f) }
                    }
                } label: {
                    Label("Export", systemImage: "square.and.arrow.up")
                }
                .help("Export Drawing")
            }
            if canvasMode == .edit {
                ToolbarItem(id: "agent", placement: .primaryAction) {
                    Toggle(isOn: Binding(
                        get: { showAgentPanel },
                        set: { next in
                            withAnimation(.snappy(duration: 0.18)) { showAgentPanel = next }
                            if next { agentHost.ensureReady() }
                        }
                    )) {
                        HStack(spacing: 4) {
                            Label("Agent", systemImage: "sparkles")
                            if agentHost.isAnswering {
                                Circle()
                                    .fill(showAgentPanel ? Color.white : Color.accentColor)
                                    .frame(width: 5, height: 5)
                            }
                            if !agentHost.queuedPrompts.isEmpty {
                                Text("+\(agentHost.queuedPrompts.count)")
                                    .font(.caption2.weight(.semibold))
                                    .monospacedDigit()
                            }
                        }
                    }
                    .tint(.accentColor)
                    .help(showAgentPanel ? "Hide Agent (⌥⌘A)" : "Show Agent (⌥⌘A)")
                    .popoverTip(AgentPanelTip(), arrowEdge: .bottom)
                }
            }
            ToolbarItem(id: "inspector", placement: .primaryAction) {
                Button { showInspector.toggle() } label: {
                    Label("Inspector", systemImage: "sidebar.trailing")
                }
                .help(showInspector ? "Hide Inspector (⌥⌘I)" : "Show Inspector (⌥⌘I)")
            }
        }
        .onChange(of: fileURL, initial: true) { _, url in
            designState.bind(fileURL: url)
            LiveRegistry.shared.register(document, fileURL: url, undoManager: undoManager,
                                         threadHandler: liveThreadHandler, onAgentEdit: liveAgentEditHandler)
        }
        // A new window counts as current until another becomes key, so "current" works before first focus.
        .onAppear {
            designState.bind(fileURL: fileURL)
            designState.syncBreadcrumb(for: document.currentPageID, in: document.file)
            agentHost.systemPromptProvider = { AgentHost.dottieSystemPrompt(fileURL: fileURL, mode: canvasMode) }
            designState.onDispatchToLocalAgent = { [agentHost] prompt, label in
                guard agentHost.isSessionStarted else { return nil }
                let name = agentHost.selectedHarness?.label ?? "Agent"
                let ctx = AgentHost.dottieContextPrefix(pageName: document.page.name, selectedSummary: selectionSummary, selectedIDs: Array(selection))
                switch agentHost.send(prompt, label: label, contextPrefix: ctx) {
                case .sent:
                    return "Sent to \(name)"
                case .queued(let pos):
                    return "Queued #\(pos) for \(name) · runs next"
                case .unavailable:
                    return nil
                }
            }
            LiveRegistry.shared.markFront(document, undoManager: undoManager,
                                          threadHandler: liveThreadHandler, onAgentEdit: liveAgentEditHandler)
            registerDebugHooks()
            UpdateChecker.shared.start()
            followPendingAnchor()
            if !hasCompletedOnboarding && ProcessInfo.processInfo.environment["DOTTIE_LIVE_SOCKET"] == nil {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                    showOnboarding = true
                }
            }
        }
        .sheet(isPresented: $showOnboarding, onDismiss: {
            hasCompletedOnboarding = true
        }) {
            OnboardingView(agentHost: agentHost) {
                hasCompletedOnboarding = true
                showOnboarding = false
            }
        }
        .onDisappear {
            agentHost.shutdown()
        }
        // A link in another drawing opened this one, which was open already: go where it points.
        .onReceive(NotificationCenter.default.publisher(for: .followDrawingAnchor)) { _ in followPendingAnchor() }
        // An extension tool that went away with its extension leaves the Select tool chosen.
        .onChange(of: host.revision) { _, _ in if !Tool.all.contains(tool) { tool = .select } }
        .onChange(of: activeState) { _, state in
            if state == .key {
                LiveRegistry.shared.markFront(document, undoManager: undoManager,
                                              threadHandler: liveThreadHandler, onAgentEdit: liveAgentEditHandler)
                registerDebugHooks()
            }
        }
        .sheet(isPresented: $showScriptConsole) {
            ScriptConsole(source: $scriptSource, output: $scriptOutput, selectionCount: selection.count,
                          running: scriptRunning, run: runScript)
        }
        .sheet(item: $pendingCommand) { p in
            ExtensionCommandSheet(command: p.command,
                                  preview: { previewCommand(p, $0) },
                                  revert: { document.preview(p.base) },
                                  run: { runPendingCommand(p, $0) })
        }
        .sheet(item: $pendingCustomTool) { customTool in
            CustomToolSheet(tool: customTool) { params in
                await AppCustomToolRunner.run(
                    customTool,
                    params: params,
                    document: document,
                    fileURL: fileURL,
                    selection: selection,
                    undoManager: undoManager
                )
            }
        }
        // Extension errors for this window: its own document's, and load errors (sent with no document) to the key window.
        .onReceive(NotificationCenter.default.publisher(for: .extensionProblem)) { note in
            let mine = note.object == nil ? activeState == .key : (note.object as? DrawingDocument) === document
            guard mine, let text = note.userInfo?["text"] as? String else { return }
            scriptOutput = scriptOutput.isEmpty ? text : scriptOutput + "\n" + text
        }
        .focusedSceneValue(\.tool, $tool)
        .focusedSceneValue(\.editor, editorActions)
        .frame(minWidth: 700, minHeight: 480)
        // The inspector edits `newStyle`; remember it across launches, and pick up Settings' reset.
        .onChange(of: storedStyle, initial: true) { _, json in
            let style = Pref.decodeStyle(json) ?? Style()
            if style != newStyle { newStyle = style }
        }
        .onChange(of: newStyle) { _, style in storedStyle = Pref.encode(style) }
        .onChange(of: prefRouting, initial: true) { _, v in newRouting = Routing(rawValue: v) ?? .straight }
        .onChange(of: newRouting) { _, r in prefRouting = r.rawValue }
    }

    var isAgentDrawerVisible: Bool {
        canvasMode == .design ? designState.showThreadsDrawer : showAgentPanel
    }

    func toggleAgentDrawer() {
        if canvasMode == .design {
            let next = !designState.showThreadsDrawer
            withAnimation(.snappy(duration: 0.18)) { designState.showThreadsDrawer = next }
            if next { agentHost.ensureReady() }
        } else {
            let next = !showAgentPanel
            withAnimation(.snappy(duration: 0.18)) { showAgentPanel = next }
            if next { agentHost.ensureReady() }
        }
    }

    func setCanvasMode(_ next: CanvasMode) {
        guard next != canvasMode else { return }
        if next == .design {
            savedShowInspector = showInspector
            savedShowLibrary = showLibrary
            if showAgentPanel { designState.showThreadsDrawer = true }
            withAnimation(.snappy(duration: 0.18)) {
                showInspector = false
                showLibrary = false
                canvasMode = .design
            }
            designState.syncBreadcrumb(for: document.currentPageID, in: document.file)
            agentHost.ensureReady()
        } else {
            designState.dismissPopover()
            designState.commentArmed = false
            designState.lassoArmed = false
            withAnimation(.snappy(duration: 0.18)) {
                canvasMode = .edit
                showInspector = savedShowInspector
                showLibrary = savedShowLibrary
            }
        }
    }

    private func insertStarterDiagram(_ starter: StarterDiagram) {
        var next = document.model
        let layerID = activeLayer ?? next.layers.first?.id ?? Layer(name: "Layer 1").id
        if next.layers.isEmpty {
            next.layers = [Layer(id: layerID, name: "Layer 1")]
        }
        let inserted = starter.elements(on: layerID)
        next.elements.append(contentsOf: inserted)
        document.commit(next, actionName: starter.actionName, undoManager: undoManager)
        flashRequest = FlashRequest(elements: Set(inserted.map(\.id)))
        zoomRequest = ZoomRequest(action: .zoomToFit)
    }

    private func selectionViewRect(in canvasSize: CGSize) -> CGRect? {
        let model = selectionStyle.shown
        let selected = model.elements.filter { selection.contains($0.id) }
        guard !selected.isEmpty else { return nil }
        let index = Dictionary(uniqueKeysWithValues: model.elements.map { ($0.id, $0) })
        var union = CGRect.null
        for e in selected {
            if e.kind == .connector {
                let pts = Connector.route(of: e, in: model, index: index).points
                for pt in pts {
                    union = union.union(CGRect(origin: pt, size: .zero))
                }
            } else {
                union = union.union(e.frame)
            }
        }
        guard !union.isNull else { return nil }
        let viewRect = CGRect(
            x: union.minX * viewportZoom + viewportPan.x,
            y: union.minY * viewportZoom + viewportPan.y,
            width: union.width * viewportZoom,
            height: union.height * viewportZoom
        )
        let visible = CGRect(origin: .zero, size: canvasSize)
        return viewRect.intersects(visible) ? viewRect : nil
    }

    private var designPopoverAnchorPoint: CGPoint? {
        if let anchor = designState.draftAnchor, designState.draftPageID == document.currentPageID {
            return DesignThread(pageID: document.currentPageID, anchor: anchor, fallbackPoint: designState.draftFallbackPoint)
                .pinPoint(in: document.page)
        }
        if let thread = designState.activeThread, thread.pageID == document.currentPageID {
            return thread.pinPoint(in: document.page)
        }
        return nil
    }

    private var liveThreadHandler: (LiveThreadRequest) -> LiveResponse {
        { req in
            designState.handleLiveRequest(req, document: document, selection: selection, mode: canvasMode)
        }
    }

    private var liveAgentEditHandler: (String, DottieFile, DottieFile) -> Void {
        { action, old, new in
            designState.recordAgentEdit(actionName: action, oldFile: old, newFile: new, currentPageID: document.currentPageID)
            if let newPage = new.page(document.currentPageID) {
                let oldByID = Dictionary(uniqueKeysWithValues: (old.page(document.currentPageID)?.elements ?? []).map { ($0.id, $0) })
                let changed = Set(newPage.elements.compactMap { el -> UUID? in
                    oldByID[el.id] != el ? el.id : nil
                })
                if !changed.isEmpty {
                    flashRequest = FlashRequest(elements: changed)
                }
            }
        }
    }

    private func handleDesignMenuAction(_ action: DesignMenuAction) {
        switch action {
        case .openThread(let id):
            designState.openThread(id)
        case .toggleResolveThread(let id):
            guard let t = designState.threads.first(where: { $0.id == id }) else { return }
            designState.setStatus(t.status == .resolved ? .open : .resolved, for: id)
        case .deleteThread(let id):
            designState.deleteThread(id)
        case .startComment(let anchor, let fallback, let presetIntent, let presetText):
            designState.startDraft(anchor: anchor, fallbackPoint: fallback, on: document.currentPageID,
                                   presetIntent: presetIntent, presetText: presetText)
        case .submitPending:
            designState.submitAll(fileURL: fileURL)
        case .copyPrompt:
            designState.copyPromptToPasteboard(fileURL: fileURL)
        case .toggleThreadsDrawer:
            withAnimation(.snappy(duration: 0.18)) { designState.showThreadsDrawer.toggle() }
        case .switchToEditMode:
            setCanvasMode(.edit)
        }
    }
}

extension ContentView {
    /// The animation time being posed: paused on an animated page's timeline. Edits there become keys.
    var poseTime: Double? { document.model.timeline == nil || playing ? nil : playhead }

    /// Style editing for the selection, shared by the context bar and the Style tab.
    var selectionStyle: SelectionStyle {
        SelectionStyle(document: document, selection: selection, newStyle: $newStyle, newRouting: $newRouting,
                       undoManager: undoManager, pose: poseTime, frameCache: frameCache, colorScheme: colorScheme)
    }

    /// Applies `change` to the page's timeline as one undo step.
    @MainActor
    func editTimeline(_ name: String, _ change: (inout Timeline) -> Void) {
        var next = document.model
        guard var tl = next.timeline else { return }
        change(&tl)
        next.timeline = tl
        document.commit(next, actionName: name, undoManager: undoManager)
    }

    /// Goes to the shape or page a link from another drawing opened this one at, if one is waiting.
    @MainActor
    func followPendingAnchor() {
        guard let name = OutsideLinks.take(for: fileURL) else { return }
        switch document.file.destination(name) {
        case .element(let id):
            // After the window's first layout, so the jump centers the shape in the canvas it will have.
            DispatchQueue.main.async { jumpRequest = JumpRequest(target: id) }
        case .page(let id):
            document.currentPageID = id
        case nil:
            NSSound.beep()
        }
    }

    /// Resets the style for new shapes back to defaults.
    func resetNewStyle() {
        newStyle = Style()
        newRouting = .straight
        storedStyle = ""
        prefRouting = Pref.routingDefault
    }

    /// Brief selection summary for the bottom status bar.
    var selectionSummary: String? {
        let items = selectionStyle.selected
        guard !items.isEmpty else { return nil }
        if items.count > 1 { return "\(items.count) selected" }
        let e = items[0]
        if e.kind == .connector { return "Connector" }
        return "\(Int(e.width.rounded())) × \(Int(e.height.rounded())) pt"
    }

    /// All searchable commands for the ⌘K Command Palette.
    @MainActor
    var paletteActions: [PaletteAction] {
        var list: [PaletteAction] = []
        let act = editorActions

        // Tools
        for t in Tool.all {
            list.append(PaletteAction(
                id: "tool.\(t.id)",
                title: "Tool: \(t.label)",
                category: "Tools",
                symbol: t.symbol,
                shortcut: t.shortcut.map { String($0).uppercased() }
            ) { tool = t })
        }

        // View & Canvas
        list.append(PaletteAction(id: "view.zoomFit", title: "Zoom to Fit", category: "View", symbol: "arrow.up.left.and.arrow.down.right", shortcut: "⌘9") {
            zoomRequest = ZoomRequest(action: .zoomToFit)
        })
        list.append(PaletteAction(id: "view.zoomActual", title: "Actual Size (100%)", category: "View", symbol: "1.magnifyingglass", shortcut: "⌘0") {
            zoomRequest = ZoomRequest(action: .actualSize)
        })
        list.append(PaletteAction(id: "view.grid", title: showGrid ? "Hide Grid" : "Show Grid", category: "View", symbol: "grid", shortcut: "⌘'") {
            showGrid.toggle()
        })
        let currentGridStyle = CanvasGridStyle(rawValue: gridStyleRaw) ?? .dots
        list.append(PaletteAction(id: "view.gridStyle", title: "Cycle Grid Style (\(currentGridStyle.label) → \(currentGridStyle.next.label))", category: "View", symbol: "square.grid.3x3", shortcut: nil) {
            showGrid = true
            gridStyleRaw = currentGridStyle.next.rawValue
        })
        list.append(PaletteAction(id: "view.paperGrain", title: paperGrain ? "Hide Paper Grain" : "Show Paper Grain", category: "View", symbol: "sparkles.rectangle.stack", shortcut: nil) {
            paperGrain.toggle()
        })
        list.append(PaletteAction(id: "view.rulers", title: showRulers ? "Hide Rulers & Guides" : "Show Rulers & Guides", category: "View", symbol: "ruler", shortcut: "⇧⌘R") {
            showRulers.toggle()
        })
        list.append(PaletteAction(id: "view.minimap", title: showMinimap ? "Hide Minimap" : "Show Minimap", category: "View", symbol: "map", shortcut: "⌥⌘M") {
            withAnimation(.spring(duration: 0.22, bounce: 0.10)) { showMinimap.toggle() }
        })
        list.append(PaletteAction(id: "view.pageOverview", title: "Page Overview", category: "View", symbol: "square.grid.2x2", shortcut: "⇧⌘P") {
            withAnimation(.spring(duration: 0.22, bounce: 0.08)) { showPageOverview = true }
        })
        list.append(PaletteAction(id: "app.onboarding", title: "Welcome & Setup…", category: "Help", symbol: "hand.wave", shortcut: nil) {
            showOnboarding = true
        })
        list.append(PaletteAction(id: "view.library", title: showLibrary ? "Hide Library" : "Show Library", category: "View", symbol: "books.vertical", shortcut: "⌥⌘L") {
            withAnimation(.snappy(duration: 0.18)) { showLibrary.toggle() }
        })
        list.append(PaletteAction(id: "view.agent", title: isAgentDrawerVisible ? "Hide Agent" : "Show Agent", category: "View", symbol: "sparkles", shortcut: "⌥⌘A") {
            toggleAgentDrawer()
        })
        list.append(PaletteAction(id: "view.inspector", title: showInspector ? "Hide Inspector" : "Show Inspector", category: "View", symbol: "sidebar.trailing", shortcut: "⌥⌘I") {
            showInspector.toggle()
        })

        // Arrange (when selection exists)
        if selection.count >= 2 {
            list.append(PaletteAction(id: "arrange.group", title: act.grouped ? "Ungroup Selection" : "Group Selection", category: "Arrange", symbol: "square.on.square", shortcut: act.grouped ? "⇧⌥⌘G" : "⌥⌘G") {
                if act.grouped { act.ungroup() } else { act.group() }
            })
            list.append(PaletteAction(id: "arrange.alignL", title: "Align Left", category: "Arrange", symbol: "align.horizontal.left", shortcut: nil) { act.align(.left) })
            list.append(PaletteAction(id: "arrange.alignCX", title: "Align Center Horizontally", category: "Arrange", symbol: "align.horizontal.center", shortcut: nil) { act.align(.centerX) })
            list.append(PaletteAction(id: "arrange.alignR", title: "Align Right", category: "Arrange", symbol: "align.horizontal.right", shortcut: nil) { act.align(.right) })
            list.append(PaletteAction(id: "arrange.alignT", title: "Align Top", category: "Arrange", symbol: "align.vertical.top", shortcut: nil) { act.align(.top) })
            list.append(PaletteAction(id: "arrange.alignCY", title: "Align Center Vertically", category: "Arrange", symbol: "align.vertical.center", shortcut: nil) { act.align(.centerY) })
            list.append(PaletteAction(id: "arrange.alignB", title: "Align Bottom", category: "Arrange", symbol: "align.vertical.bottom", shortcut: nil) { act.align(.bottom) })
        }
        if selection.count >= 3 {
            list.append(PaletteAction(id: "arrange.distH", title: "Distribute Horizontally", category: "Arrange", symbol: "distribute.horizontal", shortcut: nil) { act.distribute(.horizontal) })
            list.append(PaletteAction(id: "arrange.distV", title: "Distribute Vertically", category: "Arrange", symbol: "distribute.vertical", shortcut: nil) { act.distribute(.vertical) })
        }
        if !selection.isEmpty {
            list.append(PaletteAction(id: "arrange.contain", title: "Put in Container", category: "Arrange", symbol: "rectangle.dashed", shortcut: "⌥⌘K") { act.contain() })
            list.append(PaletteAction(id: "arrange.symbol", title: "Convert to Symbol", category: "Arrange", symbol: "square.on.square.dashed", shortcut: "F8") { act.makeSymbol() })
            list.append(PaletteAction(id: "arrange.front", title: "Bring to Front", category: "Arrange", symbol: "square.3.layers.3d.top.filled", shortcut: "⌥⌘F") { act.reorder(.toFront) })
            list.append(PaletteAction(id: "arrange.back", title: "Send to Back", category: "Arrange", symbol: "square.3.layers.3d.bottom.filled", shortcut: "⌥⌘B") { act.reorder(.toBack) })
        }

        // Page & Themes
        list.append(PaletteAction(id: "page.new", title: "New Page", category: "Page", symbol: "doc.badge.plus", shortcut: "⌥⌘N") { act.newPage() })
        list.append(PaletteAction(id: "page.dup", title: "Duplicate Page", category: "Page", symbol: "plus.square.on.square", shortcut: nil) { act.duplicatePage() })
        for theme in Theme.all {
            list.append(PaletteAction(id: "theme.\(theme.id)", title: "Theme: \(theme.name)", category: "Theme", symbol: "paintpalette", shortcut: nil) {
                var next = document.model
                try? DiagramOps.setTheme(&next, id: theme.id)
                document.commit(next, actionName: "Change Theme", undoManager: undoManager)
            })
        }

        // Animate
        if !act.hasAnimation {
            list.append(PaletteAction(id: "anim.new", title: "New Animation", category: "Animate", symbol: "film", shortcut: nil) { act.newAnimation() })
        }
        list.append(PaletteAction(id: "anim.scene", title: "Add Scene Marker", category: "Animate", symbol: "flag", shortcut: nil) { act.addScene(nil) })
        for buildStyle in BuildStyle.allCases {
            list.append(PaletteAction(id: "anim.build.\(buildStyle.title)", title: "Build Diagram: \(buildStyle.title)", category: "Animate", symbol: "sparkles", shortcut: nil) { act.buildDiagram(buildStyle) })
        }

        // Scripts & Extensions
        list.append(PaletteAction(id: "script.console", title: "Open Script Console…", category: "Script", symbol: "curlybraces", shortcut: "⌥⌘J") { act.openScriptConsole() })
        for item in ExtensionHost.shared.commands {
            list.append(PaletteAction(
                id: "ext.\(item.extension.manifest.id).\(item.command.id)",
                title: item.command.name,
                category: item.command.category ?? item.extension.manifest.name,
                symbol: "puzzlepiece",
                shortcut: nil
            ) { act.runExtensionCommand(item.extension, item.command) })
        }
        for custom in customToolHost.availableTools {
            list.append(PaletteAction(
                id: "mcp.\(custom.id)",
                title: custom.effectiveParameters.isEmpty ? custom.name : "\(custom.name)…",
                category: "MCP Tool",
                symbol: custom.kind == .script ? "curlybraces" : "terminal",
                shortcut: nil
            ) { pendingCustomTool = custom })
        }

        return list
    }

    /// Lets `scripts/dottie-debug.py` drive this window in Debug builds (see `DebugDriver`).
    @MainActor
    func registerDebugHooks() {
        #if DEBUG
        DebugDriver.shared.front = DebugHooks(
            document: document, undoManager: undoManager, editor: { editorActions },
            playhead: { playhead }, setPlayhead: { playhead = $0 },
            playing: { playing }, setPlaying: { playing = $0 },
            selection: { selection }, setSelection: { selection = $0 },
            selectedKey: { selectedKey }, setSelectedKey: { selectedKey = $0 },
            editTimeline: { name, change in editTimeline(name, change) })
        #endif
    }
}

enum SidebarTab: String, CaseIterable, Identifiable {
    case style = "Style", behavior = "Behavior", layers = "Layers", page = "Page"
    var id: String { rawValue }

    var symbol: String {
        switch self {
        case .style: "paintbrush"
        case .behavior: "cursorarrow.click.2"
        case .layers: "square.3.layers.3d"
        case .page: "doc"
        }
    }

    var help: String {
        switch self {
        case .style: "Style: appearance, colors, typography and geometry"
        case .behavior: "Behavior: links, clicks on the web, and how a symbol's copy plays"
        case .layers: "Layers & Anchors: organize shapes and anchored jump targets"
        case .page: "Page: theme, rulers and guides"
        }
    }
}

enum StructureSubtab: String, CaseIterable, Identifiable {
    case layers = "Layers", anchors = "Anchors"
    var id: String { rawValue }
}

/// Clean 4-tab bar for the right inspector with icon + label so every tab is immediately legible.
private struct InspectorTabBar: View {
    @Binding var selection: SidebarTab
    @State private var hovered: SidebarTab?
    @Namespace private var activePill

    var body: some View {
        HStack(spacing: 4) {
            ForEach(SidebarTab.allCases) { tab in
                let isSelected = selection == tab
                let isHovered = hovered == tab
                Button {
                    withAnimation(.spring(duration: 0.22, bounce: 0.12)) {
                        selection = tab
                    }
                } label: {
                    VStack(spacing: 3) {
                        Image(systemName: tab.symbol)
                            .font(.system(size: 13, weight: isSelected ? .semibold : .regular))
                        Text(tab.rawValue)
                            .font(.system(size: 10, weight: isSelected ? .semibold : .regular))
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 5)
                    .foregroundStyle(isSelected ? Color.accentColor : .secondary)
                    .background {
                        if isSelected {
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .fill(Color.accentColor.opacity(0.14))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                                        .strokeBorder(Color.accentColor.opacity(0.24), lineWidth: 0.5)
                                )
                                .matchedGeometryEffect(id: "activeInspectorTab", in: activePill)
                        } else if isHovered {
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .fill(Color.primary.opacity(0.06))
                        }
                    }
                    .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                }
                .buttonStyle(TactilePressButtonStyle())
                .onHover { hovered = $0 ? tab : (hovered == tab ? nil : hovered) }
                .help(tab.help)
                .accessibilityLabel(tab.rawValue)
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
        }
        .animation(.spring(duration: 0.22, bounce: 0.12), value: selection)
    }
}

struct Inspector: View {
    @ObservedObject var document: DrawingDocument
    var tab: SidebarTab
    var selection: Set<UUID>
    var tool: Tool
    var style: SelectionStyle
    @Binding var activeLayer: UUID?
    var undoManager: UndoManager?
    /// Where the drawing is saved, which links to other drawings are written relative to.
    var fileURL: URL?
    var actions: EditorActions? = nil
    var onResetStyle: (() -> Void)? = nil
    var onSelect: (Set<UUID>) -> Void = { _ in }
    var onJump: (UUID) -> Void = { _ in }
    var onOpenOutside: (OutsideLink) -> Void = { _ in }
    @AppStorage(Pref.showRulers) private var showRulers = false

    private var selected: [Element] { style.selected }

    var body: some View {
        if tab == .style {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    styleTab
                }
            }
            .controlSize(.small)
        } else {
            Form {
                switch tab {
                case .style: EmptyView()
                case .behavior: behaviorTab
                case .layers:
                    LayersSection(document: document, selection: selection, activeLayer: $activeLayer, undoManager: undoManager,
                                  onSelect: onSelect)
                case .page: pageTab
                }
            }
            .formStyle(.grouped)
        }
    }

    // MARK: Style

    @ViewBuilder private var styleTab: some View {
        if selected.count == 1, let e = selected.first, let ref = e.extension {
            Form {
                ExtensionShapeSection(document: document, elementID: e.id, ref: ref, undoManager: undoManager)
            }
            .formStyle(.grouped)
            .fixedSize(horizontal: false, vertical: true)
            Divider()
        }

        if selected.count == 1, let e = selected.first, e.kind != .connector {
            geometrySection(e)
            Divider()
        } else if selected.count >= 2, let actions {
            arrangeSection(actions)
            Divider()
        }

        InspectorSection(selected.isEmpty ? "New Shapes" : "Appearance", headerTrailing: {
            HStack(spacing: 8) {
                Button("Modern") { style.applyModernPreset() }
                    .buttonStyle(.plain)
                    .font(.caption)
                    .foregroundStyle(Color.accentColor)
                    .help("Apply Studio theme, crisp lines, Inter font, and rounded corners")
                if selected.isEmpty, let onResetStyle {
                    Button("Reset", action: onResetStyle)
                        .buttonStyle(.plain)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .help("Reset the default style for new shapes")
                }
            }
        }) {
            InspectorRow(label: "Look") {
                Picker("Look", selection: style.look) {
                    Text("Sketchy").tag(true)
                    Text("Clean").tag(false)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
            }
            if style.isSketchy {
                InspectorRow(label: "Rough") {
                    CompactSlider(value: style.binding(\.roughness, "Change Roughness"), range: 0.2...3, format: Self.decimal)
                }
                InspectorRow(label: "Bowing") {
                    CompactSlider(value: style.binding(\.bowing, "Change Bowing"), range: 0...3, format: Self.decimal)
                }
            }
            if selected.isEmpty || selected.contains(where: { $0.kind == .rectangle || $0.kind == .note || $0.kind == .image || ($0.kind == .connector && $0.connector?.routing == .elbow) }) {
                InspectorRow(label: "Corners") {
                    CompactSlider(value: style.cornerRadius, range: 0...48, format: Self.points)
                }
            }
            if !style.onlyTextBoxes && (selected.isEmpty || selected.contains(where: { ![.connector, .text, .freehand].contains($0.kind) })) {
                InspectorRow(label: "Shadow") {
                    Picker("Shadow", selection: style.shadow) {
                        ForEach(StyleChoices.shadows, id: \.0) { Text($0.1).tag($0.0) }
                    }
                    .labelsHidden()
                }
            }
            InspectorRow(label: "Opacity") {
                CompactSlider(value: style.binding(\.opacityLevel, "Change Opacity"), range: 0...1, format: Self.percent)
            }
        }

        // Each part with its own color: the outline, the fill, the text.
        if !style.onlyTextBoxes {
            Divider()
            InspectorSection("Stroke") {
                InspectorRow(label: "Color") {
                    ColorSwatchPopover(
                        title: "Stroke Color",
                        color: style.stroke,
                        palette: document.model.palette,
                        chosenName: style.named(\.stroke),
                        showTokenName: true,
                        onPickPalette: { style.name(\.stroke, $0) }
                    )
                    Spacer(minLength: 0)
                }
                if !document.model.palette.isEmpty {
                    PaletteSwatches(palette: document.model.palette, chosen: style.named(\.stroke)) { style.name(\.stroke, $0) }
                        .padding(.leading, 70)
                }
                InspectorRow(label: "Width") {
                    CompactSlider(value: style.binding(\.strokeWidth, "Change Stroke Width"), range: 1...12, format: Self.points)
                }
                InspectorRow(label: "Line") {
                    LineStyleSwatches(
                        dash: style.binding(\.dash, "Change Line Style"),
                        isSketchy: style.isSketchy
                    )
                }
            }
        }

        if style.hasFill && !style.onlyTextBoxes && !(tool == .note || (!selected.isEmpty && selected.allSatisfy { $0.kind == .note })) {
            Divider()
            InspectorSection("Fill") {
                InspectorRow(label: "Color") {
                    ColorSwatchPopover(
                        title: "Fill Color",
                        color: style.color(\.fill, "Change Fill Color"),
                        palette: document.model.palette,
                        chosenName: style.named(\.fill),
                        supportsOpacity: true,
                        allowClear: true,
                        showTokenName: true,
                        onPickPalette: { style.name(\.fill, $0) }
                    )
                    Spacer(minLength: 0)
                }
                if !document.model.palette.isEmpty {
                    PaletteSwatches(palette: document.model.palette, chosen: style.named(\.fill)) { style.name(\.fill, $0) }
                        .padding(.leading, 70)
                }
                InspectorRow(label: "Pattern") {
                    FillPatternSwatches(
                        fillStyle: style.binding(\.fillStyle, "Change Fill Pattern"),
                        isSketchy: style.isSketchy
                    )
                }
                if style.binding(\.fillStyle, "").wrappedValue == .grid {
                    let cell = style.binding(\.cellSize, "Change Grid Size")
                    InspectorRow(label: "Grid cell") {
                        Stepper(value: cell, in: 10...200, step: 5) {
                            Text("\(Int(cell.wrappedValue)) pt").monospacedDigit().foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }

        if style.hasText {
            Divider()
            InspectorSection("Text", headerTrailing: {
                if style.hasLabels && !style.onlyTextBoxes {
                    let follows = style.textFollowsStroke
                    Button { follows.wrappedValue.toggle() } label: {
                        Label(follows.wrappedValue ? "Linked" : "Custom", systemImage: "link")
                            .font(.caption2)
                            .foregroundStyle(follows.wrappedValue ? Color.accentColor : .secondary)
                    }
                    .buttonStyle(.plain)
                    .help(follows.wrappedValue ? "Labels follow stroke color; click to customize" : "Click to match stroke color again")
                }
            }) {
                let isLinked = style.hasLabels && !style.onlyTextBoxes && style.textFollowsStroke.wrappedValue
                InspectorRow(label: "Color") {
                    ColorSwatchPopover(
                        title: "Text Color",
                        color: style.text,
                        palette: document.model.palette,
                        chosenName: isLinked ? style.named(\.stroke) : style.named(\.textColor),
                        showTokenName: true,
                        dimmed: isLinked,
                        onPickPalette: { style.name(\.textColor, $0) }
                    )
                    Spacer(minLength: 0)
                }
                InspectorRow(label: "Font") {
                    FontMenu(font: style.binding(\.font, "Change Font"))
                    Spacer(minLength: 0)
                }
                let size = style.binding(\.fontSize, "Change Text Size")
                InspectorRow(label: "Size") {
                    CompactSlider(value: Binding(get: { size.wrappedValue }, set: { size.wrappedValue = $0.rounded() }),
                                  range: 8...96, format: Self.points)
                }
                InspectorRow(label: "Weight") {
                    HStack(spacing: 6) {
                        Picker("Weight", selection: style.fontWeight) {
                            ForEach(StyleChoices.weights, id: \.0) { Text($0.1).tag($0.0) }
                        }
                        .labelsHidden()
                        Toggle(isOn: style.italic) {
                            Image(systemName: "italic")
                        }
                        .toggleStyle(.button)
                        .help("Italic")
                    }
                }
                InspectorRow(label: "Align") {
                    Picker("Align", selection: style.textAlign) {
                        Image(systemName: "text.alignleft").tag(DottieKit.TextAlign.left)
                        Image(systemName: "text.aligncenter").tag(DottieKit.TextAlign.center)
                        Image(systemName: "text.alignright").tag(DottieKit.TextAlign.right)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                }
                InspectorRow(label: "Tracking") {
                    CompactSlider(value: style.letterSpacing, range: -2...8, format: Self.decimal)
                }
                Toggle("Rich inline text", isOn: style.richText)
                    .help("Parse **bold**, *italic*, and [colored](success|#hex) inline")
            }
        }

        if tool == .note || (!selected.isEmpty && selected.allSatisfy { $0.kind == .note }) {
            Divider()
            InspectorSection("Note") {
                NoteSwatches(fill: style.binding(\.fill, "Change Note Color"))
            }
        }

        if tool == .connector || !style.selectedConnectors.isEmpty {
            Divider()
            InspectorSection("Connector") {
                InspectorRow(label: "Routing") {
                    RoutingSwatches(routing: style.routing)
                }
                InspectorRow(label: "Start") {
                    ArrowheadSwatches(head: style.head(\.startHead, "Change Start Arrowhead"), isStart: true)
                }
                InspectorRow(label: "End") {
                    ArrowheadSwatches(head: style.head(\.endHead, "Change End Arrowhead"), isStart: false)
                }
                InspectorRow(label: "Mid") {
                    ArrowheadSwatches(head: style.midHead, isStart: false)
                }
                Toggle("Hop over crossings", isOn: style.hops)
                    .help("Draw a small arc where the line crosses a connector beneath it")
                if !style.selectedConnectors.isEmpty, style.routing.wrappedValue == .elbow {
                    Toggle("Go round shapes", isOn: style.avoid)
                        .help("Route the elbow around the shapes in its way instead of through them")
                }
                if !style.selectedConnectors.isEmpty {
                    Button("Remove Bends", action: style.removeBends)
                        .disabled(!style.hasBends)
                        .help("Drag a line's middle to bend it; double-click a bend to remove just that one")
                }
            }
        }
    }

    private func geometrySection(_ element: Element) -> some View {
        InspectorSection("Geometry") {
            HStack(spacing: 8) {
                GeometryNumberField(label: "X", value: geometryBinding(element.id, \.x, "Move"))
                GeometryNumberField(label: "Y", value: geometryBinding(element.id, \.y, "Move"))
            }
            HStack(spacing: 8) {
                GeometryNumberField(label: "W", value: geometryBinding(element.id, \.width, "Resize", min: 4))
                GeometryNumberField(label: "H", value: geometryBinding(element.id, \.height, "Resize", min: 4))
            }
            HStack(spacing: 8) {
                GeometryNumberField(label: "°", value: rotationBinding(element.id))
                    .frame(maxWidth: 112)
                Spacer(minLength: 0)
            }
        }
    }

    private func arrangeSection(_ actions: EditorActions) -> some View {
        InspectorSection("Arrange") {
            HStack(spacing: 4) {
                IconButton("align.horizontal.left", help: "Align Left") { actions.align(.left) }
                IconButton("align.horizontal.center", help: "Center Horizontally") { actions.align(.centerX) }
                IconButton("align.horizontal.right", help: "Align Right") { actions.align(.right) }
                Spacer(minLength: 4)
                IconButton("align.vertical.top", help: "Align Top") { actions.align(.top) }
                IconButton("align.vertical.center", help: "Center Vertically") { actions.align(.centerY) }
                IconButton("align.vertical.bottom", help: "Align Bottom") { actions.align(.bottom) }
            }
            if selected.count >= 3 {
                HStack(spacing: 6) {
                    Button { actions.distribute(.horizontal) } label: {
                        Label("Distribute H", systemImage: "distribute.horizontal")
                    }
                    Button { actions.distribute(.vertical) } label: {
                        Label("Distribute V", systemImage: "distribute.vertical")
                    }
                }
            }
        }
    }

    private func geometryBinding(_ id: UUID, _ kp: WritableKeyPath<Element, Double>, _ actionName: String, min minValue: Double? = nil) -> Binding<Double> {
        Binding(
            get: { selected.first(where: { $0.id == id })?[keyPath: kp] ?? 0 },
            set: { raw in
                let clamped = minValue.map { max($0, raw) } ?? raw
                style.edit(actionName) { next in
                    guard let i = next.elements.firstIndex(where: { $0.id == id }) else { return }
                    next.elements[i][keyPath: kp] = clamped
                }
            }
        )
    }

    private func rotationBinding(_ id: UUID) -> Binding<Double> {
        Binding(
            get: {
                let rad = selected.first(where: { $0.id == id })?.rotation ?? 0
                return (rad * 180 / .pi).rounded()
            },
            set: { deg in
                let normalized = deg.truncatingRemainder(dividingBy: 360)
                let rad = abs(normalized) < 1e-4 ? nil : normalized * .pi / 180
                style.edit("Rotate") { next in
                    guard let i = next.elements.firstIndex(where: { $0.id == id }) else { return }
                    next.elements[i].rotation = rad
                }
            }
        )
    }

    static func points(_ v: Double) -> String { decimal(v) + " pt" }
    static func percent(_ v: Double) -> String { "\(Int((v * 100).rounded()))%" }
    static func decimal(_ v: Double) -> String {
        let r = (v * 10).rounded() / 10
        return r == r.rounded() ? String(Int(r)) : String(format: "%.1f", r)
    }

    // MARK: Behavior

    @ViewBuilder private var behaviorTab: some View {
        if selected.isEmpty {
            Section {
                Text("Select something to link it to another shape, choose what clicking it does on the web, or, for a symbol's copy, how it plays.")
                    .foregroundStyle(.secondary)
            }
        } else {
            if selected.count == 1, let e = selected.first, e.kind == .symbol {
                SymbolSection(document: document, instance: e, undoManager: undoManager, onBreakApart: onSelect)
            }
            Section("Link") {
                let targets = linkTargets   // every titled shape in the file: worked out once per update
                Picker("Jumps to", selection: linkBinding) {
                    Text("None").tag(UUID?.none)
                    if let id = selectedLink, !targets.contains(where: { $0.id == id }) {
                        Text(linkTitle(id) ?? "Missing element").tag(UUID?.some(id))
                    }
                    ForEach(targets) { t in Text(t.title).tag(UUID?.some(t.id)) }
                }
                .help("Click the badge beside the shape, or ⌘-click the shape, to go there")
                LinkURLField(value: selectedURL, mixed: selectedURL == nil && selected.contains { $0.url != nil },
                             identity: selection, commit: setURL)
                if let link = selectedURL.flatMap(OutsideLink.init), case .drawing = link {
                    DrawingAnchorPicker(link: link, base: fileURL) { anchor in
                        guard case .drawing(let path, _) = link else { return }
                        setURL(OutsideLink.drawing(path: path, anchor: anchor).string)
                    }
                }
                HStack {
                    Button("Choose Drawing…", action: chooseDrawing)
                        .help("Link to another Dottie drawing, written relative to this one so they can move together")
                    if let id = selectedLink {
                        Button("Go") { onJump(id) }
                    } else if let link = selectedURL.flatMap(OutsideLink.init) {
                        Button("Go") { onOpenOutside(link) }
                    }
                }
                if selected.count == 1, let e = selected.first {
                    AnchorField(element: e) { anchor in
                        var next = document.model
                        guard let i = next.elements.firstIndex(where: { $0.id == e.id }) else { return }
                        next.elements[i].anchor = anchor.isEmpty ? nil : anchor
                        document.commit(next, actionName: "Set Anchor", undoManager: undoManager)
                    }
                }
            }
            // Shapes inside a symbol can't be clicked on the web: give the click to its copy instead.
            if document.editingSymbol == nil {
                ClickSection(document: document, selection: selection, undoManager: undoManager)
            }
        }
    }

    // MARK: Page

    @ViewBuilder private var pageTab: some View {
        Section("Theme") {
            ThemeSwatchGrid(selection: themeBinding, customTheme: document.model.customTheme)
            if document.model.customTheme == nil {
                Button("Make a Theme of Its Own") {
                    var next = document.model
                    let base = next.resolvedTheme ?? .white
                    try? DiagramOps.setTheme(&next, id: nil, custom: CustomTheme(from: base, name: base.name + " (custom)"))
                    document.commit(next, actionName: "Make Theme", undoManager: undoManager)
                }
                .help("Copy this theme into the drawing, to change its page color, ink and palette")
            } else {
                CustomThemeEditor(document: document, undoManager: undoManager)
            }
        }
        Section("Guides") {
            Toggle("Rulers and guides", isOn: $showRulers)
            if showRulers { GuidesEditor(document: document, undoManager: undoManager) }
        }
    }

    private var themeBinding: Binding<String> {
        Binding(get: { document.model.customTheme != nil ? "custom" : document.model.theme ?? "" },
                set: { id in
                    guard id != "custom" else { return }
                    var next = document.model
                    try? DiagramOps.setTheme(&next, id: id)
                    document.commit(next, actionName: "Change Theme", undoManager: undoManager)
                })
    }

    private static let linkTargetLimit = 200

    /// The outside link the selection shares, if every selected element has the same one.
    private var selectedURL: String? {
        guard let first = selected.first?.url, selected.allSatisfy({ $0.url == first }) else { return nil }
        return first
    }

    /// Points the selection at `text`, a web address or another drawing; empty removes the link. A drawing given by
    /// its full path is written relative to this one when they share a folder tree. Beeps at anything else.
    private func setURL(_ text: String) {
        var value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if case .drawing(let path, let anchor)? = OutsideLink(value), path.hasPrefix("/") {
            value = OutsideLink.drawing(at: URL(fileURLWithPath: path), from: fileURL, anchor: anchor).string
        }
        var next = document.model
        guard (try? next.setURL(selection, to: value)) != nil else { NSSound.beep(); return }
        guard next != document.model else { return }
        document.commit(next, actionName: value.isEmpty ? "Remove Link" : "Link", undoManager: undoManager)
    }

    private func chooseDrawing() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "dottie") ?? .json]
        panel.directoryURL = fileURL?.deletingLastPathComponent()
        panel.prompt = "Link"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        setURL(OutsideLink.drawing(at: url, from: fileURL).string)
    }

    /// The link the selection shares, if every selected element has the same one.
    private var selectedLink: UUID? {
        guard let first = selected.first?.link, selected.allSatisfy({ $0.link == first }) else { return nil }
        return first
    }

    private struct LinkTarget: Identifiable { var id: UUID; var title: String }

    /// Shapes with an anchor or text, outside the selection, by title: what a link can point at. This page's
    /// come first; other pages' follow in tab order, prefixed with the page name.
    private var linkTargets: [LinkTarget] {
        let here = document.model.id
        let pages = [document.model] + document.file.pages.filter { $0.id != here }
        var out: [LinkTarget] = []
        for page in pages {
            let prefix = page.id == here ? "" : page.name + " › "
            out += page.elements
                .filter { $0.kind != .connector && !selection.contains($0.id) && !(($0.anchor ?? $0.text) ?? "").isEmpty }
                .map { LinkTarget(id: $0.id, title: $0.displayTitle) }
                .sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
                .map { LinkTarget(id: $0.id, title: prefix + $0.title) }
            if out.count >= Self.linkTargetLimit { break }
        }
        return Array(out.prefix(Self.linkTargetLimit))
    }

    /// The title of an element anywhere in the file, with its page name when it is not on this page.
    private func linkTitle(_ id: UUID) -> String? {
        guard let i = document.file.pageIndex(containing: id), let e = document.file.pages[i].elements.first(where: { $0.id == id })
        else { return nil }
        let page = document.file.pages[i]
        return page.id == document.model.id ? e.displayTitle : page.name + " › " + e.displayTitle
    }

    private var linkBinding: Binding<UUID?> {
        Binding(get: { selectedLink },
                set: { target in
                    var next = document.model
                    guard (try? next.setLink(selection, to: target, otherPages: document.file.pages)) != nil else { return }
                    document.commit(next, actionName: target == nil ? "Remove Link" : "Link", undoManager: undoManager)
                })
    }
}

/// Guides by number: type a position, add one at an exact place, delete, or lock them all.
struct GuidesEditor: View {
    @ObservedObject var document: DrawingDocument
    var undoManager: UndoManager?
    @State private var newValue = 0.0

    private func edit(_ name: String, _ change: (inout DottieDocument) -> Void) {
        var next = document.model
        change(&next)
        if next.guidesX?.isEmpty == true { next.guidesX = nil }
        if next.guidesY?.isEmpty == true { next.guidesY = nil }
        document.commit(next, actionName: name, undoManager: undoManager)
    }

    private func row(_ title: String, vertical: Bool, index: Int, value: Double) -> some View {
        HStack {
            Text(title).foregroundStyle(.secondary).frame(width: 20, alignment: .leading)
            TextField("", value: Binding(get: { value }, set: { v in
                edit("Move Guide") { vertical ? ($0.guidesX?[index] = v) : ($0.guidesY?[index] = v) }
            }), format: .number.precision(.fractionLength(0...2)))
            .textFieldStyle(.roundedBorder)
            .disabled(document.model.guidesLocked == true)
            IconButton("xmark.circle", help: "Remove guide") {
                edit("Remove Guide") { if vertical { _ = $0.guidesX?.remove(at: index) } else { _ = $0.guidesY?.remove(at: index) } }
            }
        }
    }

    var body: some View {
        let xs = document.model.guidesX ?? [], ys = document.model.guidesY ?? []
        Toggle("Lock guides", isOn: Binding(get: { document.model.guidesLocked == true },
                                            set: { on in edit(on ? "Lock Guides" : "Unlock Guides") { $0.guidesLocked = on ? true : nil } }))
        ForEach(Array(xs.enumerated()), id: \.offset) { i, v in row("X", vertical: true, index: i, value: v) }
        ForEach(Array(ys.enumerated()), id: \.offset) { i, v in row("Y", vertical: false, index: i, value: v) }
        HStack {
            TextField("Position", value: $newValue, format: .number).textFieldStyle(.roundedBorder)
            Button("X") { edit("Add Guide") { $0.guidesX = ($0.guidesX ?? []) + [newValue] } }.help("Add a vertical guide at this x")
            Button("Y") { edit("Add Guide") { $0.guidesY = ($0.guidesY ?? []) + [newValue] } }.help("Add a horizontal guide at this y")
        }
        .disabled(document.model.guidesLocked == true)
        if !xs.isEmpty || !ys.isEmpty {
            Button("Clear Guides") { edit("Clear Guides") { $0.guidesX = nil; $0.guidesY = nil } }
                .disabled(document.model.guidesLocked == true)
        }
    }
}

/// Add / hide / lock / rename / reorder layers. The highlighted layer receives new shapes. Each layer
/// unfolds to its elements, front first; drag elements onto another element to restack them, or onto
/// a layer to move them there.
struct LayersSection: View {
    @ObservedObject var document: DrawingDocument
    var selection: Set<UUID>
    @Binding var activeLayer: UUID?
    var undoManager: UndoManager?
    var onSelect: (Set<UUID>) -> Void
    @State private var expanded: Set<UUID> = []
    /// The layer whose name field Rename… in its context menu focuses.
    @State private var renaming: UUID?

    private static let dragPrefix = "dottie-elements:"
    private static let rowLimit = 300

    private var layers: [Layer] { document.model.layers }
    private var current: UUID { activeLayer.flatMap { id in layers.first { $0.id == id }?.id } ?? layers.last?.id ?? UUID() }

    private func edit(_ name: String, _ change: (inout DottieDocument) -> Void) {
        var next = document.model
        change(&next)
        document.commit(next, actionName: name, undoManager: undoManager)
    }

    /// Element ids carried by a drop, groups expanded.
    private func dropped(_ items: [String]) -> Set<UUID> {
        var ids = Set<UUID>()
        for s in items where s.hasPrefix(Self.dragPrefix) {
            for part in s.dropFirst(Self.dragPrefix.count).split(separator: ",") { if let u = UUID(uuidString: String(part)) { ids.insert(u) } }
        }
        return document.model.expandingGroups(ids)
    }

    private func dragString(for id: UUID) -> String {
        let ids = selection.contains(id) ? selection : [id]
        return Self.dragPrefix + ids.map(\.uuidString).joined(separator: ",")
    }

    /// The same commands as the buttons under the list, for the layer right-clicked rather than the active one.
    @ViewBuilder private func layerMenu(_ layer: Layer) -> some View {
        let i = layers.firstIndex { $0.id == layer.id } ?? 0
        Button("Rename…") { renaming = layer.id }
        Button(layer.visible ? "Hide" : "Show") { edit("Toggle Layer Visibility") { $0.editLayer(layer.id) { $0.visible.toggle() } } }
        Button(layer.locked ? "Unlock" : "Lock") { edit("Toggle Layer Lock") { $0.editLayer(layer.id) { $0.locked.toggle() } } }
        Divider()
        Button("Move Up") { edit("Move Layer Up") { $0.moveLayer(layer.id, by: 1) } }
            .disabled(i == layers.count - 1)
        Button("Move Down") { edit("Move Layer Down") { $0.moveLayer(layer.id, by: -1) } }
            .disabled(i == 0)
        Button("Move Selection Here") { edit("Move to Layer") { $0.move(selection, toLayer: layer.id) } }
            .disabled(selection.isEmpty)
        Divider()
        Button("New Layer") { edit("Add Layer") { activeLayer = $0.addLayer(above: layer.id) } }
        Button("Delete Layer") { edit("Delete Layer") { if $0.removeLayer(layer.id), activeLayer == layer.id { activeLayer = nil } } }
            .disabled(layers.count < 2)
    }

    /// How many containers `e` is inside.
    private func containerDepth(_ e: Element) -> Int {
        var d = 0, at = e.containerID, seen = Set<UUID>()
        while let id = at, seen.insert(id).inserted, let up = document.model.elements.first(where: { $0.id == id }) { d += 1; at = up.containerID }
        return d
    }

    /// Putting an element in a container or taking it out.
    @ViewBuilder private func containerMenu(_ e: Element) -> some View {
        let page = document.model
        let banned = page.descendants(of: e.id).union([e.id])
        let containers = page.elements.filter { $0.container != nil && !banned.contains($0.id) }
        if e.kind != .connector, !containers.isEmpty {
            Menu("Put in Container") {
                ForEach(containers) { c in
                    Button(c.text ?? "Untitled container") { edit("Put in Container") { try? DiagramOps.setParent(&$0, id: e.id, parent: c.id) } }
                }
            }
        }
        if e.containerID != nil {
            Button("Take Out of Container") { edit("Take Out of Container") { try? DiagramOps.setParent(&$0, id: e.id, parent: nil) } }
        }
    }

    var body: some View {
        let byLayer = Dictionary(grouping: document.model.elements, by: \.layerID)
        Section("Layers") {
            // Front-most layer first, like every layers panel.
            ForEach(layers.reversed()) { layer in
                let members = byLayer[layer.id] ?? []
                LayerRow(layer: layer, isActive: layer.id == current, count: members.count,
                         isExpanded: expanded.contains(layer.id),
                         toggleExpanded: { if !expanded.insert(layer.id).inserted { expanded.remove(layer.id) } },
                         select: { activeLayer = layer.id },
                         rename: { n in edit("Rename Layer") { $0.editLayer(layer.id) { $0.name = n } } },
                         toggleVisible: { edit("Toggle Layer Visibility") { $0.editLayer(layer.id) { $0.visible.toggle() } } },
                         toggleLocked: { edit("Toggle Layer Lock") { $0.editLayer(layer.id) { $0.locked.toggle() } } },
                         renameRequested: renaming == layer.id, didStartRename: { renaming = nil })
                    .contextMenu { layerMenu(layer) }
                    .dropDestination(for: String.self) { items, _ in
                        let ids = dropped(items)
                        guard !ids.isEmpty else { return false }
                        edit("Move to Layer") { $0.move(ids, toLayer: layer.id, inFrontOf: nil) }
                        return true
                    }
                if expanded.contains(layer.id) {
                    ForEach(Array(members.reversed().prefix(Self.rowLimit))) { e in
                        ElementRow(element: e, isSelected: selection.contains(e.id))
                            // Inside a container, indented under it (ADR 0006).
                            .padding(.leading, Double(containerDepth(e)) * 14)
                            .contextMenu { containerMenu(e) }
                            .onTapGesture { onSelect(document.model.expandingGroups([e.id])) }
                            .draggable(dragString(for: e.id))
                            .dropDestination(for: String.self) { items, _ in
                                let ids = dropped(items)
                                guard !ids.isEmpty else { return false }
                                edit("Reorder") { $0.move(ids, toLayer: layer.id, inFrontOf: e.id) }
                                return true
                            }
                    }
                    if members.count > Self.rowLimit {
                        Text("and \(members.count - Self.rowLimit) more").font(.caption).foregroundStyle(.secondary)
                            .padding(.leading, 22)
                    }
                }
            }
            HStack {
                Button { edit("Add Layer") { activeLayer = $0.addLayer(above: current) } } label: { Image(systemName: "plus") }
                    .help("Add layer")
                Button { edit("Delete Layer") { if $0.removeLayer(current) { activeLayer = nil } } } label: { Image(systemName: "minus") }
                    .help("Delete layer (its shapes move to the layer below)")
                    .disabled(layers.count < 2)
                Button { edit("Move Layer Up") { $0.moveLayer(current, by: 1) } } label: { Image(systemName: "arrow.up") }
                    .help("Bring layer forward")
                Button { edit("Move Layer Down") { $0.moveLayer(current, by: -1) } } label: { Image(systemName: "arrow.down") }
                    .help("Send layer backward")
                Spacer()
                Button("Move selection here") { edit("Move to Layer") { $0.move(selection, toLayer: current) } }
                    .disabled(selection.isEmpty)
            }
            .buttonStyle(.borderless)
        }
    }
}

/// The selected element's anchor. Committed on Return or when the field loses focus, so typing is one undo step.
private struct AnchorField: View {
    var element: Element
    var commit: (String) -> Void
    @State private var text = ""
    @FocusState private var focused: Bool

    var body: some View {
        TextField("Anchor", text: $text, prompt: Text("Not shown on the canvas"))
            .focused($focused)
            .onSubmit(save)
            .onChange(of: focused) { _, now in if !now { save() } }
            .onAppear { text = element.anchor ?? "" }
            .onChange(of: element.id) { _, _ in text = element.anchor ?? "" }
            .onChange(of: element.anchor) { _, n in if !focused { text = n ?? "" } }
            .help("A hidden label for finding this element in the Layers panel and the Link list")
    }

    private func save() {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed != (element.anchor ?? "") { commit(trimmed) }
    }
}

extension Element {
    /// How an element is named in lists: its anchor, the first line of its text, or its kind.
    var displayTitle: String {
        if let n = anchor, !n.isEmpty { return String(n.prefix(28)) }
        if let t = text?.split(separator: "\n").first, !t.isEmpty { return String(t.prefix(28)) }
        switch kind {
        case .path: return "Shape"
        case .freehand: return "Stroke"
        default: return kind.rawValue.capitalized
        }
    }
}

private struct ElementRow: View {
    var element: Element
    var isSelected: Bool
    @State private var isHovered = false

    private var symbol: String {
        switch element.kind {
        case .rectangle: "rectangle"
        case .ellipse: "circle"
        case .diamond: "diamond"
        case .text: "textformat"
        case .note: "note.text"
        case .connector: "arrow.right"
        case .freehand: "scribble"
        case .path: "scribble.variable"
        case .image: "photo"
        case .symbol: "square.on.square.dashed"
        }
    }

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: symbol).frame(width: 16).foregroundStyle(.secondary)
            Text(element.displayTitle).lineLimit(1).font(.callout)
            Spacer(minLength: 0)
        }
        .padding(.vertical, 1)
        .padding(.leading, 22)
        .padding(.horizontal, 4)
        .background(
            RoundedRectangle(cornerRadius: 5)
                .fill(isSelected ? Color.accentColor.opacity(0.18) : (isHovered ? Color.primary.opacity(0.06) : .clear))
        )
        .contentShape(Rectangle())
        .onHover { isHovered = $0 }
    }
}

private struct LayerRow: View {
    var layer: Layer
    var isActive: Bool
    var count: Int
    var isExpanded: Bool
    var toggleExpanded: () -> Void
    var select: () -> Void
    var rename: (String) -> Void
    var toggleVisible: () -> Void
    var toggleLocked: () -> Void
    /// The context menu's Rename… asked for the name field; `didStartRename` says it has focus.
    var renameRequested = false
    var didStartRename: () -> Void = {}
    @State private var name = ""
    @State private var isHovered = false
    @FocusState private var nameFocused: Bool

    var body: some View {
        HStack(spacing: 6) {
            DisclosureButton(isExpanded: isExpanded, expandHelp: "Show elements", collapseHelp: "Hide elements", action: toggleExpanded)
            Button(action: toggleVisible) { Image(systemName: layer.visible ? "eye" : "eye.slash") }
                .help(layer.visible ? "Hide layer" : "Show layer")
            Button(action: toggleLocked) { Image(systemName: layer.locked ? "lock.fill" : "lock.open") }
                .help(layer.locked ? "Unlock layer" : "Lock layer")
            TextField("Layer", text: $name)
                .textFieldStyle(.plain)
                .focused($nameFocused)
                .onSubmit { if name != layer.name, !name.isEmpty { rename(name) } else { name = layer.name } }
            Text("\(count)").font(.caption).foregroundStyle(.secondary).monospacedDigit()
        }
        .buttonStyle(.borderless)
        .padding(.vertical, 2)
        .padding(.horizontal, 4)
        .background(
            RoundedRectangle(cornerRadius: 5)
                .fill(isActive ? Color.accentColor.opacity(0.18) : (isHovered ? Color.primary.opacity(0.06) : .clear))
        )
        .contentShape(Rectangle())
        .onHover { isHovered = $0 }
        .onTapGesture(perform: select)
        .onAppear { name = layer.name }
        .onChange(of: layer.name) { _, n in name = n }
        .onChange(of: renameRequested) { _, now in if now { nameFocused = true; didStartRename() } }
        .opacity(layer.visible ? 1 : 0.55)
    }
}

extension Style {
    /// `opacity` as a slider value: 1 (the default) is stored as nil.
    var opacityLevel: Double {
        get { opacity ?? 1 }
        set { opacity = newValue >= 0.999 ? nil : max(0, newValue) }
    }
}

/// The last posed frame and what it was posed from.
final class FrameCache {
    private var page: DottieDocument?
    private var time = 0.0
    private var frame: DottieDocument?

    func frame(of page: DottieDocument, at t: Double) -> DottieDocument {
        if let frame, t == time, page == self.page { return frame }
        let f = page.posed(at: t, state: .all)
        self.page = page; time = t; frame = f
        return f
    }
}
