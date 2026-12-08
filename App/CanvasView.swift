import AppKit
import UniformTypeIdentifiers
import SwiftUI
import DottieKit

/// A stencil item dragged out of the library panel.
struct DraggedStencil: Codable {
    static let typeIdentifier = "tech.phin.dottie.stencil"
    var item: StencilItem
    var keepOriginalColors: Bool
}

/// Asks the canvas to put a stencil item or an extension shape at the middle of the view.
struct PlaceRequest: Equatable {
    enum Source: Equatable {
        case stencil(StencilItem, keepOriginalColors: Bool)
        case extensionShape(extensionID: String, shape: String)
    }
    var id = UUID()
    var source: Source
}

/// Where a link badge goes: a shape in this drawing, or somewhere outside it (`Element.url`).
enum LinkGoal: Equatable {
    case element(UUID)
    case outside(OutsideLink)

    /// The link `e` follows, if it has one: its `link` to a shape, else its `url`.
    init?(_ e: Element) {
        if let t = e.link { self = .element(t) } else if let o = e.outsideLink { self = .outside(o) } else { return nil }
    }
}

/// Asks the canvas to follow a link to `target`, as clicking its badge would.
struct JumpRequest: Equatable {
    var id = UUID()
    var target: UUID
}

/// Asks the canvas to change its zoom level from SwiftUI controls (such as the bottom status bar).
struct ZoomRequest: Equatable {
    enum Action: Equatable {
        case zoomIn, zoomOut, actualSize, zoomToFit, set(CGFloat), centerOn(CGPoint)
    }
    var id = UUID()
    var action: Action
}

/// Which edge(s) a resize handle moves: -1 = min side, 1 = max side, 0 = unchanged.
struct Handle: Equatable {
    var hx: Int, hy: Int
    static let all: [Handle] = [(-1, -1), (0, -1), (1, -1), (-1, 0), (1, 0), (-1, 1), (0, 1), (1, 1)].map { Handle(hx: $0.0, hy: $0.1) }

    func point(in r: CGRect) -> CGPoint {
        CGPoint(x: hx < 0 ? r.minX : hx > 0 ? r.maxX : r.midX,
                y: hy < 0 ? r.minY : hy > 0 ? r.maxY : r.midY)
    }

    func resized(_ r: CGRect, by d: CGPoint) -> CGRect {
        var minX = r.minX, maxX = r.maxX, minY = r.minY, maxY = r.maxY
        if hx < 0 { minX += d.x } else if hx > 0 { maxX += d.x }
        if hy < 0 { minY += d.y } else if hy > 0 { maxY += d.y }
        return CGRect(x: min(minX, maxX), y: min(minY, maxY), width: abs(maxX - minX), height: abs(maxY - minY))
    }
}

enum CanvasGesture {
    case creating(Element)
    case moving
    case resizing(id: UUID, handle: Handle, original: CGRect)
    /// Dragging an extension shape's adjustment handle (by the handle's id in its extension).
    case adjusting(id: UUID, handle: String)
    case marquee
    case connecting(id: UUID)
    case endpoint(id: UUID, isStart: Bool)
    /// Dragging one of a connector's bend handles (a waypoint, a halfway point, an elbow segment).
    case bending(id: UUID, handle: Connector.BendHandle)
    case panning
    case drawing(id: UUID)
    case erasing
    /// Dragging a box over pictures to pixelate what it covers (`marqueeRect`).
    case redacting
    case editingPoint(id: UUID, index: Int)
    case rotating(id: UUID)
    case rotatingGroup(center: CGPoint, start: Double)
    /// A tool's own gesture (an extension tool's): the canvas hands the drag and the release to the tool, which
    /// adds what it draws on `layer`, with sketchy wobble from `seed`.
    case tool(Tool, layer: UUID, seed: UInt32)
    /// Dragging a ruler guide; `vertical` guides live in `guidesX`.
    case guide(vertical: Bool, index: Int)
    /// Dragging the camera's view while posing: by its edge (`corner` nil) to move it, or by a corner (0 top
    /// left, then clockwise) to resize it, keeping its shape.
    case camera(corner: Int?, original: CGRect, start: CGPoint)
}

/// Core Graphics canvas. Model coordinates are top-left origin, so the view is flipped.
final class CanvasNSView: NSView, NSTextFieldDelegate, NSMenuItemValidation {
    var model = DottieDocument() {
        willSet { if newValue.id != model.id { leavePage() } }
        didSet {
            needsDisplay = true; spatialStale = true; badgeCache = nil
            if model.id != oldValue.id { enterPage() }
            transient = model.transientElements
            if editor != nil { layoutEditor() } // a label colored while it is typed
        }
    }
    /// Elements that only exist in motion (packets): not drawn or clickable while editing, unless selected
    /// (from the timeline). A posed frame has no timeline, so none are hidden while posing.
    private var transient: Set<UUID> = []
    var hiddenInEditor: Set<UUID> { transient.subtracting(selection) }
    /// Built lazily for the current `model`. Panning and zooming reuse it; an edit marks it stale and
    /// the next use folds the changed elements in (or rebuilds when the structure changed).
    private var spatialCache: SpatialIndex?
    private var spatialStale = true
    var spatial: SpatialIndex {
        if var s = spatialCache {
            if !spatialStale { return s }
            spatialCache = nil // drop our reference so the update mutates in place instead of copying
            if s.update(to: model) { spatialCache = s; spatialStale = false; return s }
        }
        let s = SpatialIndex(model)
        spatialCache = s
        spatialStale = false
        return s
    }
    var showRulers = false { didSet { needsDisplay = true; placeRulerMarks() } }
    var showGrid = true { didSet { if showGrid != oldValue { needsDisplay = true } } }
    var gridStyle: CanvasGridStyle = .dots { didSet { if gridStyle != oldValue { needsDisplay = true } } }
    var paperGrain = false { didSet { if paperGrain != oldValue { needsDisplay = true } } }
    var onZoomChange: ((CGFloat) -> Void)?
    var handledZoom: UUID?
    /// Seconds into the page's animation while previewing it; nil while editing. A preview draws that frame and
    /// takes no edits, since shapes are not where the frame shows them.
    var playhead: Double? {
        didSet {
            guard playhead != oldValue else { return }
            // Nothing stays selected: menu commands would act on shapes the frame may not even show.
            if oldValue == nil { endEditing(); gesture = nil; marqueeRect = nil; if !selection.isEmpty { selection = [] } }
            needsDisplay = true
        }
    }
    private let rulerSize: CGFloat = 20
    /// Where the pointer is, in view coordinates, for the marks on the rulers; nil when it is outside the view.
    private var rulerCursor: CGPoint? { didSet { if rulerCursor != oldValue { placeRulerMarks() } } }
    /// The pointer's marks across the top and left rulers: views of their own, so following the pointer moves them
    /// without redrawing the canvas.
    private let rulerMarkX = RulerMark(), rulerMarkY = RulerMark()
    var tool: Tool = .select
    var onToolChange: ((Tool) -> Void)?
    var selection: Set<UUID> = [] { didSet { needsDisplay = true; onSelectionChange?(selection) } }
    var style = Style()
    var routing: Routing = .straight
    /// New elements go here when it is visible and unlocked; otherwise the first layer that is.
    var activeLayerID: UUID?

    var onPreview: ((DottieDocument) -> Void)?
    var onCommit: ((DottieDocument, String) -> Void)?
    var onSelectionChange: ((Set<UUID>) -> Void)?
    /// Leaves an animation preview (Esc).
    var onExitPreview: (() -> Void)?
    /// While posing, the time of the frame being edited (its edits become keyframes) and the page it was
    /// resolved from; a new frame is only loaded when either changes, never in the middle of a gesture.
    var poseTime: Double? { didSet { if poseTime != oldValue { needsDisplay = true } } }
    var poseSource: DottieDocument?
    /// While posing, faintly draw the frames just before and after, to see the motion around the pose.
    var onionSkin = false { didSet { if onionSkin != oldValue { needsDisplay = true } } }
    /// Called with the camera view dragged into place while posing; the window keys it at the pose time.
    var onCameraEdit: ((CGRect) -> Void)?
    /// The camera view mid-drag, drawn in place of the keyed one.
    private var cameraDraft: CGRect?

    /// The camera's view at the pose being edited, if the page has a camera.
    private var posedCameraView: CGRect? {
        guard let t = poseTime, let tl = poseSource?.timeline else { return nil }
        return tl.cameraView(at: t)
    }

    /// Which part of the camera view is under `p`: a corner (0 top left, clockwise), its edge (nil inside
    /// .some), or nothing. Inside the frame is left for the drawing.
    private func cameraHit(_ p: CGPoint, _ view: CGRect) -> Int?? {
        let corners = [CGPoint(x: view.minX, y: view.minY), CGPoint(x: view.maxX, y: view.minY),
                       CGPoint(x: view.maxX, y: view.maxY), CGPoint(x: view.minX, y: view.maxY)]
        if let i = corners.firstIndex(where: { hypot($0.x - p.x, $0.y - p.y) <= 8 / zoom }) { return .some(i) }
        let band = 5 / zoom
        if view.insetBy(dx: -band, dy: -band).contains(p), !view.insetBy(dx: band, dy: band).contains(p) { return .some(nil) }
        return nil
    }
    /// Shows another page; `model` is that page when it returns.
    var onShowPage: ((UUID) -> Void)?
    /// Edits the symbol an instance shows (double-clicking it).
    var onEditSymbol: ((UUID) -> Void)?
    /// `model` is a symbol being edited in its own right, not a page. Set before `model`.
    var showsSymbol = false
    /// The page holding a followable shape (on a visible layer), searching the whole file.
    var findPage: ((UUID) -> UUID?)?
    /// Whether an element exists anywhere in the file, so a paste keeps links to other pages.
    var elementExists: ((UUID) -> Bool)?
    /// The window's commands for a selection, for the context menu; nil leaves the canvas without one.
    var editorActions: ((Set<UUID>) -> EditorActions)?
    /// Links shapes on page `page` (not the one on screen) to `target`, as one undo step.
    var onLinkOtherPage: ((_ sources: Set<UUID>, _ page: UUID, _ target: UUID) -> Bool)?
    /// Follows a link out of the drawing: opens a web address, or another drawing at its anchor.
    var onOpenOutsideLink: ((OutsideLink) -> Void)?
    /// Whether a link out of the drawing leads nowhere (another drawing that isn't there).
    var outsideLinkBroken: ((OutsideLink) -> Bool)?
    /// The file the drawing is saved in, which links to other drawings start from.
    var linkBase: URL? { didSet { if linkBase != oldValue { linksElsewhereChanged() } } }

    /// Viewport offset in view points; model coordinates are unchanged by panning.
    private var pan: CGPoint = .zero { didSet { viewportChanged() } }
    /// view = model * zoom + pan
    private var zoom: CGFloat = 1 { didSet { viewportChanged() } }
    private let zoomRange: ClosedRange<CGFloat> = 0.1...8
    private var spaceDown = false { didSet { window?.invalidateCursorRects(for: self) } }
    private var panAnchor: (raw: CGPoint, pan: CGPoint) = (.zero, .zero)
    var gesture: CanvasGesture? { didSet { notifyInteraction() } }
    /// Where the press began, in view points, and whether it has since moved far enough to be a drag: a click
    /// whose finger slides a little moves nothing and draws no marquee.
    private var pressPoint: CGPoint = .zero
    private var dragging = false
    private static let dragThreshold: CGFloat = 3
    private var dragStart: CGPoint = .zero
    var baseline: DottieDocument?
    private var marqueeRect: CGRect?
    private var guides: [Snap.Guide] = []
    private var spacingGuides: [Snap.SpacingGuide] = []
    var strokePoints: [CGPoint] = []
    private var pasteStep = 0
    private var lastPasteChangeCount = -1
    static let pasteboardType = NSPasteboard.PasteboardType("tech.phin.dottie.elements")
    var hoverShapeID: UUID? { didSet { if oldValue != hoverShapeID { needsDisplay = true } } }
    /// Subtle hover outline for the shape under the cursor in Edit mode with the Select tool.
    private var selectHoverID: UUID? { didSet { if oldValue != selectHoverID { needsDisplay = true } } }
    /// A problem from an adjustment drag, reported to the console when the drag ends.
    private var adjustError: String?
    private var editor: NSTextField? { didSet { notifyInteraction() } }
    private var isInteracting = false
    private var editingID: UUID?
    private var editBase: DottieDocument? // set for new text so undo removes the box entirely

    /// Where the view was before each jump, for Back and Forward.
    private var backStack: [Viewport] = []
    private var forwardStack: [Viewport] = []
    private var jumpTimer: Timer?
    /// The elements a jump or live agent edit just landed on, pulsed with an expanding aura so the eye finds them.
    private var flashIDs: Set<UUID> = [] { didSet { needsDisplay = true } }
    private var flashProgress: CGFloat = 0
    private var flashTimer: Timer?
    private var flashToken = 0
    private var badgeCache: [LinkBadge]?
    /// The link of the shape under a ⌘-press, followed on release if the press did not turn into a drag.
    var pressedLink: LinkGoal?
    /// While set, the next click on a shape links these elements to it (Link to Element… in the context menu).
    /// It survives a page switch, so the target can be on another page.
    private var linkSources: Set<UUID>? {
        didSet { needsDisplay = true; window?.invalidateCursorRects(for: self); if linkSources == nil { linkSourcePage = nil } }
    }
    /// The page `linkSources` are on.
    private var linkSourcePage: UUID?
    /// Pan and zoom of the pages not on screen, restored when they come back.
    private var pageViewports: [UUID: Viewport] = [:]
    /// The last `JumpRequest` acted on, so a repeated SwiftUI update does not jump twice.
    var handledJump: UUID?
    /// The last `FlashRequest` acted on, so agent edit highlights fire once per edit.
    var handledFlash: UUID?
    /// The last `PlaceRequest` acted on, so a stencil is placed once however many update passes see it.
    var handledPlace: UUID?
    /// The document revision the link badges were last checked against.
    var fileRevision = -1

    // MARK: Design Mode
    var canvasMode: CanvasMode = .edit {
        didSet {
            if oldValue != canvasMode {
                designHoverID = nil
                designHoverPinID = nil
                designHoverBadge = false
                designRegionDraft = nil
                designLassoDraft = []
                designDraggingRegion = false
                designPressedShapeID = nil
                needsDisplay = true
                window?.invalidateCursorRects(for: self)
            }
        }
    }
    var designCommentArmed = false {
        didSet { if oldValue != designCommentArmed { window?.invalidateCursorRects(for: self) } }
    }
    var designLassoArmed = false {
        didSet { if oldValue != designLassoArmed { window?.invalidateCursorRects(for: self) } }
    }
    var designThreads: [DesignThread] = [] { didSet { if oldValue != designThreads { needsDisplay = true } } }
    var activeDesignThreadID: UUID? { didSet { if oldValue != activeDesignThreadID { needsDisplay = true } } }
    var onViewportChange: ((CGPoint, CGFloat) -> Void)?
    var onInteractionChange: ((Bool) -> Void)?
    var onOpenDesignThread: ((UUID) -> Void)?
    var onStartDesignComment: ((DesignThread.Anchor, CGPoint) -> Void)?
    var onDismissDesignThread: (() -> Void)?
    var onDesignDrillIn: ((UUID, UUID) -> Void)?
    var onToggleDesignCommentArmed: (() -> Void)?
    var onToggleDesignLassoArmed: (() -> Void)?
    var onDesignMenuAction: ((DesignMenuAction) -> Void)?

    private var designHoverID: UUID? {
        didSet {
            if oldValue != designHoverID {
                needsDisplay = true
                window?.invalidateCursorRects(for: self)
            }
        }
    }
    private var designHoverPinID: UUID? {
        didSet {
            if oldValue != designHoverPinID {
                needsDisplay = true
                window?.invalidateCursorRects(for: self)
            }
        }
    }
    private var designHoverBadge = false {
        didSet {
            if oldValue != designHoverBadge {
                needsDisplay = true
                window?.invalidateCursorRects(for: self)
            }
        }
    }
    private var designRegionDraft: CGRect?
    private var designLassoDraft: [CGPoint] = []
    private var designPressModelPoint: CGPoint = .zero
    private var designPressedShapeID: UUID?
    private var designDraggingRegion = false
    private var designHandledPress = false

    private let handleSize: CGFloat = 8
    /// Handle size in model units so handles stay the same size on screen at any zoom.
    var hs: CGFloat { handleSize / zoom }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    // MARK: Drawing

    // MARK: Design Mode Interaction & Overlay

    private func pinPoint(for el: Element) -> CGPoint {
        let r = el.kind == .connector ? Connector.bounds(of: el, in: model, index: model.elementIndex) : el.rotatedBounds
        return CGPoint(x: r.maxX, y: r.minY)
    }

    private func hoverCommentBadgeCenter(for el: Element) -> CGPoint {
        let r = el.kind == .connector ? Connector.bounds(of: el, in: model, index: model.elementIndex) : el.rotatedBounds
        return CGPoint(x: r.maxX - 10 / zoom, y: r.maxY - 10 / zoom)
    }

    private func designPinHit(_ p: CGPoint) -> UUID? {
        let radius = 15 / zoom
        for t in designThreads.reversed() {
            let pt = t.pinPoint(in: model)
            if hypot(p.x - pt.x, p.y - pt.y) <= radius { return t.id }
        }
        return nil
    }

    private func designHoveringLinkedShape() -> Bool {
        guard let hid = designHoverID,
              let el = model.elements.first(where: { $0.id == hid }) else { return false }
        return el.link != nil || el.outsideLink != nil
    }

    private func handleDesignMouseDown(_ event: NSEvent) {
        let p = point(event)
        designPressModelPoint = p
        designDraggingRegion = false
        designRegionDraft = nil
        designPressedShapeID = nil
        designHandledPress = false

        if let tid = designPinHit(p) {
            designHandledPress = true
            onOpenDesignThread?(tid)
            return
        }
        // Quick '+' comment badge on a hovered linked shape.
        if let hid = designHoverID,
           let el = model.elements.first(where: { $0.id == hid }),
           (el.link != nil || el.outsideLink != nil) {
            let badge = hoverCommentBadgeCenter(for: el)
            if hypot(p.x - badge.x, p.y - badge.y) <= 13 / zoom {
                designHandledPress = true
                selection = [hid]
                onStartDesignComment?(.element(hid), pinPoint(for: el))
                return
            }
        }
        designPressedShapeID = spatial.element(at: p, in: model, skipping: hiddenInEditor, tolerance: 8 / zoom)?.id
    }

    private func handleDesignMouseDragged(_ event: NSEvent) {
        guard !designHandledPress else { return }
        let raw = convert(event.locationInWindow, from: nil)
        if !designDraggingRegion {
            guard hypot(raw.x - pressPoint.x, raw.y - pressPoint.y) >= 6 else { return }
            designDraggingRegion = true
            if designLassoArmed { designLassoDraft = [designPressModelPoint] }
        }
        let q = point(event)
        if designLassoArmed {
            if let last = designLassoDraft.last {
                if hypot(q.x - last.x, q.y - last.y) >= 4 / zoom {
                    designLassoDraft.append(q)
                }
            } else {
                designLassoDraft = [q]
            }
        } else {
            designRegionDraft = CGRect(
                x: min(designPressModelPoint.x, q.x),
                y: min(designPressModelPoint.y, q.y),
                width: abs(q.x - designPressModelPoint.x),
                height: abs(q.y - designPressModelPoint.y)
            )
        }
        needsDisplay = true
    }

    private func handleDesignMouseUp(_ event: NSEvent) {
        defer {
            designDraggingRegion = false
            designRegionDraft = nil
            designLassoDraft = []
            designPressedShapeID = nil
            designHandledPress = false
            needsDisplay = true
        }
        if designHandledPress { return }
        if designDraggingRegion, designLassoArmed, designLassoDraft.count >= 3,
           let bounds = DesignThread.boundingRect(of: designLassoDraft), bounds.width > 4, bounds.height > 4 {
            onStartDesignComment?(.lasso(designLassoDraft), CGPoint(x: bounds.maxX, y: bounds.minY))
            return
        }
        if designDraggingRegion, let rect = designRegionDraft, rect.width > 4, rect.height > 4 {
            onStartDesignComment?(.region(rect), CGPoint(x: rect.maxX, y: rect.minY))
            return
        }
        if let id = designPressedShapeID, let el = model.elements.first(where: { $0.id == id }) {
            if designCommentArmed || event.modifierFlags.contains(.option) {
                selection = [id]
                onStartDesignComment?(.element(id), pinPoint(for: el))
                return
            }
            if let linkTarget = el.link {
                let sourcePage = model.id
                let targetPage = findPage?(linkTarget)
                if jump(to: linkTarget), let targetPage, targetPage != sourcePage {
                    onDesignDrillIn?(sourcePage, targetPage)
                }
                return
            }
            if let outside = el.outsideLink {
                onOpenOutsideLink?(outside)
                return
            }
            selection = [id]
            onStartDesignComment?(.element(id), pinPoint(for: el))
            return
        }
        if designCommentArmed {
            onStartDesignComment?(.point(designPressModelPoint), designPressModelPoint)
        } else {
            selection = []
            onDismissDesignThread?()
        }
    }

    private func drawDesignOverlay(_ ctx: CGContext, accent: NSColor) {
        let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua

        // 1. Existing region & lasso highlights
        for t in designThreads {
            let isActive = t.id == activeDesignThreadID
            let isHovered = t.id == designHoverPinID
            let isDraft = t.status == .open && t.submittedAt == nil
            let color = designStatusColor(t.status, accent: accent)
            let fillAlpha: CGFloat = isActive ? 0.14 : (isHovered ? 0.10 : (t.status == .resolved ? 0.035 : 0.06))
            let strokeAlpha: CGFloat = isActive ? 0.92 : (isHovered ? 0.78 : (isDraft ? 0.48 : (t.status == .resolved ? 0.35 : 0.58)))
            switch t.anchor {
            case .region(let rect):
                ctx.saveGState()
                ctx.setFillColor(color.withAlphaComponent(fillAlpha).cgColor)
                ctx.fill(rect)
                ctx.setStrokeColor(color.withAlphaComponent(strokeAlpha).cgColor)
                ctx.setLineWidth((isActive ? 2.0 : 1.25) / zoom)
                ctx.setLineDash(phase: 0, lengths: [6 / zoom, 4 / zoom])
                ctx.stroke(rect)
                ctx.restoreGState()
            case .lasso(let pts) where pts.count >= 3:
                ctx.saveGState()
                ctx.beginPath()
                ctx.addLines(between: pts)
                ctx.closePath()
                ctx.setFillColor(color.withAlphaComponent(fillAlpha).cgColor)
                ctx.fillPath()
                ctx.beginPath()
                ctx.addLines(between: pts)
                ctx.closePath()
                ctx.setStrokeColor(color.withAlphaComponent(strokeAlpha).cgColor)
                ctx.setLineWidth((isActive ? 2.0 : 1.25) / zoom)
                ctx.setLineDash(phase: 0, lengths: [6 / zoom, 4 / zoom])
                ctx.strokePath()
                ctx.restoreGState()
            default:
                continue
            }
        }

        // 2. Active hover ring + quick '+' comment affordance on linked shapes
        if let hid = designHoverID, let el = model.elements.first(where: { $0.id == hid }) {
            let r = el.kind == .connector ? Connector.bounds(of: el, in: model, index: model.elementIndex) : el.rotatedBounds
            let isLinked = el.link != nil || el.outsideLink != nil
            ctx.saveGState()
            ctx.setStrokeColor(accent.withAlphaComponent(isLinked ? 0.85 : 0.45).cgColor)
            ctx.setLineWidth((isLinked ? 2.0 : 1.4) / zoom)
            ctx.stroke(r.insetBy(dx: -3 / zoom, dy: -3 / zoom))
            ctx.restoreGState()

            if isLinked {
                let c = hoverCommentBadgeCenter(for: el)
                ctx.saveGState()
                ctx.translateBy(x: c.x, y: c.y)
                ctx.scaleBy(x: 1 / zoom, y: 1 / zoom)
                let rad: CGFloat = designHoverBadge ? 10.5 : 9.5
                let circle = CGRect(x: -rad, y: -rad, width: rad * 2, height: rad * 2)
                ctx.setShadow(offset: CGSize(width: 0, height: -1), blur: 3,
                              color: NSColor.black.withAlphaComponent(isDark ? 0.45 : 0.18).cgColor)
                ctx.setFillColor((designHoverBadge ? accent : NSColor.windowBackgroundColor.withAlphaComponent(0.96)).cgColor)
                ctx.fillEllipse(in: circle)
                ctx.setShadow(offset: .zero, blur: 0, color: nil)
                ctx.setStrokeColor((designHoverBadge ? canvasBackground : accent).cgColor)
                ctx.setLineWidth(1.5)
                ctx.strokeEllipse(in: circle)
                // Crisp screen-space '+' glyph
                ctx.setStrokeColor((designHoverBadge ? NSColor.white : accent).cgColor)
                ctx.setLineWidth(1.6)
                ctx.setLineCap(.round)
                let arm: CGFloat = 3.8
                ctx.move(to: CGPoint(x: -arm, y: 0)); ctx.addLine(to: CGPoint(x: arm, y: 0))
                ctx.move(to: CGPoint(x: 0, y: -arm)); ctx.addLine(to: CGPoint(x: 0, y: arm))
                ctx.strokePath()
                ctx.restoreGState()
            }
        }

        // 3. Numbered comment pins (drawn in 1:1 screen points so typography & rings stay crisp at every zoom level)
        for (idx, t) in designThreads.enumerated() {
            let pt = t.pinPoint(in: model)
            let isActive = t.id == activeDesignThreadID
            let isHovered = t.id == designHoverPinID
            let isDraft = t.status == .open && t.submittedAt == nil
            let isResolved = t.status == .resolved
            let isWorking = t.status == .working
            let rad: CGFloat = isActive ? 13.0 : (isHovered ? 12.0 : 11.0)
            let fill = designStatusColor(t.status, accent: accent)

            ctx.saveGState()
            ctx.translateBy(x: pt.x, y: pt.y)
            ctx.scaleBy(x: 1 / zoom, y: 1 / zoom)

            // Outer status/focus halo
            if isActive || isWorking || isHovered {
                let haloRad = rad + (isActive ? 4.0 : 3.0)
                let haloRect = CGRect(x: -haloRad, y: -haloRad, width: haloRad * 2, height: haloRad * 2)
                let haloAlpha: CGFloat = isActive ? 0.28 : (isWorking ? 0.24 : 0.16)
                ctx.setFillColor(fill.withAlphaComponent(haloAlpha).cgColor)
                ctx.fillEllipse(in: haloRect)
            }

            let circle = CGRect(x: -rad, y: -rad, width: rad * 2, height: rad * 2)
            ctx.setShadow(offset: CGSize(width: 0, height: -1.5), blur: isActive ? 6 : 4,
                          color: NSColor.black.withAlphaComponent(isDark ? 0.5 : 0.24).cgColor)
            let fillAlpha: CGFloat = isResolved ? 0.72 : (isDraft ? 0.84 : 1.0)
            ctx.setFillColor(fill.withAlphaComponent(fillAlpha).cgColor)
            ctx.fillEllipse(in: circle)
            ctx.setShadow(offset: .zero, blur: 0, color: nil)

            // Cutout border adapts to canvas theme for crisp legibility in both light and dark modes
            let ringColor = isDark ? canvasBackground.blended(withFraction: 0.25, of: .white) ?? canvasBackground : NSColor.white
            ctx.setStrokeColor(ringColor.cgColor)
            ctx.setLineWidth(isActive ? 2.25 : 1.75)
            if isDraft {
                ctx.setLineDash(phase: 0, lengths: [3.0, 2.0])
            }
            ctx.strokeEllipse(in: circle)
            ctx.setLineDash(phase: 0, lengths: [])

            if isResolved {
                // Crisp checkmark for resolved pins
                ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.95).cgColor)
                ctx.setLineWidth(1.8)
                ctx.setLineCap(.round)
                ctx.setLineJoin(.round)
                ctx.move(to: CGPoint(x: -3.5, y: 0.2))
                ctx.addLine(to: CGPoint(x: -1.0, y: 2.8))
                ctx.addLine(to: CGPoint(x: 3.8, y: -2.6))
                ctx.strokePath()
            } else {
                let num = "\(idx + 1)" as NSString
                let fontSize: CGFloat = idx >= 9 ? 9.5 : 10.5
                let attrs: [NSAttributedString.Key: Any] = [
                    .font: NSFont.monospacedDigitSystemFont(ofSize: fontSize, weight: .bold),
                    .foregroundColor: NSColor.white,
                ]
                let sz = num.size(withAttributes: attrs)
                num.draw(at: CGPoint(x: -sz.width / 2, y: -sz.height / 2), withAttributes: attrs)
            }
            ctx.restoreGState()
        }

        // 4. Live region marquee or freehand lasso while dragging
        if designLassoDraft.count >= 2 {
            // Highlight shapes currently captured inside the lasso polygon.
            if designLassoDraft.count >= 3 {
                let visible = Set(model.layers.filter(\.visible).map(\.id))
                ctx.saveGState()
                ctx.setStrokeColor(accent.withAlphaComponent(0.75).cgColor)
                ctx.setLineWidth(2 / zoom)
                for el in model.elements where visible.contains(el.layerID) && el.kind != .connector {
                    if DesignThread.polygon(designLassoDraft, intersects: el.rotatedBounds) {
                        ctx.stroke(el.rotatedBounds.insetBy(dx: -3 / zoom, dy: -3 / zoom))
                    }
                }
                ctx.restoreGState()
            }
            ctx.saveGState()
            ctx.beginPath()
            ctx.addLines(between: designLassoDraft)
            ctx.closePath()
            ctx.setFillColor(accent.withAlphaComponent(0.10).cgColor)
            ctx.fillPath()
            ctx.beginPath()
            ctx.addLines(between: designLassoDraft)
            ctx.closePath()
            ctx.setStrokeColor(accent.cgColor)
            ctx.setLineWidth(1.6 / zoom)
            ctx.setLineDash(phase: 0, lengths: [6 / zoom, 4 / zoom])
            ctx.strokePath()
            ctx.restoreGState()
        } else if let draft = designRegionDraft {
            ctx.saveGState()
            ctx.setFillColor(accent.withAlphaComponent(0.10).cgColor)
            ctx.fill(draft)
            ctx.setStrokeColor(accent.cgColor)
            ctx.setLineWidth(1.5 / zoom)
            ctx.setLineDash(phase: 0, lengths: [6 / zoom, 4 / zoom])
            ctx.stroke(draft)
            ctx.restoreGState()
        }
    }

    private func designStatusColor(_ status: DesignThread.Status, accent: NSColor) -> NSColor {
        switch status {
        case .open: accent
        case .working: .systemOrange
        case .answered: .systemGreen
        case .resolved: .systemGray
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        canvasBackground.setFill(); dirtyRect.fill()
        if paperGrain {
            drawPaperGrain(ctx, in: dirtyRect)
        }
        ctx.saveGState()
        ctx.translateBy(x: pan.x, y: pan.y)
        ctx.scaleBy(x: zoom, y: zoom)
        // Only what the dirty rectangle shows, in model units, found through the spatial index.
        let visible = CGRect(x: (dirtyRect.minX - pan.x) / zoom, y: (dirtyRect.minY - pan.y) / zoom,
                             width: dirtyRect.width / zoom, height: dirtyRect.height / zoom)
        if let t = playhead, model.timeline != nil {
            Renderer.draw(model.resolved(at: t), in: ctx, background: canvasBackground.cgColor, clip: visible,
                          zoom: Double(zoom), ink: canvasInk)
            ctx.restoreGState()
            return
        }
        if showGrid {
            drawCanvasGrid(ctx, in: visible)
        }
        // The label being edited is drawn by the editor instead, so the old text does not show through.
        var drawn = model
        if let id = editingID, let i = drawn.elements.firstIndex(where: { $0.id == id }) { drawn.elements[i].text = nil }
        let hidden = hiddenInEditor
        if onionSkin, let t = poseTime, let base = poseSource, let tl = base.timeline {
            // Two frames apart, fading with distance; skipped past either end of the timeline.
            let step = 2 / max(tl.fps, 1)
            for (offset, alpha) in [(-2.0, 0.1), (2.0, 0.1), (-1.0, 0.22), (1.0, 0.22)] {
                let at = t + offset * step
                guard at >= 0, at <= tl.duration else { continue }
                ctx.saveGState()
                ctx.setAlpha(alpha)
                ctx.beginTransparencyLayer(auxiliaryInfo: nil)
                Renderer.draw(base.resolved(at: at), in: ctx, background: canvasBackground.cgColor, clip: visible,
                              zoom: Double(zoom), ink: canvasInk)
                ctx.endTransparencyLayer()
                ctx.restoreGState()
            }
        }
        // The spatial index holds the model's elements, label and all, so it is left out while editing.
        Renderer.draw(drawn, in: ctx, background: canvasBackground.cgColor, clip: visible,
                      zoom: Double(zoom), ink: canvasInk, spatial: editingID == nil ? spatial : nil, skipping: hidden,
                      symbolTime: poseTime ?? 0)

        // Ruler guides sit over the drawing and under the selection.
        if showRulers {
            ctx.setStrokeColor(NSColor.systemTeal.withAlphaComponent(0.85).cgColor)
            ctx.setLineWidth(1 / zoom)
            for x in model.guidesX ?? [] {
                ctx.move(to: CGPoint(x: x, y: visible.minY)); ctx.addLine(to: CGPoint(x: x, y: visible.maxY))
            }
            for y in model.guidesY ?? [] {
                ctx.move(to: CGPoint(x: visible.minX, y: y)); ctx.addLine(to: CGPoint(x: visible.maxX, y: y))
            }
            ctx.strokePath()
        }

        let accent = NSColor.controlAccentColor
        ctx.setStrokeColor(accent.cgColor)
        ctx.setLineWidth(1.5 / zoom)
        for e in model.elements where selection.contains(e.id) {
            if e.kind == .connector {
                ctx.addPath(Renderer.connectorPath(for: e, in: model))
                ctx.setLineWidth(e.style.strokeWidth + 4)
                ctx.setStrokeColor(accent.withAlphaComponent(0.3).cgColor)
                ctx.strokePath()
                ctx.setStrokeColor(accent.cgColor); ctx.setLineWidth(1.5 / zoom)
            } else {
                ctx.saveGState()
                ctx.translateBy(x: e.frame.midX, y: e.frame.midY); ctx.rotate(by: e.angle)
                ctx.translateBy(x: -e.frame.midX, y: -e.frame.midY)
                ctx.stroke(e.frame.insetBy(dx: -4, dy: -4))
                ctx.restoreGState()
            }
        }
        if let id = selectHoverID, canvasMode == .edit, tool == .select, gesture == nil, editor == nil,
           !selection.contains(id), let e = model.elements.first(where: { $0.id == id && $0.kind != .connector }) {
            ctx.saveGState()
            ctx.translateBy(x: e.frame.midX, y: e.frame.midY); ctx.rotate(by: e.angle)
            ctx.translateBy(x: -e.frame.midX, y: -e.frame.midY)
            let r = e.frame.insetBy(dx: -3 / zoom, dy: -3 / zoom)
            let radius = min(6 / zoom, min(r.width, r.height) * 0.2)
            let path = CGPath(roundedRect: r, cornerWidth: radius, cornerHeight: radius, transform: nil)
            ctx.setStrokeColor(accent.withAlphaComponent(0.38).cgColor)
            ctx.setLineWidth(1.5 / zoom)
            ctx.addPath(path)
            ctx.strokePath()
            ctx.restoreGState()
        }
        if let id = hoverShapeID, let e = model.elements.first(where: { $0.id == id }) {
            ctx.setLineWidth(2.5 / zoom)
            ctx.stroke(e.frame.insetBy(dx: -6, dy: -6))
            ctx.setFillColor(accent.cgColor)
            // The points a connector end snaps to: an extension shape's own, otherwise the four edge midpoints.
            for p in Connector.connectionPoints(e) {
                ctx.fillEllipse(in: CGRect(x: p.x - 3 / zoom, y: p.y - 3 / zoom, width: 6 / zoom, height: 6 / zoom))
            }
            ctx.setLineWidth(1.5 / zoom)
        }
        if let id = singleSelectionID, let c = model.elements.first(where: { $0.id == id }), c.kind == .connector {
            ctx.setFillColor(NSColor.white.cgColor)
            let (a, b) = Connector.endpoints(of: c, in: model)
            for p in [a, b] {
                let r = CGRect(x: p.x - 5 / zoom, y: p.y - 5 / zoom, width: 10 / zoom, height: 10 / zoom)
                ctx.fillEllipse(in: r); ctx.strokeEllipse(in: r)
            }
            // Bends: a waypoint is a small solid dot; the places that add a bend or move a segment, hollow ones.
            for (handle, p) in Connector.bendHandles(of: c, in: model) {
                if case .waypoint = handle {
                    let r = CGRect(x: p.x - 4 / zoom, y: p.y - 4 / zoom, width: 8 / zoom, height: 8 / zoom)
                    ctx.setFillColor(accent.cgColor); ctx.fillEllipse(in: r)
                } else {
                    let r = CGRect(x: p.x - 3.5 / zoom, y: p.y - 3.5 / zoom, width: 7 / zoom, height: 7 / zoom)
                    ctx.setFillColor(NSColor.white.withAlphaComponent(0.85).cgColor); ctx.fillEllipse(in: r); ctx.strokeEllipse(in: r)
                }
            }
        } else if let id = singleSelectionID, let e = model.elements.first(where: { $0.id == id }) {
            ctx.setFillColor(NSColor.white.cgColor)
            for h in Handle.all {
                let p = e.rotated(h.point(in: e.frame.insetBy(dx: -4, dy: -4)))
                let r = CGRect(x: p.x - hs / 2, y: p.y - hs / 2, width: hs, height: hs)
                ctx.fill(r); ctx.stroke(r)
            }
            // Rotation knob on a stem above the top edge.
            let stemTop = e.rotated(CGPoint(x: e.frame.midX, y: e.frame.minY - 4))
            let knob = rotationKnob(for: e)
            ctx.move(to: stemTop); ctx.addLine(to: knob); ctx.strokePath()
            let kr = CGRect(x: knob.x - hs / 2, y: knob.y - hs / 2, width: hs, height: hs)
            ctx.fillEllipse(in: kr); ctx.strokeEllipse(in: kr)
        }
        if tool.behavior.editsSelection, let id = singleSelectionID, let e = model.elements.first(where: { $0.id == id }) {
            ctx.setFillColor(accent.cgColor)
            ctx.setStrokeColor(NSColor.white.cgColor)
            for h in adjustmentHandles(for: e) {
                let r = CGRect(x: h.at.x - hs / 2, y: h.at.y - hs / 2, width: hs, height: hs)
                ctx.fillEllipse(in: r); ctx.strokeEllipse(in: r)
            }
        }
        if let (box, knob) = groupRotationKnob() {
            ctx.setLineWidth(1 / zoom)
            ctx.setLineDash(phase: 0, lengths: [4 / zoom, 3 / zoom])
            ctx.stroke(box)
            ctx.setLineDash(phase: 0, lengths: [])
            ctx.move(to: CGPoint(x: box.midX, y: box.minY)); ctx.addLine(to: knob); ctx.strokePath()
            let kr = CGRect(x: knob.x - hs / 2, y: knob.y - hs / 2, width: hs, height: hs)
            ctx.setFillColor(NSColor.white.cgColor)
            ctx.fillEllipse(in: kr); ctx.strokeEllipse(in: kr)
        }
        if tool.behavior.editsSelection, let id = singleSelectionID, let e = model.elements.first(where: { $0.id == id }),
           let cp = e.strokeControlPoints {
            ctx.setLineWidth(1 / zoom)
            ctx.setStrokeColor(accent.withAlphaComponent(0.6).cgColor)
            for s in 0..<((cp.count - 1) / 3) {
                ctx.move(to: cp[3 * s]); ctx.addLine(to: cp[3 * s + 1])
                ctx.move(to: cp[3 * s + 3]); ctx.addLine(to: cp[3 * s + 2])
            }
            ctx.strokePath()
            ctx.setStrokeColor(accent.cgColor)
            for (i, p) in cp.enumerated() {
                let r = CGRect(x: p.x - 4 / zoom, y: p.y - 4 / zoom, width: 8 / zoom, height: 8 / zoom)
                if i % 3 == 0 { ctx.setFillColor(NSColor.white.cgColor); ctx.fill(r); ctx.stroke(r) }
                else { ctx.setFillColor(accent.cgColor); ctx.fillEllipse(in: r.insetBy(dx: 1 / zoom, dy: 1 / zoom)) }
            }
        }
        if !spacingGuides.isEmpty {
            ctx.setStrokeColor(NSColor.systemPink.cgColor)
            ctx.setLineWidth(1 / zoom)
            let tick = 4 / zoom
            for g in spacingGuides {
                for span in g.spans {
                    switch g.axis {
                    case .horizontal:
                        ctx.move(to: CGPoint(x: span.lowerBound, y: g.cross)); ctx.addLine(to: CGPoint(x: span.upperBound, y: g.cross))
                        for x in [span.lowerBound, span.upperBound] {
                            ctx.move(to: CGPoint(x: x, y: g.cross - tick)); ctx.addLine(to: CGPoint(x: x, y: g.cross + tick))
                        }
                    case .vertical:
                        ctx.move(to: CGPoint(x: g.cross, y: span.lowerBound)); ctx.addLine(to: CGPoint(x: g.cross, y: span.upperBound))
                        for y in [span.lowerBound, span.upperBound] {
                            ctx.move(to: CGPoint(x: g.cross - tick, y: y)); ctx.addLine(to: CGPoint(x: g.cross + tick, y: y))
                        }
                    }
                }
            }
            ctx.strokePath()
            ctx.setStrokeColor(accent.cgColor)
        }
        if !guides.isEmpty {
            ctx.setStrokeColor(NSColor.systemPink.cgColor)
            ctx.setLineWidth(1 / zoom)
            for g in guides {
                switch g.axis {
                case .vertical: ctx.move(to: CGPoint(x: g.position, y: g.from)); ctx.addLine(to: CGPoint(x: g.position, y: g.to))
                case .horizontal: ctx.move(to: CGPoint(x: g.from, y: g.position)); ctx.addLine(to: CGPoint(x: g.to, y: g.position))
                }
            }
            ctx.strokePath()
            ctx.setStrokeColor(accent.cgColor)
        }
        if !flashIDs.isEmpty {
            let t = min(max(flashProgress, 0), 1)
            let easeOut = 1 - pow(1 - t, 3)
            let fade = pow(1 - t, 1.8)
            let expand = (4 + 8 * easeOut) / zoom
            let index = Dictionary(uniqueKeysWithValues: model.elements.map { ($0.id, $0) })

            for e in model.elements where flashIDs.contains(e.id) {
                if e.kind == .connector {
                    let pts = Connector.route(of: e, in: model, index: index).points
                    guard pts.count >= 2 else { continue }
                    ctx.saveGState()
                    ctx.setStrokeColor(accent.withAlphaComponent(0.32 * fade).cgColor)
                    ctx.setLineWidth((e.style.strokeWidth + 8) / zoom)
                    ctx.setLineCap(.round)
                    ctx.setLineJoin(.round)
                    ctx.move(to: pts[0])
                    for p in pts.dropFirst() { ctx.addLine(to: p) }
                    ctx.strokePath()
                    ctx.restoreGState()
                } else {
                    ctx.saveGState()
                    ctx.translateBy(x: e.frame.midX, y: e.frame.midY); ctx.rotate(by: e.angle)
                    ctx.translateBy(x: -e.frame.midX, y: -e.frame.midY)
                    let r = e.frame.insetBy(dx: -expand, dy: -expand)
                    let radius = min(10 / zoom, min(r.width, r.height) * 0.25)
                    let halo = CGPath(roundedRect: r, cornerWidth: radius, cornerHeight: radius, transform: nil)
                    ctx.setFillColor(accent.withAlphaComponent(0.16 * fade).cgColor)
                    ctx.addPath(halo)
                    ctx.fillPath()
                    ctx.setStrokeColor(accent.withAlphaComponent(0.75 * fade).cgColor)
                    ctx.setLineWidth((2.5 / zoom))
                    ctx.addPath(halo)
                    ctx.strokePath()
                    ctx.restoreGState()
                }
            }
        }
        drawLinkBadges(ctx, accent: accent)
        if canvasMode == .design {
            drawDesignOverlay(ctx, accent: accent)
        }
        if let m = marqueeRect {
            ctx.setFillColor(accent.withAlphaComponent(0.08).cgColor)
            ctx.fill(m)
            ctx.setLineWidth(1 / zoom); ctx.stroke(m)
        }
        ctx.restoreGState()

        if showRulers { drawRulers(ctx) }
        // The camera's view (what exports show) while previewing or posing.
        if let tl = (poseSource ?? model).timeline, let t = poseTime ?? playhead,
           let view = cameraDraft ?? tl.cameraView(at: t) {
            ctx.saveGState()
            ctx.translateBy(x: pan.x, y: pan.y); ctx.scaleBy(x: zoom, y: zoom)
            ctx.setStrokeColor(NSColor.systemTeal.cgColor)
            ctx.setLineWidth(2 / zoom)
            ctx.setLineDash(phase: 0, lengths: [8 / zoom, 5 / zoom])
            ctx.stroke(view)
            if poseTime != nil {   // posing: corner handles to resize it, its edge to move it
                ctx.setLineDash(phase: 0, lengths: [])
                ctx.setFillColor(NSColor.systemTeal.cgColor)
                for c in [CGPoint(x: view.minX, y: view.minY), CGPoint(x: view.maxX, y: view.minY),
                          CGPoint(x: view.maxX, y: view.maxY), CGPoint(x: view.minX, y: view.maxY)] {
                    ctx.fill(CGRect(x: c.x - 4 / zoom, y: c.y - 4 / zoom, width: 8 / zoom, height: 8 / zoom))
                }
            }
            ctx.restoreGState()
        }
        if linkSources != nil { drawHint("Click the shape to link to (on any page)   ·   Esc to cancel") }
        else if let t = poseTime {
            drawHint("Posing at \(t.formatted(.number.precision(.fractionLength(1))))s   ·   changes become keyframes")
        }
        drawCanvasReadouts()
    }

    /// Tileable monochrome noise texture for optional subtle paper grain atmosphere.
    private static let paperGrainTile: CGImage? = {
        let size = 128
        var pixels = [UInt8](repeating: 0, count: size * size)
        var state: UInt64 = 0x9E37_79B9_7F4A_7C15
        for i in pixels.indices {
            state ^= state >> 12
            state ^= state << 25
            state ^= state >> 27
            let v = (state &* 2685821657736338717) >> 56
            pixels[i] = UInt8(v)
        }
        let colorSpace = CGColorSpaceCreateDeviceGray()
        guard let provider = CGDataProvider(data: Data(pixels) as CFData) else { return nil }
        return CGImage(
            width: size, height: size,
            bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: size,
            space: colorSpace, bitmapInfo: CGBitmapInfo(rawValue: 0),
            provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent
        )
    }()

    private func drawPaperGrain(_ ctx: CGContext, in dirtyRect: NSRect) {
        guard let tile = Self.paperGrainTile else { return }
        ctx.saveGState()
        ctx.clip(to: dirtyRect)
        ctx.setAlpha(isDark ? 0.026 : 0.036)
        ctx.setBlendMode(isDark ? .screen : .multiply)
        ctx.draw(tile, in: CGRect(x: 0, y: 0, width: 128, height: 128), byTiling: true)
        ctx.restoreGState()
    }

    /// Subtle spatial grid in model coordinates (`dots`, `graph`, `isometric`, or `blueprint`);
    /// automatically doubles spacing when zoomed out.
    private func drawCanvasGrid(_ ctx: CGContext, in visible: CGRect) {
        let baseStep = max(4.0, UserDefaults.standard.object(forKey: Pref.gridSize) as? Double ?? Pref.gridSizeDefault)
        var step = CGFloat(baseStep)
        while step * zoom < 14 { step *= 2 }
        let ink = nsColor(canvasInk)

        switch gridStyle {
        case .dots:
            let startX = floor(visible.minX / step) * step
            let startY = floor(visible.minY / step) * step
            let dotRadius = 0.85 / zoom
            let dotDiameter = dotRadius * 2
            ctx.setFillColor(ink.withAlphaComponent(isDark ? 0.12 : 0.16).cgColor)
            var y = startY
            while y <= visible.maxY {
                var x = startX
                while x <= visible.maxX {
                    ctx.fillEllipse(in: CGRect(x: x - dotRadius, y: y - dotRadius, width: dotDiameter, height: dotDiameter))
                    x += step
                }
                y += step
            }

        case .graph:
            let startX = floor(visible.minX / step) * step
            let startY = floor(visible.minY / step) * step
            let majorStep = step * 5
            ctx.setLineWidth(0.75 / zoom)

            // Minor lines
            ctx.setStrokeColor(ink.withAlphaComponent(isDark ? 0.055 : 0.075).cgColor)
            var x = startX
            while x <= visible.maxX {
                if abs(x.truncatingRemainder(dividingBy: majorStep)) > 0.5 {
                    ctx.move(to: CGPoint(x: x, y: visible.minY))
                    ctx.addLine(to: CGPoint(x: x, y: visible.maxY))
                }
                x += step
            }
            var y = startY
            while y <= visible.maxY {
                if abs(y.truncatingRemainder(dividingBy: majorStep)) > 0.5 {
                    ctx.move(to: CGPoint(x: visible.minX, y: y))
                    ctx.addLine(to: CGPoint(x: visible.maxX, y: y))
                }
                y += step
            }
            ctx.strokePath()

            // Major lines every 5 cells
            ctx.setStrokeColor(ink.withAlphaComponent(isDark ? 0.12 : 0.15).cgColor)
            var mx = floor(visible.minX / majorStep) * majorStep
            while mx <= visible.maxX {
                ctx.move(to: CGPoint(x: mx, y: visible.minY))
                ctx.addLine(to: CGPoint(x: mx, y: visible.maxY))
                mx += majorStep
            }
            var my = floor(visible.minY / majorStep) * majorStep
            while my <= visible.maxY {
                ctx.move(to: CGPoint(x: visible.minX, y: my))
                ctx.addLine(to: CGPoint(x: visible.maxX, y: my))
                my += majorStep
            }
            ctx.strokePath()

        case .isometric:
            let isoStep = max(step, 20)
            let dx = isoStep * cos(.pi / 6)   // cos(30°)
            let slope: CGFloat = tan(.pi / 6) // tan(30°) ≈ 0.57735
            ctx.setLineWidth(0.75 / zoom)
            ctx.setStrokeColor(ink.withAlphaComponent(isDark ? 0.08 : 0.11).cgColor)

            // Vertical lines
            var vx = floor(visible.minX / dx) * dx
            while vx <= visible.maxX {
                ctx.move(to: CGPoint(x: vx, y: visible.minY))
                ctx.addLine(to: CGPoint(x: vx, y: visible.maxY))
                vx += dx
            }
            // +30° diagonals: y = slope * x + c
            let minC1 = visible.minY - slope * visible.maxX
            let maxC1 = visible.maxY - slope * visible.minX
            var c1 = floor(minC1 / isoStep) * isoStep
            while c1 <= maxC1 {
                ctx.move(to: CGPoint(x: visible.minX, y: slope * visible.minX + c1))
                ctx.addLine(to: CGPoint(x: visible.maxX, y: slope * visible.maxX + c1))
                c1 += isoStep
            }
            // -30° diagonals: y = -slope * x + c
            let minC2 = visible.minY + slope * visible.minX
            let maxC2 = visible.maxY + slope * visible.maxX
            var c2 = floor(minC2 / isoStep) * isoStep
            while c2 <= maxC2 {
                ctx.move(to: CGPoint(x: visible.minX, y: -slope * visible.minX + c2))
                ctx.addLine(to: CGPoint(x: visible.maxX, y: -slope * visible.maxX + c2))
                c2 += isoStep
            }
            ctx.strokePath()

        case .blueprint:
            let majorStep = step * 4
            let arm = 3.5 / zoom
            ctx.setLineWidth(0.85 / zoom)
            // Faint major grid
            ctx.setStrokeColor(ink.withAlphaComponent(isDark ? 0.06 : 0.08).cgColor)
            var mx = floor(visible.minX / majorStep) * majorStep
            while mx <= visible.maxX {
                ctx.move(to: CGPoint(x: mx, y: visible.minY))
                ctx.addLine(to: CGPoint(x: mx, y: visible.maxY))
                mx += majorStep
            }
            var my = floor(visible.minY / majorStep) * majorStep
            while my <= visible.maxY {
                ctx.move(to: CGPoint(x: visible.minX, y: my))
                ctx.addLine(to: CGPoint(x: visible.maxX, y: my))
                my += majorStep
            }
            ctx.strokePath()

            // Crisp drafting crosshairs at intersections
            ctx.setStrokeColor(ink.withAlphaComponent(isDark ? 0.22 : 0.26).cgColor)
            var cy = floor(visible.minY / majorStep) * majorStep
            while cy <= visible.maxY {
                var cx = floor(visible.minX / majorStep) * majorStep
                while cx <= visible.maxX {
                    ctx.move(to: CGPoint(x: cx - arm, y: cy))
                    ctx.addLine(to: CGPoint(x: cx + arm, y: cy))
                    ctx.move(to: CGPoint(x: cx, y: cy - arm))
                    ctx.addLine(to: CGPoint(x: cx, y: cy + arm))
                    cx += majorStep
                }
                cy += majorStep
            }
            ctx.strokePath()
        }
    }

    /// Crisp view-space measurement pills: equal-gap spacing readouts while moving, W×H while resizing,
    /// and angle while rotating.
    private func drawCanvasReadouts() {
        // 1. Equal-spacing distance badges (matches systemPink spacing guides)
        if !spacingGuides.isEmpty {
            for g in spacingGuides {
                for span in g.spans {
                    let gap = Int(round(span.upperBound - span.lowerBound))
                    guard gap > 0 else { continue }
                    let mid = (span.lowerBound + span.upperBound) / 2
                    let viewPt: CGPoint = switch g.axis {
                    case .horizontal: CGPoint(x: mid * zoom + pan.x, y: g.cross * zoom + pan.y - 14)
                    case .vertical:   CGPoint(x: g.cross * zoom + pan.x + 18, y: mid * zoom + pan.y)
                    }
                    drawReadoutPill("\(gap)", centeredAt: viewPt, fill: .systemPink)
                }
            }
        }

        // 2. Live resize dimensions or rotation angle
        guard let gesture else { return }
        switch gesture {
        case .resizing(let id, _, _):
            if let e = model.elements.first(where: { $0.id == id }) {
                let w = Int(round(e.frame.width))
                let h = Int(round(e.frame.height))
                let pt = CGPoint(x: e.frame.maxX * zoom + pan.x + 8, y: e.frame.maxY * zoom + pan.y + 18)
                drawReadoutPill("\(w) × \(h)", centeredAt: pt, fill: NSColor.controlAccentColor)
            }
        case .rotating(let id):
            if let e = model.elements.first(where: { $0.id == id }) {
                let deg = Int(round(e.angle * 180 / .pi))
                let pt = CGPoint(x: e.frame.midX * zoom + pan.x, y: e.frame.minY * zoom + pan.y - 26)
                drawReadoutPill("\(deg)°", centeredAt: pt, fill: NSColor.controlAccentColor)
            }
        default:
            break
        }
    }

    private func drawReadoutPill(_ text: String, centeredAt pt: CGPoint, fill: NSColor) {
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .semibold),
            .foregroundColor: NSColor.white,
        ]
        let label = text as NSString
        let size = label.size(withAttributes: attrs)
        let padX: CGFloat = 6
        let padY: CGFloat = 2.5
        let rect = CGRect(
            x: round(pt.x - size.width / 2 - padX),
            y: round(pt.y - size.height / 2 - padY),
            width: ceil(size.width + padX * 2),
            height: ceil(size.height + padY * 2)
        )
        fill.withAlphaComponent(0.92).setFill()
        NSBezierPath(roundedRect: rect, xRadius: 5, yRadius: 5).fill()
        label.draw(at: CGPoint(x: rect.minX + padX, y: rect.minY + padY), withAttributes: attrs)
    }

    /// Quiet, non-blocking orientation cue on a brand-new empty canvas.
    private func drawEmptyCanvasHint() {
        let title = "Start drawing" as NSString
        let subtitle = "Press R for rectangle  ·  T for text  ·  C for connector  ·  ⌘K for commands" as NSString
        let titleColor = nsColor(canvasInk).withAlphaComponent(isDark ? 0.28 : 0.30)
        let subColor = nsColor(canvasInk).withAlphaComponent(isDark ? 0.20 : 0.24)
        let titleAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 15, weight: .medium),
            .foregroundColor: titleColor,
        ]
        let subAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 12, weight: .regular),
            .foregroundColor: subColor,
        ]
        let tSize = title.size(withAttributes: titleAttrs)
        let sSize = subtitle.size(withAttributes: subAttrs)
        let area = canvasArea
        let centerY = area.midY - (tSize.height + sSize.height + 6) / 2
        title.draw(at: CGPoint(x: area.midX - tSize.width / 2, y: centerY), withAttributes: titleAttrs)
        subtitle.draw(at: CGPoint(x: area.midX - sSize.width / 2, y: centerY + tSize.height + 6), withAttributes: subAttrs)
    }

    /// A pill of text at the top middle of the view.
    private func drawHint(_ text: String) {
        let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 12, weight: .medium), .foregroundColor: NSColor.white]
        let label = text as NSString
        let size = label.size(withAttributes: attrs)
        let pill = CGRect(x: canvasArea.midX - size.width / 2 - 12, y: canvasArea.minY + 12, width: size.width + 24, height: size.height + 10)
        NSColor.controlAccentColor.setFill()
        NSBezierPath(roundedRect: pill, xRadius: pill.height / 2, yRadius: pill.height / 2).fill()
        label.draw(at: CGPoint(x: pill.minX + 12, y: pill.minY + 5), withAttributes: attrs)
    }

    private var isDark: Bool { effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua }

    // MARK: Theme

    private func nsColor(_ c: RGBA) -> NSColor { NSColor(srgbRed: c.r, green: c.g, blue: c.b, alpha: c.a) }
    /// The page color: the drawing's theme, or the system's text background.
    private var canvasBackground: NSColor { model.resolvedTheme.map { nsColor($0.background) } ?? .textBackgroundColor }
    /// What automatic ink is shown as on this page.
    private var canvasInk: RGBA { model.resolvedTheme?.ink ?? (isDark ? .inkOnDark : .black) }

    // MARK: Rulers

    private func rulerStep() -> Double {
        let steps: [Double] = [1, 2, 5, 10, 20, 25, 50, 100, 200, 250, 500, 1000, 2000, 5000, 10_000, 20_000, 50_000, 100_000]
        return steps.first { $0 * Double(zoom) >= 60 } ?? 100_000
    }

    private func drawRulers(_ ctx: CGContext) {
        let t = rulerSize
        let ink = nsColor(canvasInk)
        let bg = canvasBackground.blended(withFraction: 0.08, of: ink) ?? canvasBackground
        ctx.saveGState()
        ctx.setFillColor(bg.cgColor)
        ctx.fill(CGRect(x: 0, y: 0, width: bounds.width, height: t))
        ctx.fill(CGRect(x: 0, y: 0, width: t, height: bounds.height))
        ctx.setStrokeColor(ink.withAlphaComponent(0.25).cgColor)
        ctx.setLineWidth(1)
        ctx.move(to: CGPoint(x: 0, y: t - 0.5)); ctx.addLine(to: CGPoint(x: bounds.width, y: t - 0.5))
        ctx.move(to: CGPoint(x: t - 0.5, y: 0)); ctx.addLine(to: CGPoint(x: t - 0.5, y: bounds.height))
        ctx.strokePath()

        let step = rulerStep()
        let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.monospacedDigitSystemFont(ofSize: 9, weight: .regular),
                                                    .foregroundColor: ink.withAlphaComponent(0.7)]
        ctx.setStrokeColor(ink.withAlphaComponent(0.5).cgColor)
        func ticks(origin: CGFloat, length: CGFloat, horizontal: Bool) {
            var v = floor(-origin / zoom / step) * step
            let end = (length - origin) / zoom
            while v <= end {
                let at = CGFloat(v) * zoom + origin
                if at >= t {
                    if horizontal { ctx.move(to: CGPoint(x: at, y: t - 9)); ctx.addLine(to: CGPoint(x: at, y: t)) }
                    else { ctx.move(to: CGPoint(x: t - 9, y: at)); ctx.addLine(to: CGPoint(x: t, y: at)) }
                    ctx.strokePath()
                    let label = "\(Int(v.rounded()))" as NSString
                    if horizontal {
                        label.draw(at: CGPoint(x: at + 2, y: 2), withAttributes: attrs)
                    } else {
                        ctx.saveGState()
                        ctx.translateBy(x: 2, y: at - 2)
                        ctx.rotate(by: -.pi / 2)
                        label.draw(at: .zero, withAttributes: attrs)
                        ctx.restoreGState()
                    }
                }
                for k in 1..<5 {
                    let m = CGFloat(v + step * Double(k) / 5) * zoom + origin
                    guard m >= t else { continue }
                    if horizontal { ctx.move(to: CGPoint(x: m, y: t - 4)); ctx.addLine(to: CGPoint(x: m, y: t)) }
                    else { ctx.move(to: CGPoint(x: t - 4, y: m)); ctx.addLine(to: CGPoint(x: t, y: m)) }
                }
                ctx.strokePath()
                v += step
            }
        }
        ticks(origin: pan.x, length: bounds.width, horizontal: true)
        ticks(origin: pan.y, length: bounds.height, horizontal: false)
        ctx.restoreGState()
    }

    private func placeRulerMarks() {
        for m in [rulerMarkX, rulerMarkY] where m.superview !== self { addSubview(m) }
        let c = showRulers ? rulerCursor : nil
        rulerMarkX.isHidden = (c?.x ?? 0) < rulerSize
        rulerMarkY.isHidden = (c?.y ?? 0) < rulerSize
        if let c {
            rulerMarkX.frame = CGRect(x: c.x.rounded(), y: 0, width: 1, height: rulerSize)
            rulerMarkY.frame = CGRect(x: 0, y: c.y.rounded(), width: rulerSize, height: 1)
        }
    }

    private lazy var pointerTracking = NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                                                      owner: self)

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if !trackingAreas.contains(pointerTracking) { addTrackingArea(pointerTracking) }
    }

    override func mouseMoved(with event: NSEvent) {
        rulerCursor = convert(event.locationInWindow, from: nil)
        if canvasMode == .design {
            selectHoverID = nil
            let p = point(event)
            designHoverPinID = designPinHit(p)
            let hitEl = spatial.element(at: p, in: model, skipping: hiddenInEditor, tolerance: 8 / zoom)
            designHoverID = hitEl?.id
            if let el = hitEl, el.link != nil || el.outsideLink != nil {
                let badge = hoverCommentBadgeCenter(for: el)
                designHoverBadge = hypot(p.x - badge.x, p.y - badge.y) <= 13 / zoom
            } else {
                designHoverBadge = false
            }
        } else if tool == .select && gesture == nil && editor == nil {
            let p = point(event)
            let hitEl = spatial.element(at: p, in: model, skipping: hiddenInEditor, tolerance: 6 / zoom)
            selectHoverID = (hitEl?.kind != .connector) ? hitEl?.id : nil
        } else {
            selectHoverID = nil
        }
    }
    override func mouseExited(with event: NSEvent) {
        rulerCursor = nil
        selectHoverID = nil
        if canvasMode == .design {
            designHoverID = nil
            designHoverPinID = nil
            designHoverBadge = false
        }
    }

    /// The guide under a model-space point (within a few screen pixels), if any.
    func guideHit(_ p: CGPoint) -> (vertical: Bool, index: Int)? {
        guard model.guidesLocked != true else { return nil }
        let tol = 4 / zoom
        if let i = (model.guidesX ?? []).firstIndex(where: { abs($0 - p.x) <= tol }) { return (true, i) }
        if let i = (model.guidesY ?? []).firstIndex(where: { abs($0 - p.y) <= tol }) { return (false, i) }
        return nil
    }

    private func setGuide(_ doc: inout DottieDocument, vertical: Bool, index: Int, to value: Double) {
        if vertical, doc.guidesX?.indices.contains(index) == true { doc.guidesX?[index] = value }
        if !vertical, doc.guidesY?.indices.contains(index) == true { doc.guidesY?[index] = value }
    }

    override func viewDidChangeEffectiveAppearance() { needsDisplay = true }

    // MARK: Links

    private struct Viewport { var page: UUID? = nil; var pan: CGPoint; var zoom: CGFloat }

    /// Called while `model` still holds the page being left.
    private func leavePage() {
        if editor != nil { endEditing(deferCommit: true) }
        if let base = nudgeBase { // keep a nudge still under way, on the page it was made on
            nudgeBase = nil
            let final = model
            if final != base {
                DispatchQueue.main.async { [weak self] in
                    self?.onPreview?(base)
                    self?.onCommit?(final, "Nudge")
                }
            }
        }
        if let d = flowDraft { // keep a row still being grown, on the page it was grown on
            flowDraft = nil
            let final = model
            DispatchQueue.main.async { [weak self] in
                self?.onPreview?(d.base)
                self?.onCommit?(final, Self.flowActionName(d.nodes))
            }
        }
        stopJumpAnimation()
        pageViewports[model.id] = Viewport(pan: pan, zoom: zoom)
    }

    /// Called once `model` holds the new page.
    private func enterPage() {
        gesture = nil; baseline = nil; marqueeRect = nil; hoverShapeID = nil; selectHoverID = nil; pressedLink = nil
        guides = []; spacingGuides = []; strokePoints = []; flashIDs = []
        if !selection.isEmpty { selection = [] }
        let v = pageViewports[model.id] ?? Viewport(pan: .zero, zoom: 1)
        zoom = v.zoom; pan = v.pan
        // A symbol's box starts at the origin: on a first visit its content gets a margin from the top left.
        if showsSymbol, pageViewports[model.id] == nil, !model.elements.isEmpty {
            let b = Exporter.bounds(of: model, padding: 0)
            if b.minX < 40 || b.minY < 40 { pan = CGPoint(x: 80 - b.minX, y: 80 - b.minY) }
        }
    }

    private var here: Viewport { Viewport(page: model.id, pan: pan, zoom: zoom) }

    /// Must be called when another page's shapes or layers may have changed, since badges point across pages.
    func linksElsewhereChanged() { badgeCache = nil; needsDisplay = true }

    /// A link badge: `corner` is the top-right of the linked element (or of its group, which shares one badge).
    private struct LinkBadge { var corner: CGPoint; var target: LinkGoal; var broken: Bool }

    private var linkBadges: [LinkBadge] {
        if let cached = badgeCache { return cached }
        var out: [LinkBadge] = []
        if model.elements.contains(where: { $0.link != nil || $0.url != nil }) {
            let visible = Set(model.layers.filter(\.visible).map(\.id))
            var groupBounds: [UUID: CGRect] = [:]
            for e in model.elements where e.kind != .connector {
                if let g = e.groupID { groupBounds[g] = (groupBounds[g] ?? .null).union(e.rotatedBounds) }
            }
            // A target is reachable when it exists on a visible layer (what `linkBounds(to:)` checks), found in one pass.
            let reachable = Set(model.elements.filter { visible.contains($0.layerID) && $0.kind != .connector }.map(\.id))
            var seen = Set<[UUID]>()
            var seenOutside = Set<[String]>()
            for e in model.orderedElements {
                guard let target = LinkGoal(e), visible.contains(e.layerID) else { continue }
                let b: CGRect
                if let g = e.groupID, let box = groupBounds[g] {
                    switch target {
                    case .element(let t): guard seen.insert([g, t]).inserted else { continue }
                    case .outside(let o): guard seenOutside.insert([g.uuidString, o.string]).inserted else { continue }
                    }
                    b = box
                } else {
                    b = e.kind == .connector ? Connector.bounds(of: e, in: model) : e.rotatedBounds
                }
                let broken = switch target {
                case .element(let t): !reachable.contains(t) && findPage?(t) == nil
                case .outside(let o): outsideLinkBroken?(o) ?? false
                }
                out.append(LinkBadge(corner: CGPoint(x: b.maxX, y: b.minY), target: target, broken: broken))
            }
        }
        badgeCache = out
        return out
    }

    /// Beside the top-right corner, clear of the resize handles; the same size on screen at any zoom.
    private func badgeCenter(_ badge: LinkBadge) -> CGPoint {
        CGPoint(x: badge.corner.x + 4 + 18 / zoom, y: badge.corner.y + 6 / zoom)
    }

    /// The target of the link badge under `p`, front-most first.
    /// Ticks or unticks the task checkbox in a note under `p`, as one undo step. False if there is none.
    func toggleCheckbox(at p: CGPoint) -> Bool {
        guard let hit = spatial.element(at: p, in: model, skipping: hiddenInEditor), hit.kind == .note,
              let line = Note.checkboxLine(at: hit.unrotated(p), in: hit),
              let i = model.elements.firstIndex(where: { $0.id == hit.id }) else { return false }
        var next = model
        next.elements[i].text = Note.togglingCheckbox(line: line, in: hit.text ?? "")
        guard next != model else { return false }
        selection = [hit.id]
        onCommit?(next, "Check Item")
        return true
    }

    func badgeHit(_ p: CGPoint) -> LinkGoal? {
        linkBadges.last { b in
            let c = badgeCenter(b)
            return hypot(p.x - c.x, p.y - c.y) <= 10 / zoom
        }?.target
    }

    private func drawLinkBadges(_ ctx: CGContext, accent: NSColor) {
        let badges = linkBadges
        guard !badges.isEmpty else { return }
        let r = 8 / zoom, a = 3 / zoom
        ctx.setLineWidth(1.5 / zoom)
        ctx.setStrokeColor(NSColor.white.cgColor)
        for badge in badges {
            let c = badgeCenter(badge)
            ctx.setFillColor((badge.broken ? NSColor.systemGray : accent).cgColor)
            ctx.fillEllipse(in: CGRect(x: c.x - r, y: c.y - r, width: 2 * r, height: 2 * r))
            if badge.broken { // a cross: the target is gone or hidden
                ctx.move(to: CGPoint(x: c.x - a, y: c.y - a)); ctx.addLine(to: CGPoint(x: c.x + a, y: c.y + a))
                ctx.move(to: CGPoint(x: c.x - a, y: c.y + a)); ctx.addLine(to: CGPoint(x: c.x + a, y: c.y - a))
            } else { // an arrow pointing up and right; out of the drawing, it leaves a box
                ctx.move(to: CGPoint(x: c.x - a, y: c.y + a)); ctx.addLine(to: CGPoint(x: c.x + a, y: c.y - a))
                ctx.move(to: CGPoint(x: c.x - a / 3, y: c.y - a)); ctx.addLine(to: CGPoint(x: c.x + a, y: c.y - a))
                ctx.addLine(to: CGPoint(x: c.x + a, y: c.y + a / 3))
                if case .outside = badge.target {
                    let k = a * 1.25
                    ctx.move(to: CGPoint(x: c.x - k / 3, y: c.y - k)); ctx.addLine(to: CGPoint(x: c.x - k, y: c.y - k))
                    ctx.addLine(to: CGPoint(x: c.x - k, y: c.y + k)); ctx.addLine(to: CGPoint(x: c.x + k, y: c.y + k))
                    ctx.addLine(to: CGPoint(x: c.x + k, y: c.y + k / 3))
                }
            }
            ctx.strokePath()
        }
        ctx.setStrokeColor(accent.cgColor)
    }

    /// The in-place text editor while one is open, readable by tests.
    var textEditor: NSTextField? { editor }

    /// Pan and zoom, readable by tests.
    var viewport: (pan: CGPoint, zoom: CGFloat) { (pan, zoom) }

    /// The part of the view the drawing shows through (the rulers cover the top and left edges).
    private var canvasArea: CGRect {
        let inset = showRulers ? rulerSize : 0
        return CGRect(x: inset, y: inset, width: bounds.width - inset, height: bounds.height - inset)
    }

    /// Follows a link: brings `target` (with its group) to the middle of the view, zooming out if it does not
    /// fit and in to at most 100% when the view was further out. A target on another page switches to that
    /// page first. Beeps and stays put on a broken link.
    @discardableResult
    func jump(to target: UUID, animated: Bool = true) -> Bool {
        let from = here
        if model.linkBounds(to: target) == nil, let page = findPage?(target), page != model.id {
            onShowPage?(page)
        }
        guard let b = model.linkBounds(to: target) else { NSSound.beep(); return false }
        stopJumpAnimation()
        backStack.append(from)
        if backStack.count > 50 { backStack.removeFirst() }
        forwardStack = []
        let area = canvasArea, margin: CGFloat = 60
        let fit = min((area.width - 2 * margin) / max(b.width, 1), (area.height - 2 * margin) / max(b.height, 1))
        let z = min(max(min(fit, max(zoom, 1)), zoomRange.lowerBound), zoomRange.upperBound)
        show(Viewport(pan: CGPoint(x: area.midX - b.midX * z, y: area.midY - b.midY * z), zoom: z), animated: animated)
        flash(model.expandingGroups([target]), duration: 0.9)
        return true
    }

    /// Pulses `ids` on the canvas with an expanding ease-out aura (used on link jumps and live agent edits).
    func flash(_ ids: Set<UUID>, duration: TimeInterval = 1.1) {
        guard !ids.isEmpty else { return }
        flashTimer?.invalidate()
        flashIDs = ids
        flashProgress = 0
        flashToken += 1
        let token = flashToken
        let start = CACurrentMediaTime()
        let dur = max(duration, 0.2)
        flashTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / 60.0, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.flashToken == token else { return }
                let elapsed = CACurrentMediaTime() - start
                if elapsed >= dur {
                    self.flashTimer?.invalidate()
                    self.flashTimer = nil
                    self.flashIDs = []
                    self.flashProgress = 0
                } else {
                    self.flashProgress = CGFloat(elapsed / dur)
                    self.needsDisplay = true
                }
            }
        }
    }

    private func stopJumpAnimation() { jumpTimer?.invalidate(); jumpTimer = nil }

    private func show(_ dest: Viewport, animated: Bool) {
        stopJumpAnimation()
        guard animated, window?.isVisible == true, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
            zoom = dest.zoom; pan = dest.pan
            return
        }
        // Glide the model point at the middle of the view, and the zoom by a constant ratio per step.
        let mid = CGPoint(x: canvasArea.midX, y: canvasArea.midY)
        let from = Viewport(pan: pan, zoom: zoom)
        func center(_ v: Viewport) -> CGPoint { CGPoint(x: (mid.x - v.pan.x) / v.zoom, y: (mid.y - v.pan.y) / v.zoom) }
        let c0 = center(from), c1 = center(dest)
        let began = Date()
        jumpTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / 60, repeats: true) { [weak self] timer in
            guard let self else { timer.invalidate(); return } // the canvas went away mid-glide
            MainActor.assumeIsolated {
                let t = min(Date().timeIntervalSince(began) / 0.3, 1)
                let k = t * t * (3 - 2 * t)
                let z = from.zoom * pow(dest.zoom / from.zoom, k)
                self.zoom = z
                self.pan = CGPoint(x: mid.x - (c0.x + (c1.x - c0.x) * k) * z, y: mid.y - (c0.y + (c1.y - c0.y) * k) * z)
                if t >= 1 { self.zoom = dest.zoom; self.pan = dest.pan; self.stopJumpAnimation() }
            }
        }
    }

    // Menu commands (View ▸ Follow Link, Back, Forward) arrive through the responder chain.

    @objc func followLink(_ sender: Any?) {
        guard let goal = model.elements.lazy.filter({ self.selection.contains($0.id) }).compactMap(LinkGoal.init).first
        else { NSSound.beep(); return }
        follow(goal)
    }

    /// Follows a link badge's link: jumps to a shape, or hands a link out of the drawing to the window.
    func follow(_ goal: LinkGoal) {
        switch goal {
        case .element(let target): jump(to: target)
        case .outside(let link):
            guard let open = onOpenOutsideLink else { NSSound.beep(); return }
            open(link)
        }
    }

    @objc func jumpBack(_ sender: Any?) { step(from: &backStack, to: &forwardStack, animated: true) }
    @objc func jumpForward(_ sender: Any?) { step(from: &forwardStack, to: &backStack, animated: true) }

    @discardableResult
    func jumpBack(animated: Bool) -> Bool { step(from: &backStack, to: &forwardStack, animated: animated) }
    @discardableResult
    func jumpForward(animated: Bool) -> Bool { step(from: &forwardStack, to: &backStack, animated: animated) }

    @discardableResult
    private func step(from: inout [Viewport], to: inout [Viewport], animated: Bool) -> Bool {
        guard let dest = from.popLast() else { NSSound.beep(); return false }
        to.append(here)
        flashIDs = []
        var animated = animated
        if let page = dest.page, page != model.id {
            onShowPage?(page)
            guard model.id == page else { NSSound.beep(); return false } // the page was deleted
            animated = false
        }
        show(dest, animated: animated)
        return true
    }

    private var singleSelectionID: UUID? { selection.count == 1 ? selection.first : nil }

    func handle(at p: CGPoint) -> (UUID, Handle, CGRect)? {
        guard let id = singleSelectionID, let e = model.elements.first(where: { $0.id == id }), e.kind != .connector else { return nil }
        let box = e.frame.insetBy(dx: -4, dy: -4)
        let local = e.unrotated(p)
        for h in Handle.all {
            let c = h.point(in: box)
            if abs(local.x - c.x) <= hs, abs(local.y - c.y) <= hs { return (id, h, e.frame) }
        }
        return nil
    }

    /// An extension shape's adjustment handles, by id, at their canvas positions. Empty for anything else.
    private func adjustmentHandles(for e: Element) -> [(id: String, at: CGPoint)] {
        guard let ref = e.extension, let rt = ExtensionHost.shared.runtime(for: ref.id),
              let def = rt.shape(named: ref.shape) else { return [] }
        return (def.handles ?? []).compactMap { h in
            guard let p = try? rt.handlePosition(shape: ref.shape, handle: h.id, params: ref.params,
                                                 width: e.width, height: e.height) else { return nil }
            return (h.id, e.rotated(CGPoint(x: e.frame.minX + p.x, y: e.frame.minY + p.y)))
        }
    }

    /// The adjustment handle under `p`, on the single selected extension shape. Checked after the resize handles.
    func adjustmentHit(_ p: CGPoint) -> (UUID, String)? {
        guard let id = singleSelectionID, let e = model.elements.first(where: { $0.id == id }) else { return nil }
        return adjustmentHandles(for: e).first { hypot(p.x - $0.at.x, p.y - $0.at.y) <= hs }.map { (id, $0.id) }
    }

    /// Canvas position of the rotation knob: above the top edge, in the element's rotated frame.
    private func rotationKnob(for e: Element) -> CGPoint {
        e.rotated(CGPoint(x: e.frame.midX, y: e.frame.minY - 4 - 24 / zoom))
    }

    /// For a multi-selection: its bounds (padded) and the rotation knob above them.
    func groupRotationKnob() -> (CGRect, CGPoint)? {
        guard tool.behavior.showsGroupRotation, selection.count >= 2 else { return nil }
        let b = model.selectionBounds(selection)
        guard !b.isNull else { return nil }
        let box = b.insetBy(dx: -6, dy: -6)
        return (box, CGPoint(x: box.midX, y: box.minY - 24 / zoom))
    }

    func rotationHit(_ p: CGPoint) -> UUID? {
        guard let id = singleSelectionID, let e = model.elements.first(where: { $0.id == id }), e.kind != .connector else { return nil }
        let k = rotationKnob(for: e)
        return hypot(p.x - k.x, p.y - k.y) <= hs ? id : nil
    }

    /// Eraser reach in model units; constant on screen at any zoom.
    private var eraserRadius: CGFloat { 9 / zoom }

    /// Control point of the single selected pen stroke under `p`.
    func strokePointHit(_ p: CGPoint) -> (UUID, Int)? {
        guard let id = singleSelectionID, let e = model.elements.first(where: { $0.id == id }),
              let cp = e.strokeControlPoints else { return nil }
        // Anchors win over handles when they overlap.
        let order = cp.indices.sorted { ($0 % 3 == 0 ? 0 : 1) < ($1 % 3 == 0 ? 0 : 1) }
        for i in order where hypot(p.x - cp[i].x, p.y - cp[i].y) <= 7 / zoom { return (id, i) }
        return nil
    }

    /// The bend handle of the single selected connector under `p`. Waypoints win over the others.
    func bendHit(_ p: CGPoint) -> (UUID, Connector.BendHandle)? {
        guard let id = singleSelectionID, let e = model.elements.first(where: { $0.id == id }), e.kind == .connector else { return nil }
        let near = Connector.bendHandles(of: e, in: model).filter { hypot(p.x - $0.at.x, p.y - $0.at.y) <= 7 / zoom }
        let pick = near.first { if case .waypoint = $0.handle { return true } else { return false } } ?? near.first
        return pick.map { (id, $0.handle) }
    }

    /// Takes the bends out of the selected connectors, so they route from their ends again.
    func removeBends() {
        let base = model
        for i in model.elements.indices where selection.contains(model.elements[i].id) && model.elements[i].connector?.waypoints != nil {
            model.elements[i].connector?.waypoints = nil
        }
        if model != base { commit(base, "Remove Bends") }
    }

    /// Removes one waypoint of a connector (a double-click on it).
    func removeWaypoint(_ index: Int, of id: UUID) {
        guard let i = model.elements.firstIndex(where: { $0.id == id }), var w = model.elements[i].connector?.waypoints,
              w.indices.contains(index) else { return }
        let base = model
        w.remove(at: index)
        model.elements[i].connector?.waypoints = w.isEmpty ? nil : w
        commit(base, "Remove Bend")
    }

    // MARK: Viewport

    private func point(_ event: NSEvent) -> CGPoint {
        let raw = convert(event.locationInWindow, from: nil)
        return CGPoint(x: (raw.x - pan.x) / zoom, y: (raw.y - pan.y) / zoom)
    }

    private func notifyInteraction() {
        let now = gesture != nil || editor != nil
        guard now != isInteracting else { return }
        isInteracting = now
        onInteractionChange?(now)
    }

    private func viewportChanged() {
        needsDisplay = true
        layoutEditor()
        onZoomChange?(zoom)
        onViewportChange?(pan, zoom)
    }

    /// Where an element's text is edited, matching where the renderer draws it: a connector's label at the
    /// middle of its route, a shape's label inside a 6pt inset, a text box's text across its frame, a note's
    /// Markdown source inside its padding.
    private func editFrame(for e: Element) -> CGRect {
        switch e.kind {
        case .connector: Renderer.labelRect(for: e, in: model)
        case .text: e.frame
        case .note: Note.textRect(e.frame)
        default: e.labelFrame
        }
    }

    /// Sizes the text editor to its text and, except in a text box or note, centers it vertically in the edit
    /// frame, so typing happens where the label will be drawn.
    private func layoutEditor() {
        guard let field = editor, let id = editingID, let e = model.elements.first(where: { $0.id == id }) else { return }
        field.font = Fonts.font(e.style.font, size: e.style.fontSize * zoom) as NSFont
        // The ink the label is drawn in: a dark label on a light fill even when the canvas ink is light.
        let ink = nsColor(e.resolvingInk(to: canvasInk).labelColor)
        if field.textColor != ink {
            field.textColor = ink
            (field.currentEditor() as? NSTextView)?.insertionPointColor = ink
        }
        let box = viewFrame(editFrame(for: e))
        guard e.kind != .text, e.kind != .note, let cell = field.cell else { field.frame = box; return }
        let height = cell.cellSize(forBounds: NSRect(x: 0, y: 0, width: box.width, height: .greatestFiniteMagnitude)).height
        field.frame = NSRect(x: box.minX, y: box.midY - height / 2, width: box.width, height: height)
    }

    func controlTextDidChange(_ obj: Notification) { layoutEditor() }

    private func viewFrame(_ r: CGRect) -> CGRect {
        CGRect(x: r.minX * zoom + pan.x, y: r.minY * zoom + pan.y, width: r.width * zoom, height: r.height * zoom)
    }

    /// Zooms keeping the model point under `anchor` (view coords) fixed.
    private func zoom(by factor: CGFloat, at anchor: CGPoint) {
        stopJumpAnimation()
        let new = min(max(zoom * factor, zoomRange.lowerBound), zoomRange.upperBound)
        let m = CGPoint(x: (anchor.x - pan.x) / zoom, y: (anchor.y - pan.y) / zoom)
        zoom = new
        pan = CGPoint(x: anchor.x - m.x * new, y: anchor.y - m.y * new)
    }

    /// Selects everything on visible, unlocked layers. Also reachable from Edit ▸ Select All.
    @objc override func selectAll(_ sender: Any?) {
        let editable = Set(model.layers.filter { $0.visible && !$0.locked }.map(\.id))
        selection = Set(model.elements.filter { editable.contains($0.layerID) }.map(\.id))
    }

    override func magnify(with event: NSEvent) {
        zoom(by: 1 + event.magnification, at: convert(event.locationInWindow, from: nil))
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard event.modifierFlags.contains(.command), window?.firstResponder === self,
              let ch = event.charactersIgnoringModifiers else { return super.performKeyEquivalent(with: event) }
        switch ch {
        case "a" where !event.modifierFlags.contains(.shift): selectAll(nil)
        default: return super.performKeyEquivalent(with: event)
        }
        return true
    }

    // Menu commands (View ▸ Zoom, Edit ▸ Delete) arrive through the responder chain.

    @objc func zoomIn(_ sender: Any?) { animatedZoom(by: 1.25) }
    @objc func zoomOut(_ sender: Any?) { animatedZoom(by: 0.8) }
    @objc func zoomActualSize(_ sender: Any?) {
        let anchor = CGPoint(x: bounds.midX, y: bounds.midY)
        let m = CGPoint(x: (anchor.x - pan.x) / zoom, y: (anchor.y - pan.y) / zoom)
        show(Viewport(pan: CGPoint(x: anchor.x - m.x, y: anchor.y - m.y), zoom: 1), animated: true)
    }
    func setZoom(_ target: CGFloat) {
        let clamped = min(max(target, zoomRange.lowerBound), zoomRange.upperBound)
        guard abs(clamped - zoom) > 1e-4 else { return }
        animatedZoom(by: clamped / zoom)
    }

    private func animatedZoom(by factor: CGFloat) {
        let anchor = CGPoint(x: bounds.midX, y: bounds.midY)
        let new = min(max(zoom * factor, zoomRange.lowerBound), zoomRange.upperBound)
        let m = CGPoint(x: (anchor.x - pan.x) / zoom, y: (anchor.y - pan.y) / zoom)
        let nextPan = CGPoint(x: anchor.x - m.x * new, y: anchor.y - m.y * new)
        show(Viewport(pan: nextPan, zoom: new), animated: true)
    }

    func centerOn(_ modelPoint: CGPoint) {
        stopJumpAnimation()
        pan = CGPoint(x: bounds.midX - modelPoint.x * zoom, y: bounds.midY - modelPoint.y * zoom)
    }

    /// Style copied by Copy Style (⌥⌘C), shared across pages and windows.
    private struct CopiedStyle {
        var style: Style
        var routing: Routing?
        var startHead: Arrowhead?
        var endHead: Arrowhead?
    }
    private static var copiedStyle: CopiedStyle?
    /// Canvas coordinates of the latest right-click, for Paste Here and Insert Image.
    private var contextMenuPoint: CGPoint?

    @objc func delete(_ sender: Any?) { deleteSelection() }

    @objc func copy(_ sender: Any?) {
        guard let data = model.clipboardData(for: selection) else { return }
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setData(data, forType: Self.pasteboardType)
        pasteStep = 0
        lastPasteChangeCount = pb.changeCount
    }

    @objc func cut(_ sender: Any?) { copy(sender); deleteSelection(actionName: "Cut") }

    @objc func paste(_ sender: Any?) { paste(at: nil) }

    @objc func pasteHere(_ sender: Any?) { paste(at: contextMenuPoint) }

    /// Pastes clipboard contents. When `target` is given, centers the pasted elements on `target`; otherwise steps
    /// diagonally from the copied location so repeated ⌘V pastes don't stack.
    func paste(at target: CGPoint?) {
        let pb = NSPasteboard.general
        guard let data = pb.data(forType: Self.pasteboardType) else {
            if Self.hasImages(pb) { pasteImages(from: pb, at: target); return }
            // Plain text that is a Mermaid flowchart pastes as a laid-out diagram.
            if editor == nil, let text = pastedMermaid { importMermaid(text, at: target ?? viewportCenter) }
            return
        }
        let keepsLink: (UUID) -> Bool = { [elementExists] in elementExists?($0) ?? false }
        var next = model
        let added: Set<UUID>
        if let target {
            var probe = model
            let probeAdded = probe.paste(data, offset: .zero, keepsLink: keepsLink)
            let box = probe.selectionBounds(probeAdded)
            let offset = box.isNull ? .zero : CGPoint(x: target.x - box.midX, y: target.y - box.midY)
            added = next.paste(data, offset: offset, keepsLink: keepsLink)
            pasteStep = 0
            lastPasteChangeCount = pb.changeCount
        } else {
            // Repeated pastes of the same clipboard step diagonally instead of stacking.
            pasteStep = pb.changeCount == lastPasteChangeCount ? pasteStep + 1 : 1
            lastPasteChangeCount = pb.changeCount
            let step = Double(pasteStep) * 16
            added = next.paste(data, offset: CGPoint(x: step, y: step), keepsLink: keepsLink)
        }
        guard !added.isEmpty else { return }
        selection = added
        onCommit?(next, "Paste")
    }

    @objc func copyStyle(_ sender: Any?) {
        let elements = model.elements.filter { selection.contains($0.id) }
        guard let source = elements.first(where: { $0.kind != .symbol }) ?? elements.first else { return }
        Self.copiedStyle = CopiedStyle(style: source.style, routing: source.connector?.routing,
                                       startHead: source.connector?.startHead, endHead: source.connector?.endHead)
    }

    @objc func pasteStyle(_ sender: Any?) {
        guard let copied = Self.copiedStyle, !selection.isEmpty else { return }
        var next = model
        var changed = false
        for i in next.elements.indices where selection.contains(next.elements[i].id) {
            if next.elements[i].style != copied.style {
                next.elements[i].style = copied.style
                changed = true
            }
            if next.elements[i].kind == .connector, let routing = copied.routing {
                if next.elements[i].connector?.routing != routing {
                    next.elements[i].connector?.setRouting(routing)
                    changed = true
                }
                if let sh = copied.startHead, next.elements[i].connector?.startHead != sh {
                    next.elements[i].connector?.startHead = sh
                    changed = true
                }
                if let eh = copied.endHead, next.elements[i].connector?.endHead != eh {
                    next.elements[i].connector?.endHead = eh
                    changed = true
                }
            }
        }
        guard changed else { return }
        onCommit?(next, "Paste Style")
    }

    /// A standalone copy of the current selection for exporting as PNG or SVG, freezing endpoints bound outside it.
    private func selectionDocument() -> DottieDocument? {
        var picked = model.elements.filter { selection.contains($0.id) }
        guard !picked.isEmpty else { return nil }
        for i in picked.indices where picked[i].kind == .connector {
            guard var c = picked[i].connector else { continue }
            let (s, e) = Connector.endpoints(of: picked[i], in: model)
            if let id = c.start.elementID, !selection.contains(id) { c.start = .free(s) }
            if let id = c.end.elementID, !selection.contains(id) { c.end = .free(e) }
            picked[i].connector = c
        }
        var doc = model
        doc.elements = picked
        doc.timeline = nil
        return doc
    }

    func copyAsPNG() {
        guard let doc = selectionDocument(), let data = Exporter.png(doc) else { NSSound.beep(); return }
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setData(data, forType: .png)
    }

    func copyAsSVG() {
        guard let doc = selectionDocument() else { NSSound.beep(); return }
        let svg = Exporter.svg(doc)
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(svg, forType: .string)
        pb.setData(Data(svg.utf8), forType: NSPasteboard.PasteboardType("public.svg-image"))
    }

    func reverseConnectors() {
        var next = model
        var changed = false
        for i in next.elements.indices where selection.contains(next.elements[i].id) && next.elements[i].kind == .connector {
            guard var c = next.elements[i].connector else { continue }
            swap(&c.start, &c.end)
            if let w = c.waypoints, w.count > 1 { c.waypoints = w.reversed() }
            next.elements[i].connector = c
            changed = true
        }
        guard changed else { return }
        onCommit?(next, "Reverse Direction")
    }

    func setConnectorRouting(_ routing: Routing) {
        var next = model
        var changed = false
        for i in next.elements.indices where selection.contains(next.elements[i].id) && next.elements[i].kind == .connector {
            guard var c = next.elements[i].connector, c.routing != routing else { continue }
            c.setRouting(routing)
            next.elements[i].connector = c
            changed = true
        }
        guard changed else { return }
        onCommit?(next, "Change Routing")
    }

    func takeOutOfContainer() {
        var next = model
        var changed = false
        for id in selection where next.elements.first(where: { $0.id == id })?.containerID != nil {
            if (try? DiagramOps.setParent(&next, id: id, parent: nil)) != nil { changed = true }
        }
        guard changed else { return }
        onCommit?(next, "Take Out of Container")
    }

    func selectContainerContents(_ containerID: UUID) {
        let kids = Set(model.children(of: containerID).map(\.id))
        guard !kids.isEmpty else { return }
        selection = model.expandingGroups(kids)
    }

    func moveSelectionToLayer(_ layerID: UUID) {
        guard !selection.isEmpty else { return }
        var next = model
        next.move(selection, toLayer: layerID)
        guard next != model else { return }
        onCommit?(next, "Move to Layer")
    }

    // MARK: Pictures

    /// Picture files Dottie embeds: bitmaps only, since SVGs are imported as editable shapes.
    private static func isImageFile(_ url: URL) -> Bool {
        guard let type = UTType(filenameExtension: url.pathExtension) else { return false }
        return type.conforms(to: .image) && !type.conforms(to: .svg)
    }

    private func droppedImages(_ info: NSDraggingInfo) -> [URL] {
        let urls = info.draggingPasteboard.readObjects(forClasses: [NSURL.self],
                                                       options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        return urls.filter(Self.isImageFile)
    }

    /// Image files copied in Finder, or picture data copied from another app (a screenshot, a browser image).
    private static func pastedImages(_ pb: NSPasteboard) -> [Data] {
        let urls = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        let files = urls.filter(isImageFile).compactMap { try? Data(contentsOf: $0) }
        if !files.isEmpty || !urls.isEmpty { return files }
        for type in [NSPasteboard.PasteboardType.png, .tiff, NSPasteboard.PasteboardType("public.jpeg"),
                     NSPasteboard.PasteboardType("public.heic")] {
            if let data = pb.data(forType: type) { return [data] }
        }
        return []
    }

    static func hasImages(_ pb: NSPasteboard) -> Bool {
        if pb.availableType(from: [.png, .tiff, NSPasteboard.PasteboardType("public.jpeg"), NSPasteboard.PasteboardType("public.heic")]) != nil {
            return true
        }
        let urls = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        return urls.contains(where: isImageFile)
    }

    func pasteImages(from pb: NSPasteboard, at center: CGPoint? = nil) {
        let images = Self.pastedImages(pb)
        guard !images.isEmpty else { return }
        insertImages(images, at: center ?? viewportCenter, actionName: "Paste")
    }

    /// Embeds pictures in a row centered on `center`, as one undo step. Returns false if none could be read.
    @discardableResult
    func insertImages(_ files: [Data], at center: CGPoint, actionName: String = "Insert Image") -> Bool {
        let usable = model.layers.filter { !$0.locked && $0.visible }
        guard let layer = usable.first(where: { $0.id == activeLayerID }) ?? usable.first else { return false }
        let pictures = files.compactMap { try? ImageImport.normalize($0) }
        guard !pictures.isEmpty else { NSSound.beep(); return false }
        var next = model
        var added = Set<UUID>()
        let gap = 24.0
        var x = center.x - (pictures.map { Double($0.size.width) }.reduce(0, +) + gap * Double(pictures.count - 1)) / 2
        for (image, size) in pictures {
            let e = Element.image(image, frame: CGRect(x: x, y: center.y - size.height / 2, width: size.width, height: size.height),
                                  layerID: layer.id)
            next.elements.append(e)
            added.insert(e.id)
            x += size.width + gap
        }
        selection = added
        tool = .select
        onToolChange?(.select)
        onCommit?(next, actionName)
        return true
    }

    @objc func insertImage(_ sender: Any?) { insertImage(at: nil) }

    private func insertImage(at center: CGPoint?) {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.png, .jpeg, .heic, .tiff, .gif, .bmp, .webP]
        panel.allowsMultipleSelection = true
        panel.message = "Choose pictures to place on the canvas"
        guard panel.runModal() == .OK else { return }
        insertImages(panel.urls.compactMap { try? Data(contentsOf: $0) }, at: center ?? viewportCenter)
    }

    // MARK: Importing SVG

    /// Readable size for an import: small icons grow, huge exports shrink, anything else is untouched.
    private func importScale(for size: CGSize) -> Double {
        let longest = max(size.width, size.height)
        guard longest > 0 else { return 1 }
        if longest < 64 { return 96 / longest }
        if longest > 480 { return 480 / longest }
        return 1
    }

    /// Places each SVG, in a row starting at `center`, as one undo step. Returns false if none could be read.
    @discardableResult
    func importSVGs(_ files: [Data], at center: CGPoint, keepOriginalColors: Bool) -> Bool {
        let usable = model.layers.filter { !$0.locked && $0.visible }
        guard let layer = usable.first(where: { $0.id == activeLayerID }) ?? usable.first else { return false }
        var next = model
        var added = Set<UUID>()
        var x = center.x
        for data in files {
            var options = SVGImporter.Options()
            options.keepOriginalColors = keepOriginalColors
            guard let probe = try? SVGImporter.importElements(from: data, layerID: layer.id, options: options) else { continue }
            options.scale = importScale(for: probe.size)
            guard let art = try? SVGImporter.importElements(from: data, layerID: layer.id, options: options) else { continue }
            let at = CGPoint(x: x + art.size.width / 2, y: center.y)
            added.formUnion(next.insert(art.elements, size: art.size, center: at, layerID: layer.id))
            x += art.size.width + 24
        }
        guard !added.isEmpty else { NSSound.beep(); return false }
        selection = added
        tool = .select
        onToolChange?(.select)
        onCommit?(next, "Import SVG")
        return true
    }

    /// Model coordinates of the middle of what is on screen.
    private var viewportCenter: CGPoint {
        CGPoint(x: (bounds.midX - pan.x) / zoom, y: (bounds.midY - pan.y) / zoom)
    }

    @objc func importSVG(_ sender: Any?) {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.svg]
        panel.allowsMultipleSelection = true
        panel.message = "Choose SVG files to place on the canvas"
        let keep = NSButton(checkboxWithTitle: "Keep original colors", target: nil, action: nil)
        keep.state = .off
        panel.accessoryView = keep
        panel.isAccessoryViewDisclosed = true
        guard panel.runModal() == .OK else { return }
        let files = panel.urls.compactMap { try? Data(contentsOf: $0) }
        let half = files.count > 1 ? CGFloat(files.count - 1) * 120 : 0
        importSVGs(files, at: CGPoint(x: viewportCenter.x - half, y: viewportCenter.y), keepOriginalColors: keep.state == .on)
    }

    /// Places a whole imported scene at its own size (no readable-icon scaling), as one undo step.
    @discardableResult
    private func placeScene(_ item: StencilItem, keepOriginalColors: Bool, actionName: String, at center: CGPoint) -> Bool {
        let usable = model.layers.filter { !$0.locked && $0.visible }
        guard let layer = usable.first(where: { $0.id == activeLayerID }) ?? usable.first else { return false }
        var next = model
        let added = next.insert(item.placed(keepOriginalColors: keepOriginalColors), size: item.size, center: center, layerID: layer.id)
        guard !added.isEmpty else { NSSound.beep(); return false }
        selection = added
        tool = .select
        onToolChange?(.select)
        onCommit?(next, actionName)
        return true
    }

    /// Places an Excalidraw scene as authored.
    @discardableResult
    func importExcalidraw(_ data: Data, at center: CGPoint) -> Bool {
        guard let first = try? ExcalidrawImporter.importItems(from: data, layerID: UUID()).first else { NSSound.beep(); return false }
        let item = StencilItem(name: "Excalidraw", width: first.size.width, height: first.size.height,
                               elements: first.elements, imported: false)
        return placeScene(item, keepOriginalColors: true, actionName: "Import Excalidraw", at: center)
    }

    /// Places the first page of a draw.io file, restyled to this drawing's look unless `keepOriginalColors`.
    @discardableResult
    func importDrawio(_ data: Data, at center: CGPoint, keepOriginalColors: Bool) -> Bool {
        guard let first = try? DrawioImporter.importItems(from: data, layerID: UUID()).first else { NSSound.beep(); return false }
        let item = StencilItem(name: first.name, width: first.size.width, height: first.size.height,
                               elements: first.elements, imported: true)
        return placeScene(item, keepOriginalColors: keepOriginalColors, actionName: "Import draw.io", at: center)
    }

    @objc func importDrawioFile(_ sender: Any?) {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = ["drawio", "xml"].compactMap { UTType(filenameExtension: $0) } + [.xml]
        panel.allowsMultipleSelection = false
        panel.message = "Choose a draw.io diagram (.drawio)"
        let keep = NSButton(checkboxWithTitle: "Keep original colors and clean lines", target: nil, action: nil)
        keep.state = .off
        panel.accessoryView = keep
        panel.isAccessoryViewDisclosed = true
        guard panel.runModal() == .OK, let url = panel.url, let data = try? Data(contentsOf: url) else { return }
        importDrawio(data, at: viewportCenter, keepOriginalColors: keep.state == .on)
    }

    @objc func importExcalidrawScene(_ sender: Any?) {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "excalidraw") ?? .json, .json]
        panel.allowsMultipleSelection = false
        panel.message = "Choose an Excalidraw scene (.excalidraw)"
        guard panel.runModal() == .OK, let url = panel.url, let data = try? Data(contentsOf: url) else { return }
        importExcalidraw(data, at: viewportCenter)
    }

    // MARK: Importing Mermaid

    /// The pasteboard's plain text, when it is a Mermaid flowchart.
    private var pastedMermaid: String? {
        guard let text = NSPasteboard.general.string(forType: .string), MermaidImporter.isFlowchart(text) else { return nil }
        return text
    }

    /// Lays out a Mermaid flowchart centered at `center`, as one undo step. Shows why if it cannot be read.
    @discardableResult
    func importMermaid(_ text: String, at center: CGPoint) -> Bool {
        let usable = model.layers.filter { !$0.locked && $0.visible }
        guard let layer = usable.first(where: { $0.id == activeLayerID }) ?? usable.first else { return false }
        let art: (elements: [Element], size: CGSize, notes: [String])
        do { art = try MermaidImporter.elements(from: text) } catch {
            Alerts.show(error, title: "Couldn't import the Mermaid diagram", over: window)
            return false
        }
        var next = model
        let added = next.insert(art.elements, size: art.size, center: center, layerID: layer.id)
        guard !added.isEmpty else { NSSound.beep(); return false }
        selection = added
        tool = .select
        onToolChange?(.select)
        onCommit?(next, "Import Mermaid")
        return true
    }

    @objc func importMermaidFile(_ sender: Any?) {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = MermaidImporter.fileExtensions.compactMap { UTType(filenameExtension: $0) } + [.plainText]
        panel.allowsMultipleSelection = false
        panel.message = "Choose a Mermaid flowchart (.mmd)"
        guard panel.runModal() == .OK, let url = panel.url, let data = try? Data(contentsOf: url) else { return }
        importMermaid(String(decoding: data, as: UTF8.self), at: viewportCenter)
    }

    // Dropping .svg files from Finder places them under the cursor; hold ⌥ to keep original colors.

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        registerForDraggedTypes([.fileURL, NSPasteboard.PasteboardType(DraggedStencil.typeIdentifier)])
    }

    private func draggedStencil(_ info: NSDraggingInfo) -> DraggedStencil? {
        guard let data = info.draggingPasteboard.data(forType: NSPasteboard.PasteboardType(DraggedStencil.typeIdentifier))
        else { return nil }
        return try? JSONDecoder().decode(DraggedStencil.self, from: data)
    }

    /// Puts a stencil or an extension shape on the canvas at the middle of the view.
    @discardableResult
    func place(_ source: PlaceRequest.Source) -> Bool {
        switch source {
        case .stencil(let item, let keep): return placeStencil(item, keepOriginalColors: keep)
        case .extensionShape(let id, let shape): return placeExtensionShape(extensionID: id, shape: shape)
        }
    }

    /// Puts an extension shape with its default parameters at the middle of the view, as one undo step.
    @discardableResult
    func placeExtensionShape(extensionID: String, shape: String) -> Bool {
        guard let runtime = ExtensionHost.shared.runtime(for: extensionID), let def = runtime.shape(named: shape) else { return false }
        let params = Dictionary(uniqueKeysWithValues: def.parameters.map { ($0.name, $0.default) })
        let c = viewportCenter
        var next = model
        do {
            let e = try DiagramOps.addExtensionShape(&next, runtime: runtime, shape: shape, params: params,
                                                     frame: CGRect(x: c.x - 50, y: c.y - 50, width: 100, height: 100),
                                                     at: CGPoint(x: c.x - 50, y: c.y - 50))
            selection = [e.id]
            tool = .select
            onToolChange?(.select)
            onCommit?(next, "Add \(def.name)")
            return true
        } catch {
            ExtensionHost.report("\(runtime.manifest.name): \(ExtensionHost.message(error))")
            NSSound.beep()
            return false
        }
    }

    /// Puts a stencil on the canvas centered at `center` (the view's middle by default), as one undo step.
    @discardableResult
    func placeStencil(_ item: StencilItem, keepOriginalColors: Bool, at center: CGPoint? = nil) -> Bool {
        let usable = model.layers.filter { !$0.locked && $0.visible }
        guard let layer = usable.first(where: { $0.id == activeLayerID }) ?? usable.first else { return false }
        var next = model
        let added = next.place(item, center: center ?? viewportCenter, layerID: layer.id, keepOriginalColors: keepOriginalColors)
        guard !added.isEmpty else { return false }
        selection = added
        tool = .select
        onToolChange?(.select)
        onCommit?(next, "Place \(item.name)")
        return true
    }

    private func droppedFiles(_ info: NSDraggingInfo, ext: String) -> [URL] {
        let urls = info.draggingPasteboard.readObjects(forClasses: [NSURL.self],
                                                       options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        return urls.filter { $0.pathExtension.lowercased() == ext }
    }

    private func droppedSVGs(_ info: NSDraggingInfo) -> [URL] { droppedFiles(info, ext: "svg") }

    private func droppedMermaid(_ info: NSDraggingInfo) -> URL? {
        MermaidImporter.fileExtensions.lazy.compactMap { self.droppedFiles(info, ext: $0).first }.first
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        draggedStencil(sender) != nil || !droppedImages(sender).isEmpty || !droppedSVGs(sender).isEmpty
            || !droppedFiles(sender, ext: "excalidraw").isEmpty || !droppedFiles(sender, ext: "drawio").isEmpty
            || droppedMermaid(sender) != nil ? .copy : []
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        if playhead != nil { return false }
        if let dragged = draggedStencil(sender) {
            let raw = convert(sender.draggingLocation, from: nil)
            let at = CGPoint(x: (raw.x - pan.x) / zoom, y: (raw.y - pan.y) / zoom)
            return placeStencil(dragged.item, keepOriginalColors: dragged.keepOriginalColors, at: at)
        }
        if let scene = droppedFiles(sender, ext: "excalidraw").first, let data = try? Data(contentsOf: scene) {
            let raw = convert(sender.draggingLocation, from: nil)
            return importExcalidraw(data, at: CGPoint(x: (raw.x - pan.x) / zoom, y: (raw.y - pan.y) / zoom))
        }
        if let file = droppedMermaid(sender), let data = try? Data(contentsOf: file) {
            let raw = convert(sender.draggingLocation, from: nil)
            return importMermaid(String(decoding: data, as: UTF8.self), at: CGPoint(x: (raw.x - pan.x) / zoom, y: (raw.y - pan.y) / zoom))
        }
        if let scene = droppedFiles(sender, ext: "drawio").first, let data = try? Data(contentsOf: scene) {
            let raw = convert(sender.draggingLocation, from: nil)
            return importDrawio(data, at: CGPoint(x: (raw.x - pan.x) / zoom, y: (raw.y - pan.y) / zoom),
                                keepOriginalColors: NSEvent.modifierFlags.contains(.option))
        }
        if !droppedImages(sender).isEmpty {
            let raw = convert(sender.draggingLocation, from: nil)
            return insertImages(droppedImages(sender).compactMap { try? Data(contentsOf: $0) },
                                at: CGPoint(x: (raw.x - pan.x) / zoom, y: (raw.y - pan.y) / zoom))
        }
        let files = droppedSVGs(sender).compactMap { try? Data(contentsOf: $0) }
        guard !files.isEmpty else { return false }
        let raw = convert(sender.draggingLocation, from: nil)
        let at = CGPoint(x: (raw.x - pan.x) / zoom, y: (raw.y - pan.y) / zoom)
        return importSVGs(files, at: at, keepOriginalColors: NSEvent.modifierFlags.contains(.option))
    }

    @objc func duplicate(_ sender: Any?) {
        guard editor == nil, !selection.isEmpty else { return } // ⌘D while typing a label must not clone the shape
        var next = model
        let added = next.duplicate(selection)
        selection = added
        onCommit?(next, "Duplicate")
    }

    // MARK: Context menu

    /// Right-clicking a shape selects it (with its group) unless it is already selected, and shows what can be done
    /// to the selection; empty canvas clears the selection and shows what can be added to the page.
    override func menu(for event: NSEvent) -> NSMenu? {
        if playhead != nil { return nil }
        endEditing()
        linkSources = nil
        let clickPoint = point(event)
        contextMenuPoint = clickPoint
        if canvasMode == .design {
            return designContextMenu(at: clickPoint)
        }
        if let hit = spatial.element(at: clickPoint, in: model, skipping: hiddenInEditor) {
            if !selection.contains(hit.id) { selection = model.expandingGroups([hit.id]) }
        } else {
            selection = []
        }
        let menu = NSMenu()
        guard let actions = editorActions?(selection) else { return nil }
        if selection.isEmpty { fillCanvasMenu(menu, actions, at: clickPoint) } else { fillSelectionMenu(menu, actions) }
        return menu
    }

    private func designContextMenu(at p: CGPoint) -> NSMenu {
        let menu = NSMenu()
        func addItem(_ title: String, symbol: String? = nil, action: @escaping () -> Void) {
            let item = NSMenuItem(title: title, action: #selector(runDesignMenuAction(_:)), keyEquivalent: "")
            item.target = self
            item.symbolImage = symbol
            item.representedObject = action
            menu.addItem(item)
        }

        // 1. Right-click on a comment pin
        if let tid = designPinHit(p), let thread = designThreads.first(where: { $0.id == tid }) {
            addItem("Open Thread", symbol: "bubble.left.and.text.bubble.right") { [weak self] in
                self?.onDesignMenuAction?(.openThread(tid))
            }
            let isResolved = thread.status == .resolved
            addItem(isResolved ? "Reopen Comment" : "Resolve Comment",
                    symbol: isResolved ? "arrow.uturn.backward.circle" : "checkmark.circle") { [weak self] in
                self?.onDesignMenuAction?(.toggleResolveThread(tid))
            }
            menu.addItem(.separator())
            addItem("Delete Comment", symbol: "trash") { [weak self] in
                self?.onDesignMenuAction?(.deleteThread(tid))
            }
            return menu
        }

        // 2. Right-click on a shape
        if let hit = spatial.element(at: p, in: model, skipping: hiddenInEditor, tolerance: 8 / zoom) {
            selection = [hit.id]
            let pin = pinPoint(for: hit)
            let name = hit.text?.split(separator: "\n").first.map(String.init) ?? hit.kind.rawValue.capitalized

            if let linkTarget = hit.link {
                addItem("Drill In", symbol: "arrow.down.right.square") { [weak self] in
                    guard let self else { return }
                    let src = self.model.id
                    let dst = self.findPage?(linkTarget)
                    if self.jump(to: linkTarget), let dst, dst != src {
                        self.onDesignDrillIn?(src, dst)
                    }
                }
                menu.addItem(.separator())
            } else if let outside = hit.outsideLink {
                addItem("Open Link", symbol: "arrow.up.right.square") { [weak self] in
                    self?.onOpenOutsideLink?(outside)
                }
                menu.addItem(.separator())
            }

            addItem("Add Comment…", symbol: "bubble.left") { [weak self] in
                self?.onDesignMenuAction?(.startComment(anchor: .element(hit.id), fallback: pin, presetIntent: nil, presetText: nil))
            }
            addItem("Ask Agent to Explain", symbol: "questionmark.circle") { [weak self] in
                self?.onDesignMenuAction?(.startComment(anchor: .element(hit.id), fallback: pin, presetIntent: .explain,
                                                        presetText: "Explain what \"\(name)\" does and how it fits into the system."))
            }
            addItem("Ask Agent to Drill Down", symbol: "arrow.down.right.square") { [weak self] in
                self?.onDesignMenuAction?(.startComment(anchor: .element(hit.id), fallback: pin, presetIntent: .drillDown,
                                                        presetText: "Drill into \"\(name)\" by creating a detailed sub-page with drill_in."))
            }
            addItem("Request Change…", symbol: "wand.and.stars") { [weak self] in
                self?.onDesignMenuAction?(.startComment(anchor: .element(hit.id), fallback: pin, presetIntent: .change, presetText: ""))
            }
            menu.addItem(.separator())
            addItem("Copy Element ID", symbol: "doc.on.doc") {
                let pb = NSPasteboard.general
                pb.clearContents()
                pb.setString(hit.id.uuidString, forType: .string)
            }
            addItem("Switch to Edit Mode", symbol: "pencil") { [weak self] in
                self?.onDesignMenuAction?(.switchToEditMode)
            }
            return menu
        }

        // 3. Right-click on empty canvas
        addItem("Add Comment Here…", symbol: "bubble.left") { [weak self] in
            self?.onDesignMenuAction?(.startComment(anchor: .point(p), fallback: p, presetIntent: nil, presetText: nil))
        }
        menu.addItem(.separator())
        addItem("Send Pending Comments to Agent", symbol: "paperplane.fill") { [weak self] in
            self?.onDesignMenuAction?(.submitPending)
        }
        addItem("Copy Agent Prompt", symbol: "doc.on.doc") { [weak self] in
            self?.onDesignMenuAction?(.copyPrompt)
        }
        addItem("Toggle Threads & Questions Drawer", symbol: "sidebar.trailing") { [weak self] in
            self?.onDesignMenuAction?(.toggleThreadsDrawer)
        }
        menu.addItem(.separator())
        let fitItem = NSMenuItem(title: "Zoom to Fit", action: #selector(zoomToFit(_:)), keyEquivalent: "")
        fitItem.target = self
        fitItem.symbolImage = "arrow.up.left.and.arrow.down.right"
        menu.addItem(fitItem)
        addItem("Switch to Edit Mode", symbol: "pencil") { [weak self] in
            self?.onDesignMenuAction?(.switchToEditMode)
        }
        return menu
    }

    @objc private func runDesignMenuAction(_ sender: NSMenuItem) {
        (sender.representedObject as? () -> Void)?()
    }

    private func selectionMenuHeader(for elements: [Element]) -> String {
        if elements.count > 1 { return "\(elements.count) Elements" }
        guard let e = elements.first else { return "Selection" }
        if let sym = e.symbol.flatMap({ model.symbolIndex[$0] }) { return sym.name }
        if e.container != nil { return "Container" }
        switch e.kind {
        case .rectangle: return "Rectangle"
        case .ellipse: return "Ellipse"
        case .diamond: return "Diamond"
        case .text: return "Text"
        case .note: return "Sticky Note"
        case .connector: return "Connector"
        case .freehand: return "Drawing"
        case .path: return "Shape"
        case .image: return "Image"
        case .symbol: return "Symbol"
        }
    }

    /// A shape's menu: editing, style & export, element-specific actions, arranging, symbols, links and animation.
    private func fillSelectionMenu(_ menu: NSMenu, _ actions: EditorActions) {
        func add(_ title: String, _ action: Selector, symbol: String? = nil, key: String = "",
                 modifiers: NSEvent.ModifierFlags = .command) {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
            item.target = self
            if !key.isEmpty { item.keyEquivalentModifierMask = modifiers }
            item.symbolImage = symbol
            menu.addItem(item)
        }

        let elements = model.elements.filter { selection.contains($0.id) }
        menu.addItem(.sectionHeader(title: selectionMenuHeader(for: elements)))

        // Quick label editing for a single labelable element.
        if elements.count == 1, let single = elements.first,
           single.kind != .image && single.kind != .symbol && single.kind != .freehand {
            let hasText = !(single.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            menu.addItem(ClosureMenuItem(hasText ? "Edit Label" : "Add Label", symbol: "character.cursor.ibeam") { [weak self] in
                self?.beginEditing(single.id)
            })
            menu.addItem(.separator())
        }

        // Clipboard & style
        add("Cut", #selector(cut(_:)), symbol: "scissors", key: "x")
        add("Copy", #selector(copy(_:)), symbol: "doc.on.doc", key: "c")
        menu.addItem(.submenu("Copy As", symbol: "square.and.arrow.up") { m in
            m.addItem(ClosureMenuItem("Copy as PNG", symbol: "photo") { [weak self] in self?.copyAsPNG() })
            m.addItem(ClosureMenuItem("Copy as SVG", symbol: "chevron.left.forwardslash.chevron.right") { [weak self] in self?.copyAsSVG() })
        })
        add("Paste", #selector(paste(_:)), symbol: "doc.on.clipboard", key: "v")
        add("Duplicate", #selector(duplicate(_:)), symbol: "plus.square.on.square", key: "d")
        add("Delete", #selector(delete(_:)), symbol: "trash", key: "\u{8}", modifiers: [])
        menu.addItem(.separator())
        add("Copy Style", #selector(copyStyle(_:)), symbol: "eyedropper", key: "c", modifiers: [.command, .option])
        add("Paste Style", #selector(pasteStyle(_:)), symbol: "paintbrush", key: "v", modifiers: [.command, .option])

        // Connector-specific actions
        let connectors = elements.filter { $0.kind == .connector }
        if !connectors.isEmpty {
            menu.addItem(.separator())
            menu.addItem(ClosureMenuItem("Reverse Direction", symbol: "arrow.left.arrow.right") { [weak self] in self?.reverseConnectors() })
            let routings = Set(connectors.compactMap { $0.connector?.routing })
            menu.addItem(.submenu("Routing", symbol: "point.topleft.down.to.point.bottomright.curvepath") { m in
                let choices: [(Routing, String, String)] = [
                    (.straight, "Straight", "line.diagonal"),
                    (.curved, "Curved", "point.topleft.down.to.point.bottomright.curvepath"),
                    (.elbow, "Elbow", "arrow.turn.down.right")
                ]
                for (routing, title, symbol) in choices {
                    let state: NSControl.StateValue = routings.count == 1 && routings.contains(routing) ? .on : .off
                    m.addItem(ClosureMenuItem(title, symbol: symbol, state: state) { [weak self] in
                        self?.setConnectorRouting(routing)
                    })
                }
            })
            if connectors.contains(where: { $0.connector?.waypoints != nil }) {
                menu.addItem(ClosureMenuItem("Remove Bends", symbol: "arrow.uturn.backward") { [weak self] in self?.removeBends() })
            }
        }

        // Grouping, containers, layers & arrangement
        menu.addItem(.separator())
        if actions.selectionCount >= 2 {
            menu.addItem(ClosureMenuItem("Group", symbol: "rectangle.3.group", key: "g", modifiers: [.command, .option], actions.group))
        }
        if actions.grouped {
            menu.addItem(ClosureMenuItem("Ungroup", symbol: "rectangle.on.rectangle.slash", key: "g", modifiers: [.command, .option, .shift], actions.ungroup))
        }
        if elements.contains(where: { $0.kind != .connector }) {
            menu.addItem(ClosureMenuItem("Put in Container", symbol: "rectangle.dashed", key: "k", modifiers: [.command, .option], actions.contain))
        }
        if elements.contains(where: { $0.containerID != nil }) {
            menu.addItem(ClosureMenuItem("Take Out of Container", symbol: "rectangle.portrait.and.arrow.right") { [weak self] in
                self?.takeOutOfContainer()
            })
        }
        if elements.count == 1, let c = elements.first, c.container != nil, !model.children(of: c.id).isEmpty {
            menu.addItem(ClosureMenuItem("Select Contents", symbol: "selection.pin.in.out") { [weak self] in
                self?.selectContainerContents(c.id)
            })
        }
        menu.addItem(.submenu("Arrange", symbol: "square.3.layers.3d") { m in
            m.addItem(ClosureMenuItem("Bring to Front", symbol: "square.3.layers.3d.top.filled", key: "f", modifiers: [.command, .option]) { actions.reorder(.toFront) })
            m.addItem(ClosureMenuItem("Bring Forward", symbol: "square.2.layers.3d.top.filled") { actions.reorder(.forward) })
            m.addItem(ClosureMenuItem("Send Backward", symbol: "square.2.layers.3d.bottom.filled") { actions.reorder(.backward) })
            m.addItem(ClosureMenuItem("Send to Back", symbol: "square.3.layers.3d.bottom.filled", key: "b", modifiers: [.command, .option]) { actions.reorder(.toBack) })
        })
        if actions.selectionCount >= 2 {
            menu.addItem(.submenu("Align", symbol: "align.horizontal.left") { m in
                m.addItem(ClosureMenuItem("Left", symbol: "align.horizontal.left") { actions.align(.left) })
                m.addItem(ClosureMenuItem("Center Horizontally", symbol: "align.horizontal.center") { actions.align(.centerX) })
                m.addItem(ClosureMenuItem("Right", symbol: "align.horizontal.right") { actions.align(.right) })
                m.addItem(.separator())
                m.addItem(ClosureMenuItem("Top", symbol: "align.vertical.top") { actions.align(.top) })
                m.addItem(ClosureMenuItem("Center Vertically", symbol: "align.vertical.center") { actions.align(.centerY) })
                m.addItem(ClosureMenuItem("Bottom", symbol: "align.vertical.bottom") { actions.align(.bottom) })
            })
        }
        if actions.selectionCount >= 3 {
            menu.addItem(.submenu("Distribute", symbol: "distribute.horizontal") { m in
                m.addItem(ClosureMenuItem("Horizontally", symbol: "distribute.horizontal") { actions.distribute(.horizontal) })
                m.addItem(ClosureMenuItem("Vertically", symbol: "distribute.vertical") { actions.distribute(.vertical) })
            })
        }
        let unlockedLayers = model.layers.filter { !$0.locked }
        if model.layers.count > 1, !unlockedLayers.isEmpty {
            let currentLayers = Set(elements.map(\.layerID))
            menu.addItem(.submenu("Move to Layer", symbol: "square.stack.3d.up") { m in
                for layer in unlockedLayers.reversed() {
                    let state: NSControl.StateValue = currentLayers.count == 1 && currentLayers.contains(layer.id) ? .on : .off
                    m.addItem(ClosureMenuItem(layer.name, state: state) { [weak self] in
                        self?.moveSelectionToLayer(layer.id)
                    })
                }
            })
        }

        // Symbols
        menu.addItem(.separator())
        if actions.instanceSelected {
            menu.addItem(ClosureMenuItem("Edit Symbol", symbol: "pencil.and.outline", key: "e", modifiers: [.command, .option], actions.editSymbol))
            menu.addItem(ClosureMenuItem("Break Apart", symbol: "rectangle.split.2x2", key: "b", modifiers: .command, actions.breakApart))
        } else {
            menu.addItem(ClosureMenuItem("Convert to Symbol", symbol: "square.on.square.dashed", key: String(UnicodeScalar(NSF8FunctionKey)!), modifiers: [], actions.makeSymbol))
        }
        if actions.editingSymbol {
            menu.addItem(ClosureMenuItem("Done Editing Symbol", symbol: "checkmark.circle", actions.doneEditingSymbol))
        }

        // Links
        menu.addItem(.separator())
        add("Link to Element…", #selector(linkToElement(_:)), symbol: "link")
        if selectionHasLink {
            add("Follow Link", #selector(followLink(_:)), symbol: "arrow.up.right.square")
            add("Remove Link", #selector(removeLink(_:)), symbol: "link.badge.minus")
        }

        // Animation
        menu.addItem(.separator())
        menu.addItem(.submenu("Animate", symbol: "sparkles") { m in
            m.addItem(.submenu("Add Transition", symbol: "wand.and.stars") { t in
                for (i, group) in [DottieKit.Transition.entrances, DottieKit.Transition.exits, DottieKit.Transition.emphasis].enumerated() {
                    if i > 0 { t.addItem(.separator()) }
                    for tr in group { t.addItem(ClosureMenuItem(tr.title) { actions.addTransition(tr) }) }
                }
            })
            if actions.connectorsSelected > 0 {
                m.addItem(ClosureMenuItem("Send Packet Along Arrow", symbol: "paperplane", actions.sendPacket))
            }
            if elements.contains(where: { $0.kind == .connector || $0.kind == .freehand }) {
                m.addItem(ClosureMenuItem("March Selected Lines", symbol: "figure.walk", actions.marchSelection))
            }
            if actions.hasAnimation {
                m.addItem(ClosureMenuItem("Repeat Selection's Animation", symbol: "repeat", actions.repeatSelection))
                m.addItem(ClosureMenuItem("Clear Keys from Selection", symbol: "eraser", actions.clearKeys))
            }
            m.addItem(.separator())
            m.addItem(ClosureMenuItem("Frame Camera on Selection", symbol: "video", actions.frameCamera))
        })

        // Extension commands that act on a selection; the actions run with this selection.
        let commands = ExtensionHost.shared.commands.filter { $0.command.when == "selection" }
        if !commands.isEmpty {
            menu.addItem(.separator())
            if commands.count <= 3 {
                for item in commands {
                    menu.addItem(ClosureMenuItem(item.command.name, symbol: "puzzlepiece.extension") {
                        actions.runExtensionCommand(item.extension, item.command)
                    })
                }
            } else {
                menu.addItem(.submenu("Extensions", symbol: "puzzlepiece.extension") { m in
                    for item in commands {
                        m.addItem(ClosureMenuItem(item.command.name) {
                            actions.runExtensionCommand(item.extension, item.command)
                        })
                    }
                })
            }
        }
    }

    /// Empty canvas: what can be added to the page, view toggles, and its animation.
    private func fillCanvasMenu(_ menu: NSMenu, _ actions: EditorActions, at clickPoint: CGPoint) {
        func add(_ title: String, _ action: Selector, symbol: String? = nil, key: String = "",
                 modifiers: NSEvent.ModifierFlags = .command) {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
            item.target = self
            if !key.isEmpty { item.keyEquivalentModifierMask = modifiers }
            item.symbolImage = symbol
            menu.addItem(item)
        }

        menu.addItem(.sectionHeader(title: "Canvas"))
        add("Paste Here", #selector(pasteHere(_:)), symbol: "doc.on.clipboard", key: "v")
        add("Select All", #selector(selectAll(_:)), symbol: "checkmark.square", key: "a")
        menu.addItem(.separator())
        menu.addItem(ClosureMenuItem("Insert Image…", symbol: "photo.badge.plus", key: "i", modifiers: [.command, .option]) { [weak self] in
            self?.insertImage(at: clickPoint)
        })
        menu.addItem(.submenu("Import", symbol: "square.and.arrow.down") { m in
            let svg = NSMenuItem(title: "SVG…", action: #selector(importSVG(_:)), keyEquivalent: "i")
            svg.target = self
            svg.keyEquivalentModifierMask = [.command, .shift]
            svg.symbolImage = "chevron.left.forwardslash.chevron.right"
            m.addItem(svg)
            let ex = NSMenuItem(title: "Excalidraw…", action: #selector(importExcalidrawScene(_:)), keyEquivalent: "")
            ex.target = self
            m.addItem(ex)
            let drawio = NSMenuItem(title: "draw.io…", action: #selector(importDrawioFile(_:)), keyEquivalent: "")
            drawio.target = self
            m.addItem(drawio)
            let mmd = NSMenuItem(title: "Mermaid…", action: #selector(importMermaidFile(_:)), keyEquivalent: "")
            mmd.target = self
            m.addItem(mmd)
        })
        if actions.editingSymbol {
            menu.addItem(.separator())
            menu.addItem(ClosureMenuItem("Done Editing Symbol", symbol: "checkmark.circle", actions.doneEditingSymbol))
        }
        menu.addItem(.separator())
        add("Zoom to Fit", #selector(zoomToFit(_:)), symbol: "arrow.up.left.and.down.right.magnifyingglass", key: "9")
        add("Actual Size", #selector(zoomActualSize(_:)), symbol: "1.magnifyingglass", key: "0")
        menu.addItem(ClosureMenuItem("Show Grid", symbol: "grid", key: "'", modifiers: .command, state: showGrid ? .on : .off) { [weak self] in
            guard let self else { return }
            UserDefaults.standard.set(!self.showGrid, forKey: Pref.showGrid)
        })
        menu.addItem(ClosureMenuItem("Show Rulers", symbol: "ruler", key: "r", modifiers: [.command, .shift], state: showRulers ? .on : .off) { [weak self] in
            guard let self else { return }
            UserDefaults.standard.set(!self.showRulers, forKey: Pref.showRulers)
        })
        menu.addItem(.separator())
        if actions.hasAnimation {
            menu.addItem(ClosureMenuItem("Add Scene Marker", symbol: "flag") { actions.addScene(nil) })
        } else {
            menu.addItem(ClosureMenuItem("New Animation", symbol: "sparkles", actions.newAnimation))
        }
        if !model.elements.isEmpty {
            menu.addItem(.submenu("Build Diagram", symbol: "play.rectangle.on.rectangle") { m in
                for style in BuildStyle.allCases { m.addItem(ClosureMenuItem(style.title) { actions.buildDiagram(style) }) }
            })
        }
        if actions.hasNextPage {
            menu.addItem(ClosureMenuItem("Magic Move to Next Page", symbol: "wand.and.rays", actions.magicMove))
        }
    }

    private var selectionHasLink: Bool { model.elements.contains { selection.contains($0.id) && ($0.link != nil || $0.url != nil) } }

    /// Waits for a click on the shape the selection should link to.
    @objc func linkToElement(_ sender: Any?) {
        guard !selection.isEmpty else { return }
        if tool != .select { switchTool(.select) }
        linkSources = selection
        linkSourcePage = model.id
    }

    @objc func removeLink(_ sender: Any?) {
        var next = model
        guard (try? next.setLink(selection, to: nil)) != nil, (try? next.setURL(selection, to: nil)) != nil, next != model else { return }
        onCommit?(next, "Remove Link")
    }


    /// Ends Link to Element… with a click at `p`: a shape outside the sources gets the link; empty canvas cancels;
    /// a connector or one of the sources beeps and keeps waiting.
    private func finishLink(at p: CGPoint) {
        guard let sources = linkSources else { return }
        guard let hit = spatial.element(at: p, in: model, skipping: hiddenInEditor) else { linkSources = nil; return }
        guard hit.kind != .connector, !sources.contains(hit.id) else { NSSound.beep(); return }
        let sourcePage = linkSourcePage
        linkSources = nil
        if let sourcePage, sourcePage != model.id {
            // Picked on another page: link there, then go back to where the links start.
            guard onLinkOtherPage?(sources, sourcePage, hit.id) == true else { NSSound.beep(); return }
            onShowPage?(sourcePage)
            selection = sources.intersection(model.elements.map(\.id))
            return
        }
        var next = model
        guard (try? next.setLink(sources, to: hit.id)) != nil else { NSSound.beep(); return }
        onCommit?(next, "Link")
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(linkToElement(_:)):
            return !selection.isEmpty
        case #selector(followLink(_:)), #selector(removeLink(_:)):
            return selectionHasLink
        case #selector(delete(_:)), #selector(copy(_:)), #selector(cut(_:)), #selector(duplicate(_:)), #selector(copyStyle(_:)):
            return !selection.isEmpty
        case #selector(pasteStyle(_:)):
            return !selection.isEmpty && Self.copiedStyle != nil
        case #selector(paste(_:)), #selector(pasteHere(_:)):
            return NSPasteboard.general.data(forType: Self.pasteboardType) != nil || Self.hasImages(NSPasteboard.general)
                || pastedMermaid != nil
        case #selector(selectAll(_:)):
            let editable = Set(model.layers.filter { $0.visible && !$0.locked }.map(\.id))
            return model.elements.contains { editable.contains($0.layerID) }
        default: return true
        }
    }

    private func deleteSelection(actionName: String = "Delete") {
        guard !selection.isEmpty else { return }
        var next = model
        next.remove(selection)
        selection = []
        onCommit?(next, actionName)
    }

    override func resetCursorRects() {
        if spaceDown {
            addCursorRect(bounds, cursor: gesture.map { if case .panning = $0 { return true } else { return false } } == true ? .closedHand : .openHand)
        } else if linkSources != nil {
            addCursorRect(bounds, cursor: .crosshair)
        } else if canvasMode == .design {
            if designCommentArmed || designLassoArmed {
                addCursorRect(bounds, cursor: .crosshair)
            } else if designHoverPinID != nil || designHoverBadge || designHoveringLinkedShape() {
                addCursorRect(bounds, cursor: .pointingHand)
            }
        }
    }

    override func scrollWheel(with event: NSEvent) {
        if event.modifierFlags.contains(.command) { // ⌘ + wheel zooms around the cursor
            let dy = event.hasPreciseScrollingDeltas ? event.scrollingDeltaY : event.scrollingDeltaY * 8
            zoom(by: exp(dy * 0.01), at: convert(event.locationInWindow, from: nil))
            return
        }
        stopJumpAnimation()
        pan = CGPoint(x: pan.x + event.scrollingDeltaX, y: pan.y + event.scrollingDeltaY)
    }

    override func keyUp(with event: NSEvent) {
        if Self.flowDirection(event.keyCode) != nil { finishNudge() } // the arrow is up: the nudge is one undo step
        if event.keyCode == 49 { spaceDown = false } else { super.keyUp(with: event) }
    }

    // MARK: Snapping

    private var snapToObjects: Bool { Pref.bool(Pref.snapToObjects, default: true) }
    private var gridSize: Double? {
        Pref.bool(Pref.snapToGrid, default: false) ? (UserDefaults.standard.object(forKey: Pref.gridSize) as? Double ?? Pref.gridSizeDefault) : nil
    }

    /// Grid-snaps a point unless ⌘ is held.
    private func snapped(_ p: CGPoint, _ event: NSEvent) -> CGPoint {
        guard let g = gridSize, !event.modifierFlags.contains(.command) else { return p }
        return CGPoint(x: Snap.grid(p.x, size: g), y: Snap.grid(p.y, size: g))
    }

    // MARK: Connector helpers

    /// Topmost non-connector shape under `p`.
    func shape(at p: CGPoint, in doc: DottieDocument) -> Element? {
        doc.orderedElements.last { e in
            e.kind != .connector && e.frame.insetBy(dx: -6, dy: -6).contains(p)
                && doc.layers.first { $0.id == e.layerID }.map { $0.visible && !$0.locked } == true
        }
    }

    /// Binds to the shape under the cursor (snapping to a connection point when close), otherwise stays free.
    func endpoint(at p: CGPoint, in doc: DottieDocument) -> Endpoint {
        guard let s = shape(at: p, in: doc) else { return .free(p) }
        return Connector.endpoint(near: p, on: s)
    }

    func connectorEndpointHit(_ p: CGPoint) -> (UUID, Bool)? {
        guard let id = singleSelectionID, let c = model.elements.first(where: { $0.id == id }), c.kind == .connector else { return nil }
        let (a, b) = Connector.endpoints(of: c, in: model)
        if hypot(p.x - a.x, p.y - a.y) <= 8 / zoom { return (id, true) }
        if hypot(p.x - b.x, p.y - b.y) <= 8 / zoom { return (id, false) }
        return nil
    }

    // MARK: Mouse

    /// A click on the canvas of a window in the background acts straight away (selecting the shape under it),
    /// rather than only bringing the window forward and needing a second click.
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        finishFlowchart() // ⌘ was let go somewhere the canvas didn't hear it
        finishNudge()
        pressPoint = convert(event.locationInWindow, from: nil)
        dragging = false
        endEditing()
        stopJumpAnimation()
        window?.makeFirstResponder(self)
        if spaceDown {
            gesture = .panning
            panAnchor = (convert(event.locationInWindow, from: nil), pan)
            window?.invalidateCursorRects(for: self)
            return
        }
        if canvasMode == .design {
            handleDesignMouseDown(event)
            return
        }
        if playhead != nil { return }
        if tool.behavior.editsSelection, let view = posedCameraView, let hit = cameraHit(point(event), view) {
            gesture = .camera(corner: hit, original: view, start: point(event))
            cameraDraft = view
            return
        }
        if linkSources != nil { finishLink(at: point(event)); return }
        if showRulers {
            let raw = convert(event.locationInWindow, from: nil)
            let inTop = raw.y < rulerSize, inLeft = raw.x < rulerSize
            if inTop != inLeft, model.guidesLocked != true { // a drag from a ruler pulls out a guide (the corner does nothing)
                baseline = model
                var next = model
                let q = point(event)
                if inLeft { next.guidesX = (next.guidesX ?? []) + [q.x] } else { next.guidesY = (next.guidesY ?? []) + [q.y] }
                gesture = .guide(vertical: inLeft, index: (inLeft ? next.guidesX : next.guidesY)!.count - 1)
                model = next
                return
            }
        }
        let current = tool.behavior
        var p = point(event)
        if current.snapsPress { p = snapped(p, event) }
        dragStart = p
        current.press(self, at: p, event: event)
    }

    /// Starts a gesture from the page as it is now (`baseline`), and returns the layer new elements go on: the
    /// active one, else the first that is visible and unlocked. Nil when there is none to draw on.
    func startPress() -> UUID? {
        baseline = model
        let usable = model.layers.filter { !$0.locked && $0.visible }
        return (usable.first(where: { $0.id == activeLayerID }) ?? usable.first)?.id
    }

    override func mouseDragged(with event: NSEvent) {
        rulerCursor = convert(event.locationInWindow, from: nil)
        if case .panning? = gesture {
            let raw = convert(event.locationInWindow, from: nil)
            pan = CGPoint(x: panAnchor.pan.x + raw.x - panAnchor.raw.x, y: panAnchor.pan.y + raw.y - panAnchor.raw.y)
            return
        }
        if canvasMode == .design {
            handleDesignMouseDragged(event)
            return
        }
        if playhead != nil { return }
        if case .camera(let corner, let original, let start)? = gesture {
            let q = point(event)
            if let corner {
                // The opposite corner stays put; the view keeps its shape, sized by the larger pull.
                let fixed = [CGPoint(x: original.maxX, y: original.maxY), CGPoint(x: original.minX, y: original.maxY),
                             CGPoint(x: original.minX, y: original.minY), CGPoint(x: original.maxX, y: original.minY)][corner]
                let aspect = original.width / max(original.height, 1)
                let w = max(40, max(abs(q.x - fixed.x), abs(q.y - fixed.y) * aspect))
                let h = w / aspect
                cameraDraft = CGRect(x: q.x < fixed.x ? fixed.x - w : fixed.x, y: q.y < fixed.y ? fixed.y - h : fixed.y, width: w, height: h)
            } else {
                cameraDraft = original.offsetBy(dx: q.x - start.x, dy: q.y - start.y)
            }
            needsDisplay = true
            return
        }
        if case .erasing? = gesture { eraseStep(at: point(event)); return }
        if case .tool(let t, _, _)? = gesture { t.behavior.drag(self, to: point(event), event: event); return }
        if !dragging {
            let raw = convert(event.locationInWindow, from: nil)
            if hypot(raw.x - pressPoint.x, raw.y - pressPoint.y) < Self.dragThreshold {
                switch gesture {
                case .moving?, .marquee?, .redacting?, .resizing?, .adjusting?, .rotating?, .rotatingGroup?, .endpoint?, .bending?, .editingPoint?: return
                default: break
                }
            }
            dragging = true
        }
        if case .guide(let vertical, let index)? = gesture {
            let q = point(event)
            var pos = vertical ? q.x : q.y
            if let g = gridSize, !event.modifierFlags.contains(.command) { pos = Snap.grid(pos, size: g) }
            var next = model
            setGuide(&next, vertical: vertical, index: index, to: pos)
            model = next
            return
        }
        guard let g = gesture, var next = baseline else { return }
        let p = snapped(point(event), event)
        var d = CGPoint(x: p.x - dragStart.x, y: p.y - dragStart.y)
        if case .moving = g {
            // Moving snaps the whole selection's bounds (objects first, then grid); ⌘ bypasses.
            d = CGPoint(x: point(event).x - dragStart.x, y: point(event).y - dragStart.y)
            guides = []; spacingGuides = []
            let layersOK = Set(next.layers.filter { $0.visible && !$0.locked }.map(\.id))
            let moving = next.elements.filter { selection.contains($0.id) && $0.kind != .connector }.map(\.rotatedBounds)
                .reduce(CGRect.null) { $0.union($1) }
            if !moving.isNull, !event.modifierFlags.contains(.command) {
                let others = next.elements.filter { !selection.contains($0.id) && $0.kind != .connector && layersOK.contains($0.layerID) }.map(\.rotatedBounds)
                let r = Snap.move(moving.offsetBy(dx: d.x, dy: d.y), others: snapToObjects ? others : [],
                                  threshold: 6 / zoom, gridSize: gridSize,
                                  guidesX: showRulers ? model.guidesX ?? [] : [], guidesY: showRulers ? model.guidesY ?? [] : [])
                d.x += r.dx; d.y += r.dy
                guides = r.guides
                spacingGuides = r.spacing
            }
        }

        switch g {
        case .creating(var e):
            e.frame = CGRect(x: min(dragStart.x, p.x), y: min(dragStart.y, p.y), width: abs(d.x), height: abs(d.y))
            gesture = .creating(e)
            next.elements.append(e)
        case .moving:
            for i in next.elements.indices where selection.contains(next.elements[i].id) {
                if var c = next.elements[i].connector {
                    // Bound ends follow their shapes; free ends and bends move with the drag.
                    c.translateFree(dx: d.x, dy: d.y)
                    next.elements[i].connector = c
                } else {
                    next.elements[i].x += d.x; next.elements[i].y += d.y
                }
            }
        case .connecting(let id), .endpoint(let id, _):
            if let i = next.elements.firstIndex(where: { $0.id == id }) {
                let ep = endpoint(at: p, in: next)
                if case .endpoint(_, let isStart) = g, isStart { next.elements[i].connector?.start = ep }
                else { next.elements[i].connector?.end = ep }
            } else if let i = model.elements.firstIndex(where: { $0.id == id }) {
                // Newly created connector isn't in the baseline yet.
                var e = model.elements[i]
                e.connector?.end = endpoint(at: p, in: next)
                next.elements.append(e)
            }
            hoverShapeID = shape(at: p, in: next)?.id
        case .bending(let id, let handle):
            if let i = next.elements.firstIndex(where: { $0.id == id }) {
                let bent = Connector.bend(next.elements[i], in: next, handle: handle, to: p)
                next.elements[i].connector?.waypoints = bent
            }
        case .resizing(let id, let h, let original):
            if let i = next.elements.firstIndex(where: { $0.id == id }) {
                if let grid = gridSize, !event.modifierFlags.contains(.command) {
                    // Snap only the edges this handle moves.
                    if h.hx < 0 { d.x = Snap.grid(original.minX + d.x, size: grid) - original.minX }
                    if h.hx > 0 { d.x = Snap.grid(original.maxX + d.x, size: grid) - original.maxX }
                    if h.hy < 0 { d.y = Snap.grid(original.minY + d.y, size: grid) - original.minY }
                    if h.hy > 0 { d.y = Snap.grid(original.maxY + d.y, size: grid) - original.maxY }
                }
                let angle = next.elements[i].angle
                if angle != 0 { d = Element.rotate(d, about: .zero, by: -angle) } // drag in the shape's own axes
                var f = h.resized(original, by: d)
                f.size.width = max(f.width, 4); f.size.height = max(f.height, 4)
                guides = []; spacingGuides = []
                if angle == 0, snapToObjects, !event.modifierFlags.contains(.command) {
                    let ok = Set(next.layers.filter { $0.visible && !$0.locked }.map(\.id))
                    let others = next.elements.filter { $0.id != id && $0.kind != .connector && ok.contains($0.layerID) }.map(\.rotatedBounds)
                    let r = Snap.resize(f, hx: h.hx, hy: h.hy, others: others, threshold: 6 / zoom,
                                        guidesX: showRulers ? model.guidesX ?? [] : [], guidesY: showRulers ? model.guidesY ?? [] : [])
                    if h.hx < 0 { f.origin.x += r.dx; f.size.width -= r.dx }
                    if h.hx > 0 { f.size.width += r.dx }
                    if h.hy < 0 { f.origin.y += r.dy; f.size.height -= r.dy }
                    if h.hy > 0 { f.size.height += r.dy }
                    f.size.width = max(f.width, 4); f.size.height = max(f.height, 4)
                    guides = r.guides
                }
                if angle != 0 {
                    // Keep the opposite corner fixed on the canvas.
                    f = Element.reanchored(f, original: original, angle: angle,
                                           fx: h.hx < 0 ? 1 : h.hx > 0 ? 0 : 0.5, fy: h.hy < 0 ? 1 : h.hy > 0 ? 0 : 0.5)
                }
                next.elements[i].frame = f
                // An extension shape reflows at its new size as it is dragged; a failure waits for the commit.
                _ = ExtensionHost.shared.regenerate(&next.elements[i])
            }
        case .adjusting(let id, let handleID):
            if let i = next.elements.firstIndex(where: { $0.id == id }), let ref = next.elements[i].extension,
               let rt = ExtensionHost.shared.runtime(for: ref.id) {
                let e = next.elements[i]
                let local = e.unrotated(point(event))
                do {
                    let params = try rt.handleDrag(shape: ref.shape, handle: handleID, params: ref.params,
                                                   width: e.width, height: e.height,
                                                   to: CGPoint(x: local.x - e.frame.minX, y: local.y - e.frame.minY))
                    next.elements[i].extension?.params = params
                    adjustError = ExtensionHost.shared.regenerate(&next.elements[i])
                } catch {
                    adjustError = "\(rt.manifest.name): \(ExtensionHost.message(error))"
                }
            }
        case .panning, .erasing, .guide, .camera, .tool:
            return
        case .rotating(let id):
            if let i = next.elements.firstIndex(where: { $0.id == id }) {
                let f = next.elements[i].frame
                let q = point(event)
                var a = atan2(q.y - f.midY, q.x - f.midX) + .pi / 2
                // Snap to 15° steps: always with Shift, otherwise when within 3° of one.
                let step = Double.pi / 12
                let near = (a / step).rounded() * step
                if event.modifierFlags.contains(.shift) || abs(a - near) < .pi / 60 { a = near }
                a = a.truncatingRemainder(dividingBy: 2 * .pi)
                next.elements[i].rotation = abs(a) < 1e-9 ? nil : a
            }
        case .rotatingGroup(let center, let start):
            let q = point(event)
            var delta = atan2(q.y - center.y, q.x - center.x) - start
            let step = Double.pi / 12
            let near = (delta / step).rounded() * step
            if event.modifierFlags.contains(.shift) || abs(delta - near) < .pi / 60 { delta = near }
            next.rotate(selection, by: delta, about: center)
        case .editingPoint(let id, let index):
            if let i = next.elements.firstIndex(where: { $0.id == id }) {
                next.elements[i].moveStrokeControlPoint(index, to: point(event))
            }
        case .drawing(let id):
            let p = point(event) // freehand never grid-snaps
            if let last = strokePoints.last, hypot(p.x - last.x, p.y - last.y) < 1 / zoom { return }
            strokePoints.append(p)
            let xs = strokePoints.map(\.x), ys = strokePoints.map(\.y)
            let frame = CGRect(x: xs.min()!, y: ys.min()!, width: max(xs.max()! - xs.min()!, 1), height: max(ys.max()! - ys.min()!, 1))
            if let i = model.elements.firstIndex(where: { $0.id == id }) {
                var e = model.elements[i]
                e.frame = frame
                e.points = strokePoints.map { StrokePoint(x: ($0.x - frame.minX) / frame.width, y: ($0.y - frame.minY) / frame.height) }
                next.elements.append(e)
            }
        case .redacting:
            marqueeRect = CGRect(x: min(dragStart.x, p.x), y: min(dragStart.y, p.y), width: abs(d.x), height: abs(d.y))
            needsDisplay = true
            return
        case .marquee:
            let r = CGRect(x: min(dragStart.x, p.x), y: min(dragStart.y, p.y), width: abs(d.x), height: abs(d.y))
            marqueeRect = r
            selection = next.expandingGroups(Set(spatial.elements(intersecting: r, in: model)))
            needsDisplay = true
            return
        }
        model = next
        onPreview?(next)
    }

    override func mouseUp(with event: NSEvent) {
        if canvasMode == .design {
            if case .panning? = gesture {
                gesture = nil
                if spaceDown { window?.invalidateCursorRects(for: self) }
                return
            }
            handleDesignMouseUp(event)
            return
        }
        if playhead != nil, gesture == nil { return }
        if case .camera(_, let original, _)? = gesture {
            if let draft = cameraDraft, draft != original { onCameraEdit?(draft) }
            gesture = nil; cameraDraft = nil; needsDisplay = true
            return
        }
        defer {
            gesture = nil; baseline = nil; marqueeRect = nil; hoverShapeID = nil; selectHoverID = nil; pressedLink = nil; guides = []; spacingGuides = []; strokePoints = []; needsDisplay = true
            if spaceDown { window?.invalidateCursorRects(for: self) }
        }
        guard let base = baseline, let g = gesture else { return }
        if let problem = adjustError { ExtensionHost.report(problem); adjustError = nil }
        switch g {
        case .tool(let t, _, _):
            let behavior = t.behavior
            if behavior.tool == t { behavior.release(self, at: point(event), event: event) }
            else { model = base; onPreview?(base) } // its extension went away mid-drag
        case .creating(let e):
            if e.kind == .note { // a click places a default-size note; either way, start typing in it
                if let i = model.elements.firstIndex(where: { $0.id == e.id }),
                   model.elements[i].width < 3 && model.elements[i].height < 3 {
                    model.elements[i].frame.size = DiagramOps.defaultSize(for: .note, text: "")
                }
                onPreview?(model)
                beginEditing(e.id, isNew: true)
                returnToSelectIfWanted()
                return
            }
            if e.width < 3 && e.height < 3 { // accidental click
                model = base; selection = []; onPreview?(base); return
            }
            commit(base, "Add Shape")
            returnToSelectIfWanted()
        case .connecting(let id):
            if let e = model.elements.first(where: { $0.id == id }), let c = e.connector,
               c.start.elementID == nil, c.end.elementID == nil,
               hypot(c.end.x - c.start.x, c.end.y - c.start.y) < 6 { // accidental click
                model = base; selection = []; onPreview?(base); return
            }
            commit(base, "Add Connector")
            returnToSelectIfWanted()
        case .drawing(let id):
            if strokePoints.count < 2 { model = base; selection = []; onPreview?(base); return }
            if let i = model.elements.firstIndex(where: { $0.id == id }) { model.elements[i].fitStroke() }
            commit(base, "Draw")
        case .guide(let vertical, let index):
            // Dropping a guide back on its ruler removes it.
            let raw = convert(event.locationInWindow, from: nil)
            if vertical ? raw.x < rulerSize : raw.y < rulerSize {
                var next = model
                if vertical { if next.guidesX?.indices.contains(index) == true { next.guidesX?.remove(at: index) } }
                else if next.guidesY?.indices.contains(index) == true { next.guidesY?.remove(at: index) }
                if next.guidesX?.isEmpty == true { next.guidesX = nil }
                if next.guidesY?.isEmpty == true { next.guidesY = nil }
                model = next
            }
            if model != base {
                let before = (base.guidesX?.count ?? 0) + (base.guidesY?.count ?? 0)
                let after = (model.guidesX?.count ?? 0) + (model.guidesY?.count ?? 0)
                commit(base, after > before ? "Add Guide" : after < before ? "Remove Guide" : "Move Guide")
            }
        case .erasing where model != base: commit(base, "Erase")
        case .redacting: if let r = marqueeRect { redact(r) }
        case .editingPoint where model != base: commit(base, "Edit Stroke")
        case .rotating where model != base: commit(base, "Rotate")
        case .rotatingGroup where model != base: commit(base, "Rotate")
        case .endpoint where model != base: commit(base, "Move Connector End")
        case .bending where model != base: commit(base, "Bend Connector")
        case .marquee where !dragging:
            // A click that just missed a shape still picks it, if it is within a few screen points.
            if let hit = spatial.element(at: point(event), in: model, skipping: hiddenInEditor, tolerance: 8 / zoom) {
                let hitSet = model.expandingGroups([hit.id])
                selection = event.modifierFlags.contains(.shift) ? selection.symmetricDifference(hitSet) : hitSet
            }
        case .moving where model != base: commit(base, "Move")
        case .moving: if let target = pressedLink { follow(target) } // ⌘-click on a linked shape
        case .resizing where model != base: commit(base, "Resize")
        case .adjusting where model != base: commit(base, "Adjust Shape")
        default: break
        }
    }

    /// One eraser dab. Applied to the live model so a sweep accumulates; undo sees the whole sweep as one step.
    func eraseStep(at p: CGPoint) {
        var next = model
        guard next.erase(at: p, radius: eraserRadius) else { return }
        selection = selection.filter { id in next.elements.contains { $0.id == id } }
        model = next
        onPreview?(next)
    }

    /// With the preference on, a finished shape, arrow, text or note hands back to the Select tool, as in
    /// Excalidraw, so it can be moved straight away. The pencil and eraser keep going.
    func returnToSelectIfWanted() {
        if tool != .select, Pref.bool(Pref.returnToSelect, default: true) { switchTool(.select) }
    }

    private func switchTool(_ t: Tool) {
        if t != .select { linkSources = nil }
        tool = t
        onToolChange?(t)
        if t != .select, t != .connector { hoverShapeID = nil }
    }

    override func keyDown(with event: NSEvent) {
        let plain = event.modifierFlags.intersection([.command, .control, .option]).isEmpty
        if playhead != nil, event.keyCode == 53 { onExitPreview?(); return }
        if playhead != nil, !(event.keyCode == 49 && plain) { return super.keyDown(with: event) } // previewing: only space-panning
        if event.keyCode == 49, plain { // space: hold to pan
            if !event.isARepeat { spaceDown = true }
            return
        }
        if canvasMode == .design {
            let mods = event.modifierFlags.intersection([.command, .control, .option, .shift])
            if event.keyCode == 53 { // Esc: dismiss popover or disarm comment/lasso
                if designCommentArmed { onToggleDesignCommentArmed?() }
                if designLassoArmed { onToggleDesignLassoArmed?() }
                onDismissDesignThread?()
                return
            }
            if event.keyCode == 18, mods == [.shift] { return zoomToFit(nil) }
            if plain, event.charactersIgnoringModifiers?.lowercased() == "c" {
                onToggleDesignCommentArmed?()
                return
            }
            if plain, event.charactersIgnoringModifiers?.lowercased() == "l" {
                onToggleDesignLassoArmed?()
                return
            }
            return super.keyDown(with: event)
        }
        if flowDraft != nil, !event.modifierFlags.contains(.command) { finishFlowchart() } // ⌘ let go unseen
        if event.keyCode == 53, flowDraft != nil { cancelFlowchart(); return } // escape drops the nodes being grown
        let mods = event.modifierFlags.intersection([.command, .control, .option, .shift])
        let arrow = Self.flowDirection(event.keyCode)
        if nudgeBase != nil, arrow == nil || !(mods.isEmpty || mods == [.shift]) { finishNudge() }
        if let direction = arrow {
            if mods.isEmpty || mods == [.shift], !selection.isEmpty { return nudge(direction, by: mods.isEmpty ? 1 : 10) }
            if mods == [.command] { // a held arrow repeats; only presses add nodes
                if !event.isARepeat { growFlowchart(direction) }
                return
            }
            if mods == [.option] { return walkFlowchart(direction) }
        }
        if event.keyCode == 48, mods.isEmpty, cycleNodeKinds() { return } // tab: rectangle, diamond, ellipse
        if event.keyCode == 18, mods == [.shift], Pref.bool(Pref.singleKeyShortcuts, default: true) { return zoomToFit(nil) } // ⇧1
        if event.keyCode == 53, linkSources != nil { linkSources = nil; return } // escape cancels Link to Element…
        if event.keyCode == 53 { // escape: back to the arrow; a second press clears the selection
            if tool != .select { switchTool(.select) } else { selection = [] }
            return
        }
        if plain, Pref.bool(Pref.singleKeyShortcuts, default: true),
           let ch = event.charactersIgnoringModifiers?.lowercased().first,
           let t = Tool.all.first(where: { $0.shortcut == ch }) {
            switchTool(t)
            return
        }
        if event.keyCode == 51 || event.keyCode == 117, !selection.isEmpty { // delete / forward delete
            deleteSelection()
        } else if event.keyCode == 36, let id = singleSelectionID { // return edits text
            beginEditing(id)
        } else {
            super.keyDown(with: event)
        }
    }

    override func flagsChanged(with event: NSEvent) {
        if flowDraft != nil, !event.modifierFlags.contains(.command) { finishFlowchart() }
        super.flagsChanged(with: event)
    }

    // MARK: Nudging

    /// The page before the arrow keys started moving the selection; the moves so far become one undo step when
    /// the key comes up.
    private var nudgeBase: DottieDocument?

    /// An arrow key moves the selected shapes on unlocked layers a point that way (⇧: ten). Bound connector
    /// ends follow their shapes; free ends of selected connectors move with them.
    private func nudge(_ direction: Flowchart.Direction, by step: Double) {
        let d = switch direction {
        case .left: CGPoint(x: -step, y: 0)
        case .right: CGPoint(x: step, y: 0)
        case .up: CGPoint(x: 0, y: -step)
        case .down: CGPoint(x: 0, y: step)
        }
        let editable = Set(model.layers.filter { !$0.locked }.map(\.id))
        var next = model
        var moved = false
        for i in next.elements.indices where selection.contains(next.elements[i].id) && editable.contains(next.elements[i].layerID) {
            if var c = next.elements[i].connector {
                c.translateFree(dx: d.x, dy: d.y)
                next.elements[i].connector = c
            } else {
                next.elements[i].x += d.x; next.elements[i].y += d.y
            }
            moved = true
        }
        guard moved else { return }
        if nudgeBase == nil { nudgeBase = model }
        model = next
        onPreview?(next)
    }

    private func finishNudge() {
        guard let base = nudgeBase else { return }
        nudgeBase = nil
        if model != base { commit(base, "Nudge") }
    }

    // MARK: Flowcharts from the keyboard

    /// Nodes being grown with ⌘-arrow, shown until ⌘ is let go: the page before, the shape they grow from, which
    /// way, and the row so far (each press the same way adds one more to it).
    private var flowDraft: (base: DottieDocument, source: UUID, direction: Flowchart.Direction, crossStart: Double,
                            nodes: [UUID])?
    private var flowNavigator = Flowchart.Navigator()

    private static func flowDirection(_ keyCode: UInt16) -> Flowchart.Direction? {
        switch keyCode {
        case 123: .left
        case 124: .right
        case 125: .down
        case 126: .up
        default: nil
        }
    }

    /// ⌘-arrow on a rectangle, ellipse or diamond: shows a copy of it joined to it in that direction, or one more
    /// beside those already shown. Another direction starts the row over that way.
    private func growFlowchart(_ direction: Flowchart.Direction) {
        let base: DottieDocument, source: UUID
        if let d = flowDraft {
            (base, source) = (d.base, d.source)
        } else {
            guard poseTime == nil, let id = singleSelectionID, let e = model.elementIndex[id], Flowchart.isNode(e.kind)
            else { return NSSound.beep() }
            (base, source) = (model, id)
        }
        let row = flowDraft.flatMap { $0.direction == direction ? $0 : nil }
        var next = base
        guard let (nodes, start) = try? Flowchart.addNodes(&next, from: source, direction: direction,
                                                           count: (row?.nodes.count ?? 0) + 1, crossStart: row?.crossStart)
        else { return NSSound.beep() }
        flowDraft = (base, source, direction, start, nodes)
        model = next
        onPreview?(next)
    }

    /// Keeps the nodes being grown as one undo step and selects the last, ready for Return to name it.
    private func finishFlowchart() {
        guard let d = flowDraft else { return }
        flowDraft = nil
        guard let last = d.nodes.last, model.elementIndex[last] != nil else { return } // the page changed under it
        selection = [last]
        commit(d.base, Self.flowActionName(d.nodes))
    }

    private static func flowActionName(_ nodes: [UUID]) -> String { nodes.count == 1 ? "Add Node" : "Add Nodes" }

    private func cancelFlowchart() {
        guard let d = flowDraft else { return }
        flowDraft = nil
        model = d.base
        onPreview?(d.base)
    }

    /// ⌥-arrow: selects the node joined to the selected one in that direction, bringing it into view.
    private func walkFlowchart(_ direction: Flowchart.Direction) {
        guard let id = singleSelectionID, let next = flowNavigator.step(from: id, toward: direction, in: model)
        else { return NSSound.beep() }
        selection = [next]
        if let f = model.elementIndex[next]?.frame, !visibleModelRect.contains(f) {
            let a = canvasArea
            show(Viewport(pan: CGPoint(x: a.midX - f.midX * zoom, y: a.midY - f.midY * zoom), zoom: zoom), animated: true)
        }
    }

    /// Tab: turns the selected rectangles, diamonds and ellipses into the next kind along. False when the
    /// selection has none, so Tab does what it otherwise would.
    private func cycleNodeKinds() -> Bool {
        guard poseTime == nil, !selection.isEmpty else { return false }
        var next = model
        var changed = false
        for i in next.elements.indices where selection.contains(next.elements[i].id) {
            guard let kind = Flowchart.nextKind(after: next.elements[i].kind) else { continue }
            next.elements[i].kind = kind
            changed = true
        }
        guard changed else { return false }
        onCommit?(next, "Change Shape")
        return true
    }

    /// The part of the drawing the view shows, in model coordinates.
    private var visibleModelRect: CGRect {
        let a = canvasArea
        return CGRect(x: (a.minX - pan.x) / zoom, y: (a.minY - pan.y) / zoom, width: a.width / zoom, height: a.height / zoom)
    }

    /// Zooms and pans so the whole page fits the view (⇧1), at no more than 100%.
    @objc func zoomToFit(_ sender: Any?) {
        guard !model.elements.isEmpty else { return zoomActualSize(sender) }
        let b = Exporter.bounds(of: model, padding: 0)
        let area = canvasArea, margin: CGFloat = 40
        let fit = min((area.width - 2 * margin) / max(b.width, 1), (area.height - 2 * margin) / max(b.height, 1))
        let z = min(max(min(fit, 1), zoomRange.lowerBound), zoomRange.upperBound)
        show(Viewport(pan: CGPoint(x: area.midX - b.midX * z, y: area.midY - b.midY * z), zoom: z), animated: true)
    }

    // MARK: Markup

    /// What the highlighter draws with: a wide, translucent yellow stroke. Selected afterwards, its color, width
    /// and opacity change in the inspector like any stroke's.
    static let highlighterStyle: Style = {
        var st = Style()
        st.stroke = RGBA(r: 1, g: 0.86, b: 0.1)
        st.strokeWidth = 18
        st.opacity = 0.4
        return st
    }()

    /// Pixelates the part of each picture under `rect` on the visible, unlocked layers, as one undo step.
    private func redact(_ rect: CGRect) {
        var next = model
        let layers = Set(model.layers.filter { !$0.locked && $0.visible }.map(\.id))
        guard !Redaction.pixelate(&next, in: rect, layers: layers).isEmpty else { return NSSound.beep() }
        onCommit?(next, "Redact")
    }

    /// Resets the document to the pre-gesture baseline, then commits so undo lands there.
    func commit(_ base: DottieDocument, _ name: String) {
        let final = model
        onPreview?(base)
        onCommit?(final, name)
    }

    // MARK: In-place text editing

    func beginEditing(_ id: UUID, isNew: Bool = false) {
        guard let e = model.elements.first(where: { $0.id == id }), e.kind != .image else { return } // pictures have no label
        endEditing()
        let field = NSTextField(frame: viewFrame(editFrame(for: e)))
        field.stringValue = e.text ?? ""
        field.isBordered = false
        field.focusRingType = .none
        field.alignment = e.kind == .text || e.kind == .note ? .left : .center
        field.usesSingleLineMode = false
        field.cell?.wraps = true
        field.cell?.isScrollable = false
        field.lineBreakMode = .byWordWrapping
        field.backgroundColor = canvasBackground
        field.drawsBackground = e.kind == .connector
        field.delegate = self
        addSubview(field)
        editor = field
        editingID = id
        editBase = isNew ? baseline : nil
        layoutEditor()
        window?.makeFirstResponder(field)
        (field.currentEditor() as? NSTextView)?.insertionPointColor = field.textColor
        needsDisplay = true
    }

    /// `deferCommit` is for a page switch, which happens during a SwiftUI update that must not change the document.
    private func endEditing(deferCommit: Bool = false) {
        guard let field = editor, let id = editingID else { return }
        let text = field.stringValue
        field.removeFromSuperview()
        editor = nil; editingID = nil
        needsDisplay = true
        guard let i = model.elements.firstIndex(where: { $0.id == id }) else { return }
        var next = model
        let kind = next.elements[i].kind
        // Empty text boxes disappear, and so does a note left empty as it was placed (one emptied later stays).
        if text.isEmpty && (kind == .text || (kind == .note && editBase != nil)) {
            next.elements.remove(at: i)
            selection = []
        } else {
            next.elements[i].text = text
            if next.elements[i].kind == .text {
                // Grow the box to fit the text.
                let w = (text as NSString).size(withAttributes: [.font: Fonts.font(next.elements[i].style.font, size: next.elements[i].style.fontSize) as NSFont]).width + 12
                next.elements[i].width = max(next.elements[i].width, ceil(w))
            }
        }
        let base = editBase
        editBase = nil
        let name = base != nil && kind == .note ? "Add Note" : "Edit Text"
        if deferCommit {
            DispatchQueue.main.async { [weak self] in self?.commitEdit(next, base: base, name: name) }
        } else {
            commitEdit(next, base: base, name: name)
        }
        window?.makeFirstResponder(self)
    }

    private func commitEdit(_ next: DottieDocument, base: DottieDocument?, name: String) {
        if let base { onPreview?(base) }
        if next == base { return } // a new box or note left empty: nothing to undo
        onCommit?(next, name)
    }

    func controlTextDidEndEditing(_ obj: Notification) { endEditing() }

    /// Tab and Shift-Tab in a note: indent or outdent the caret's line by two spaces, which nests a list item.
    private func indentLine(in textView: NSTextView, out: Bool) {
        let text = textView.string as NSString
        let sel = textView.selectedRange()
        let start = text.lineRange(for: NSRange(location: sel.location, length: 0)).location
        let change: NSRange, replacement: String
        if out {
            var n = 0
            while n < 2, start + n < text.length, text.character(at: start + n) == 32 { n += 1 }
            guard n > 0 else { return }
            change = NSRange(location: start, length: n); replacement = ""
        } else {
            change = NSRange(location: start, length: 0); replacement = "  "
        }
        guard textView.shouldChangeText(in: change, replacementString: replacement) else { return }
        textView.replaceCharacters(in: change, with: replacement)
        textView.didChangeText()
        let delta = replacement.count - change.length
        textView.setSelectedRange(NSRange(location: max(start, sel.location + delta), length: sel.length))
    }

    /// Escape inside the text editor finishes editing and returns to the arrow. In a note, Return starts a
    /// new line, since Markdown needs them, and Shift- or Command-Return finishes like Escape.
    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        if let id = editingID, model.elements.first(where: { $0.id == id })?.kind == .note {
            // Shift-Return arrives as insertNewline and Command-Return as noop, so ask the key event.
            let finishing = NSApp.currentEvent.map {
                $0.type == .keyDown && [36, 76].contains($0.keyCode) && !$0.modifierFlags.isDisjoint(with: [.shift, .command])
            } ?? false
            if !finishing, selector == #selector(NSResponder.insertNewline(_:)) {
                textView.insertNewlineIgnoringFieldEditor(nil)
                return true
            }
            if selector == #selector(NSResponder.insertTab(_:)) || selector == #selector(NSResponder.insertBacktab(_:)) {
                indentLine(in: textView, out: selector == #selector(NSResponder.insertBacktab(_:)))
                return true
            }
            guard finishing || selector == #selector(NSResponder.cancelOperation(_:)) else { return false }
        } else if selector != #selector(NSResponder.cancelOperation(_:)) {
            return false
        }
        endEditing()
        switchTool(.select)
        return true
    }
}

/// A hairline in the accent color: the pointer's mark on a ruler. Clicks go through it to the canvas.
final class RulerMark: NSView {
    override func draw(_ dirtyRect: NSRect) { NSColor.controlAccentColor.setFill(); bounds.fill() }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

#if DEBUG
/// The canvas SwiftUI last updated for each document, for the debug driver. Searching a window's views for one could
/// find a canvas SwiftUI had replaced (after a resize, say), whose edits reach no document.
@MainActor
enum LiveCanvases {
    private struct Weak { weak var view: CanvasNSView? }
    private static var views: [ObjectIdentifier: Weak] = [:]

    static func register(_ canvas: CanvasNSView, for document: DrawingDocument) {
        views[ObjectIdentifier(document)] = Weak(view: canvas)
    }

    static func canvas(for document: DrawingDocument) -> CanvasNSView? { views[ObjectIdentifier(document)]?.view }
}
#endif

struct FlashRequest: Equatable {
    let id = UUID()
    let elements: Set<UUID>
}

struct CanvasView: NSViewRepresentable {
    @ObservedObject var document: DrawingDocument
    @Binding var tool: Tool
    @Binding var selection: Set<UUID>
    var style: Style
    var routing: Routing
    var activeLayerID: UUID?
    @Binding var placeRequest: PlaceRequest?
    var showRulers = false
    var showGrid = true
    var gridStyle: CanvasGridStyle = .dots
    var paperGrain = false
    @Binding var jumpRequest: JumpRequest?
    @Binding var zoomRequest: ZoomRequest?
    var flashRequest: FlashRequest? = nil
    var onZoomChange: (CGFloat) -> Void = { _ in }
    var onViewportChange: (CGPoint, CGFloat) -> Void = { _, _ in }
    var onInteractionChange: (Bool) -> Void = { _ in }
    var canvasMode: CanvasMode = .edit
    var designCommentArmed: Bool = false
    var designLassoArmed: Bool = false
    var designThreads: [DesignThread] = []
    var activeDesignThreadID: UUID? = nil
    var onOpenDesignThread: (UUID) -> Void = { _ in }
    var onStartDesignComment: (DesignThread.Anchor, CGPoint) -> Void = { _, _ in }
    var onDismissDesignThread: () -> Void = {}
    var onDesignDrillIn: (UUID, UUID) -> Void = { _, _ in }
    var onToggleDesignCommentArmed: () -> Void = {}
    var onToggleDesignLassoArmed: () -> Void = {}
    var onDesignMenuAction: (DesignMenuAction) -> Void = { _ in }
    /// Where the drawing is saved, for links to other drawings.
    var fileURL: URL?
    var playhead: Double?
    /// Seconds into the animation to pose, while paused on the timeline; nil edits the page itself.
    var pose: Double?
    var onExitPreview: () -> Void = {}
    /// The window's commands for a selection, for the context menu.
    var editorActions: ((Set<UUID>) -> EditorActions)?
    @Environment(\.undoManager) private var undoManager
    @AppStorage("onionSkin") private var onionSkin = false

    func makeNSView(context: Context) -> CanvasNSView {
        let v = CanvasNSView()
        // Since macOS 14 views don't clip by default, and draw(_:) fills its whole dirty rect: unclipped, the canvas
        // paints over the bars stacked above it (the context bar, the symbol bar).
        v.clipsToBounds = true
        v.onToolChange = { t in DispatchQueue.main.async { tool = t } }
        v.onSelectionChange = { sel in DispatchQueue.main.async { selection = sel } }
        v.onZoomChange = { z in DispatchQueue.main.async { onZoomChange(z) } }
        v.onViewportChange = { p, z in DispatchQueue.main.async { onViewportChange(p, z) } }
        v.onInteractionChange = { active in DispatchQueue.main.async { onInteractionChange(active) } }
        v.onShowPage = { [document, weak v] page in
            guard document.file.index(of: page) != nil else { return }
            document.currentPageID = page
            v?.model = document.model
        }
        v.onEditSymbol = { [document] id in DispatchQueue.main.async { document.editSymbol(of: id) } }
        v.findPage = { [document] id in document.linkTargetPages[id] }
        v.elementExists = { [document] id in document.file.pageIndex(containing: id) != nil }
        return v
    }

    func updateNSView(_ v: CanvasNSView, context: Context) {
        #if DEBUG
        LiveCanvases.register(v, for: document)
        #endif
        if let t = pose {
            // Posing: the canvas edits the frame at `t`; only the finished edit reaches the page, as keys.
            v.onPreview = { _ in }
            v.onCommit = { [document, undoManager] new, name in
                document.commit(document.model.applyingPose(new, at: t), actionName: name, undoManager: undoManager)
            }
        } else {
            v.onPreview = { [document] in document.preview($0) }
            v.onCommit = { [document, undoManager] new, name in document.commit(new, actionName: name, undoManager: undoManager) }
        }
        v.onLinkOtherPage = { [document, undoManager] sources, page, target in
            var next = document.file
            guard let i = next.index(of: page),
                  (try? next.pages[i].setLink(sources, to: target, otherPages: next.pages)) != nil else { return false }
            document.commitFile(next, actionName: "Link", undoManager: undoManager)
            return true
        }
        v.linkBase = fileURL
        v.onOpenOutsideLink = { [fileURL] in OutsideLinks.open($0, from: fileURL) }
        v.outsideLinkBroken = { [fileURL] in OutsideLinks.isBroken($0, from: fileURL) }
        v.showsSymbol = document.editingSymbol != nil
        v.canvasMode = canvasMode
        v.designCommentArmed = designCommentArmed
        v.designLassoArmed = designLassoArmed
        v.designThreads = designThreads
        v.activeDesignThreadID = activeDesignThreadID
        v.onOpenDesignThread = onOpenDesignThread
        v.onStartDesignComment = onStartDesignComment
        v.onDismissDesignThread = onDismissDesignThread
        v.onDesignDrillIn = onDesignDrillIn
        v.onToggleDesignCommentArmed = onToggleDesignCommentArmed
        v.onToggleDesignLassoArmed = onToggleDesignLassoArmed
        v.onDesignMenuAction = onDesignMenuAction
        if let t = pose {
            if v.poseSource != document.model || v.poseTime != t {
                v.poseSource = document.model
                v.poseTime = t
                let frame = document.model.posed(at: t, state: .all)
                if v.model != frame { v.model = frame }
            }
        } else {
            if v.poseTime != nil { v.poseTime = nil; v.poseSource = nil }
            if v.model != document.model { v.model = document.model }
        }
        if let req = flashRequest, v.handledFlash != req.id {
            v.handledFlash = req.id
            v.flash(req.elements, duration: 1.1)
        }
        if v.fileRevision != document.revision { v.fileRevision = document.revision; v.linksElsewhereChanged() }
        v.tool = tool
        v.style = style
        v.routing = routing
        v.activeLayerID = activeLayerID
        v.showRulers = showRulers
        v.showGrid = showGrid
        v.gridStyle = gridStyle
        v.paperGrain = paperGrain
        v.onExitPreview = onExitPreview
        v.editorActions = editorActions
        v.onCameraEdit = pose.map { t in
            { [document, undoManager] view in
                var next = document.model
                guard var tl = next.timeline else { return }
                // Keep the ease of a key already at this moment.
                let ease = tl.camera?.first { abs($0.t - t) < 1e-6 }?.ease
                tl.setCamera(CameraKey(t: t, rect: view, ease: ease))
                next.timeline = tl
                document.commit(next, actionName: "Move Camera", undoManager: undoManager)
            }
        }
        v.onionSkin = onionSkin
        if v.playhead != playhead { v.playhead = playhead }
        if v.selection != selection { v.selection = selection }
        if let req = placeRequest, v.handledPlace != req.id {
            v.handledPlace = req.id
            // Applying it changes the model and bindings, so do it after this update pass.
            DispatchQueue.main.async {
                v.place(req.source)
                if placeRequest == req { placeRequest = nil }
            }
        }
        if let req = jumpRequest, v.handledJump != req.id {
            v.handledJump = req.id
            DispatchQueue.main.async {
                v.jump(to: req.target)
                if jumpRequest == req { jumpRequest = nil }
            }
        }
        if let req = zoomRequest, v.handledZoom != req.id {
            v.handledZoom = req.id
            DispatchQueue.main.async {
                switch req.action {
                case .zoomIn: v.zoomIn(nil)
                case .zoomOut: v.zoomOut(nil)
                case .actualSize: v.zoomActualSize(nil)
                case .zoomToFit: v.zoomToFit(nil)
                case .set(let level): v.setZoom(level)
                case .centerOn(let pt): v.centerOn(pt)
                }
                if zoomRequest == req { zoomRequest = nil }
            }
        }
    }
}

/// A menu item that runs a closure, for menus built in code.
final class ClosureMenuItem: NSMenuItem {
    private let handler: () -> Void

    init(_ title: String, symbol: String? = nil, key: String = "", modifiers: NSEvent.ModifierFlags = .command,
         state: NSControl.StateValue = .off, _ handler: @escaping () -> Void) {
        self.handler = handler
        super.init(title: title, action: #selector(run(_:)), keyEquivalent: key)
        if !key.isEmpty { keyEquivalentModifierMask = modifiers }
        self.state = state
        symbolImage = symbol
        target = self
    }

    required init(coder: NSCoder) { fatalError("not used from a nib") }

    @objc private func run(_ sender: Any?) { handler() }
}

extension NSMenuItem {
    /// Sets a monochrome SF Symbol icon for the menu item.
    var symbolImage: String? {
        get { nil }
        set {
            image = newValue.flatMap { NSImage(systemSymbolName: $0, accessibilityDescription: nil) }
        }
    }

    /// An item opening a submenu that `fill` builds.
    static func submenu(_ title: String, symbol: String? = nil, _ fill: (NSMenu) -> Void) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.symbolImage = symbol
        let menu = NSMenu(title: title)
        fill(menu)
        item.submenu = menu
        return item
    }
}
