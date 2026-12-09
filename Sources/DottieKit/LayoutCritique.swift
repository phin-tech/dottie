import Foundation
import CoreGraphics
import CoreText
import ImageIO
import UniformTypeIdentifiers

/// Diagram-agnostic preflight critique, annotated visual highlight export, and deterministic auto-fix engine.
///
/// Separates deterministic geometry/contrast facts from editorial judgment: every finding reports exact pixel or
/// contrast measurements and whether a safe, minimal-displacement fix exists, so an author or agent can cherry-pick
/// fixes while keeping intentional overlaps or freeform compositions intact.
public enum LayoutCritique {
    public enum Profile: String, CaseIterable, Codable, Sendable {
        /// Diagram-agnostic defaults: catches universal geometry and contrast bugs without flowchart assumptions.
        case general
        /// Stricter gaps for connected nodes, connector crossings, and peer-node sizing consistency.
        case flowchart
        /// Emphasizes container hygiene, obstacle clearance, and page density / progressive disclosure.
        case architecture
    }

    public enum Severity: String, CaseIterable, Codable, Sendable, Comparable {
        case suggestion
        case warning
        case error

        private var rank: Int {
            switch self {
            case .suggestion: 0
            case .warning: 1
            case .error: 2
            }
        }
        public static func < (lhs: Severity, rhs: Severity) -> Bool { lhs.rank < rhs.rank }
    }

    public enum Kind: String, CaseIterable, Codable, Sendable {
        case textOverflow = "text_overflow"
        case shapeOverlap = "shape_overlap"
        case connectorThroughShape = "connector_through_shape"
        case labelOverlap = "label_overlap"
        case tightGap = "tight_gap"
        case nearAligned = "near_aligned"
        case unevenSpacing = "uneven_spacing"
        case connectorCrossing = "connector_crossing"
        case almostBound = "almost_bound"
        case unparentedInsideContainer = "unparented_inside_container"
        case lowContrast = "low_contrast"
        case inconsistentPeerSize = "inconsistent_peer_size"
        case pageDensity = "page_density"
    }

    public enum FixAction: String, CaseIterable, Codable, Sendable {
        case fitText = "fit_text"
        case deoverlap = "deoverlap"
        case increaseSpacing = "increase_spacing"
        case avoidObstacles = "avoid_obstacles"
        case enableHops = "enable_hops"
        case snapAlign = "snap_align"
        case rebind = "rebind"
        case reconcileContainers = "reconcile_containers"
        case fixContrast = "fix_contrast"

        /// Fixes that are generally safe to run without scrambling a manual layout.
        public static let defaultSafe: [FixAction] = [
            .reconcileContainers, .rebind, .fitText, .fixContrast, .snapAlign,
            .deoverlap, .increaseSpacing, .avoidObstacles, .enableHops,
        ]
    }

    public struct RectBox: Codable, Equatable, Sendable {
        public var x, y, width, height: Double
        public init(_ r: CGRect) {
            self.x = (r.minX * 10).rounded() / 10
            self.y = (r.minY * 10).rounded() / 10
            self.width = (r.width * 10).rounded() / 10
            self.height = (r.height * 10).rounded() / 10
        }
        public var cgRect: CGRect { CGRect(x: x, y: y, width: width, height: height) }
    }

    public struct Finding: Codable, Equatable, Sendable {
        public var id: String
        public var kind: Kind
        public var severity: Severity
        public var message: String
        public var elements: [UUID]
        public var region: RectBox
        public var measured: Double?
        public var recommended: Double?
        public var fix: FixAction?

        public init(id: String = "", kind: Kind, severity: Severity, message: String, elements: [UUID],
                    region: CGRect, measured: Double? = nil, recommended: Double? = nil, fix: FixAction? = nil) {
            self.id = id
            self.kind = kind
            self.severity = severity
            self.message = message
            self.elements = elements
            self.region = RectBox(region)
            self.measured = measured.map { ($0 * 100).rounded() / 100 }
            self.recommended = recommended.map { ($0 * 100).rounded() / 100 }
            self.fix = fix
        }
    }

    public struct Summary: Codable, Equatable, Sendable {
        public var errors: Int
        public var warnings: Int
        public var suggestions: Int
        public var fixable: Int
        public var elementCount: Int
        public var connectorCount: Int
    }

    public struct Report: Codable, Equatable, Sendable {
        public var profile: Profile
        public var summary: Summary
        public var findings: [Finding]
        public var stateWarnings: [String]
    }

    public struct FixResult: Codable, Equatable, Sendable {
        public var applied: [String]
        public var changedElements: [UUID]
        public var before: Summary
        public var after: Summary
        public var remaining: [Finding]
    }

    // MARK: - Analysis

    /// Analyzes `doc` for deterministic geometry, routing, typography, and contrast issues.
    public static func analyze(_ doc: DottieDocument, profile: Profile = .general, limit: Int = 60) -> Report {
        let visibleLayers = Set(doc.layers.filter(\.visible).map(\.id))
        let visible = doc.elements.filter { visibleLayers.contains($0.layerID) && ($0.style.opacity ?? 1) > 0.01 }
        let index = doc.elementIndex
        let containers = visible.filter(\.isContainer)
        let shapes = visible.filter {
            $0.kind != .connector && $0.kind != .freehand && !$0.isContainer
        }
        let connectors = visible.filter { $0.kind == .connector }

        // Track connected shape pairs (and any label on the edge between them).
        var connectedLabels: [Set<UUID>: CGSize] = [:]
        var connectedPairs: Set<Set<UUID>> = []
        for c in connectors {
            guard let a = c.connector?.start.elementID, let b = c.connector?.end.elementID, a != b else { continue }
            let pair: Set<UUID> = [a, b]
            connectedPairs.insert(pair)
            if let text = c.text, !text.isEmpty {
                let s = Renderer.labelSize(for: c)
                if let prev = connectedLabels[pair] {
                    if s.width * s.height > prev.width * prev.height { connectedLabels[pair] = s }
                } else {
                    connectedLabels[pair] = s
                }
            }
        }

        // Background frames: unfilled or very faint rectangles with no text and no connectors that visually enclose 2+ shapes.
        let boundIDs: Set<UUID> = Set(connectors.flatMap { [$0.connector?.start.elementID, $0.connector?.end.elementID].compactMap { $0 } })
        let backgroundFrameElements: [Element] = shapes.filter { s in
            guard s.kind == .rectangle, (s.text ?? "").isEmpty, !boundIDs.contains(s.id) else { return false }
            let enclosed = shapes.filter { $0.id != s.id && s.frame.contains($0.frame.insetBy(dx: 2, dy: 2)) }
            return enclosed.count >= 2
        }
        let backgroundFrames: Set<UUID> = Set(backgroundFrameElements.map(\.id))
        var enclosingFrame: [UUID: UUID] = [:]
        for s in shapes where !backgroundFrames.contains(s.id) {
            let center = CGPoint(x: s.frame.midX, y: s.frame.midY)
            if let bg = backgroundFrameElements
                .filter({ $0.frame.contains(center) })
                .min(by: { $0.frame.width * $0.frame.height < $1.frame.width * $1.frame.height }) {
                enclosingFrame[s.id] = bg.id
            }
        }

        var raw: [Finding] = []

        // 1. Text overflow
        for s in shapes {
            if let f = checkTextOverflow(s) { raw.append(f) }
        }

        // 2. Color contrast
        let pageBg = doc.resolvedTheme?.background ?? RGBA(r: 1, g: 1, b: 1)
        let ink = doc.resolvedTheme?.ink ?? .black
        for e in visible where !(e.text ?? "").isEmpty && e.kind != .note {
            if let f = checkContrast(e, doc: doc, index: index, pageBg: pageBg, ink: ink) { raw.append(f) }
        }

        // 3. Unparented shapes inside containers
        for s in shapes where !backgroundFrames.contains(s.id) {
            let center = CGPoint(x: s.frame.midX, y: s.frame.midY)
            // Find the innermost container enclosing this shape's center.
            let enclosing = containers
                .filter { $0.id != s.id && $0.frame.contains(center) }
                .min { $0.frame.width * $0.frame.height < $1.frame.width * $1.frame.height }
            if let box = enclosing, s.containerID != box.id, !doc.descendants(of: s.id).contains(box.id) {
                raw.append(Finding(
                    kind: .unparentedInsideContainer,
                    severity: profile == .architecture ? .warning : .suggestion,
                    message: "\(label(s)) sits inside container \(label(box)) without being parented to it.",
                    elements: [s.id, box.id],
                    region: s.frame,
                    fix: .reconcileContainers
                ))
            }
        }

        // 4. Pairwise shape overlap & tight gaps (among siblings, skipping background frames)
        let checkShapes = shapes.filter { !backgroundFrames.contains($0.id) }
        for i in 0..<checkShapes.count {
            for j in (i + 1)..<checkShapes.count {
                let a = checkShapes[i], b = checkShapes[j]
                guard a.containerID == b.containerID else { continue }
                let ra = a.rotatedBounds, rb = b.rotatedBounds
                let dx = max(0, max(ra.minX - rb.maxX, rb.minX - ra.maxX))
                let dy = max(0, max(ra.minY - rb.maxY, rb.minY - ra.maxY))
                if dx == 0 && dy == 0 {
                    let inter = ra.intersection(rb)
                    guard inter.width > 1 && inter.height > 1 else { continue }
                    let minArea = max(1, min(ra.width * ra.height, rb.width * rb.height))
                    let pct = (inter.width * inter.height) / minArea * 100
                    // Mostly-enclosed small shapes could be intentional badges/tags; flag as suggestion so judgment decides.
                    let sev: Severity = pct >= 85 ? .suggestion : .error
                    let note = pct >= 85
                        ? "\(label(a)) and \(label(b)) overlap (\(Int(pct.rounded()))% of smaller shape — ignore if intentional badge/inset)."
                        : "\(label(a)) and \(label(b)) overlap by \(Int(inter.width.rounded()))×\(Int(inter.height.rounded()))px (\(Int(pct.rounded()))%)."
                    raw.append(Finding(
                        kind: .shapeOverlap, severity: sev, message: note,
                        elements: [a.id, b.id], region: inter,
                        measured: pct, recommended: 0, fix: sev == .error ? .deoverlap : nil
                    ))
                } else {
                    // Check tight gaps only when shapes face each other (overlap on the orthogonal axis).
                    let horizAdjacent = dy == 0 && dx > 0
                    let vertAdjacent = dx == 0 && dy > 0
                    guard horizAdjacent || vertAdjacent else { continue }
                    let gap = max(dx, dy)
                    let pair: Set<UUID> = [a.id, b.id]
                    let isConnected = connectedPairs.contains(pair)
                    let edgeLabel = connectedLabels[pair]
                    let minGap: Double
                    if let l = edgeLabel {
                        minGap = max(44, (horizAdjacent ? l.width : l.height) + 16)
                    } else if isConnected {
                        minGap = profile == .flowchart ? 36 : 22
                    } else if a.kind == .text || b.kind == .text {
                        // Section titles and captions naturally sit closer to the boxes they label.
                        minGap = 4
                    } else {
                        minGap = profile == .flowchart ? 24 : 14
                    }
                    if gap < minGap {
                        let gapRect: CGRect = horizAdjacent
                            ? CGRect(x: min(ra.maxX, rb.maxX), y: max(ra.minY, rb.minY),
                                     width: gap, height: max(8, min(ra.maxY, rb.maxY) - max(ra.minY, rb.minY)))
                            : CGRect(x: max(ra.minX, rb.minX), y: min(ra.maxY, rb.maxY),
                                     width: max(8, min(ra.maxX, rb.maxX) - max(ra.minX, rb.minX)), height: gap)
                        let why = edgeLabel != nil ? " (labeled connector between them needs room)"
                            : isConnected ? " (connected nodes)" : ""
                        raw.append(Finding(
                            kind: .tightGap,
                            severity: gap < minGap * 0.6 ? .warning : .suggestion,
                            message: "\(label(a)) and \(label(b)) are \(Int(gap.rounded()))px apart; recommend at least \(Int(minGap.rounded()))px\(why).",
                            elements: [a.id, b.id], region: gapRect,
                            measured: gap, recommended: minGap, fix: .increaseSpacing
                        ))
                    }
                }
            }
        }

        // 5. Connector routes: cutting through shapes, crossings, label overlaps, almost-bound endpoints
        var routes: [(element: Element, points: [CGPoint])] = []
        routes.reserveCapacity(connectors.count)
        for c in connectors {
            let pts = Connector.route(of: c, in: doc, index: index).points
            routes.append((c, pts))
        }

        // 5a. Connector cutting through unrelated shapes
        for (c, pts) in routes where pts.count >= 2 {
            let startID = c.connector?.start.elementID
            let endID = c.connector?.end.elementID
            var excluded: Set<UUID> = []
            if let s = startID { excluded.insert(s) }
            if let e = endID { excluded.insert(e) }
            for s in checkShapes where !excluded.contains(s.id) && s.kind != .text {
                let inset = s.rotatedBounds.insetBy(dx: 3, dy: 3)
                guard inset.width > 2 && inset.height > 2 else { continue }
                if polylineIntersectsRect(pts, inset) {
                    raw.append(Finding(
                        kind: .connectorThroughShape,
                        severity: .error,
                        message: "Connector \(label(c)) passes through \(label(s)).",
                        elements: [c.id, s.id],
                        region: s.rotatedBounds,
                        fix: .avoidObstacles
                    ))
                    break
                }
            }
        }

        // 5b. Connector crossings (when hops are off)
        for i in 0..<routes.count {
            for j in (i + 1)..<routes.count {
                let (ca, pa) = routes[i], (cb, pb) = routes[j]
                guard pa.count >= 2, pb.count >= 2 else { continue }
                let hopsOn = (ca.connector?.hops == true) || (cb.connector?.hops == true)
                guard !hopsOn else { continue }
                if let pt = polylineCrossing(pa, pb, ignoreNearEnds: 8) {
                    raw.append(Finding(
                        kind: .connectorCrossing,
                        severity: profile == .flowchart ? .warning : .suggestion,
                        message: "Connectors \(label(ca)) and \(label(cb)) cross without hops enabled.",
                        elements: [ca.id, cb.id],
                        region: CGRect(x: pt.x - 14, y: pt.y - 14, width: 28, height: 28),
                        fix: .enableHops
                    ))
                }
            }
        }

        // 5c. Connector label overlaps (vs other connector labels and vs shapes)
        let labeledConnectors: [(Element, CGRect)] = connectors.compactMap { c in
            guard !(c.text ?? "").isEmpty else { return nil }
            return (c, Renderer.labelRect(for: c, in: doc, index: index))
        }
        for i in 0..<labeledConnectors.count {
            let (ca, ra) = labeledConnectors[i]
            for j in (i + 1)..<labeledConnectors.count {
                let (cb, rb) = labeledConnectors[j]
                let inter = ra.intersection(rb)
                if !inter.isNull && inter.width > 2 && inter.height > 2 {
                    raw.append(Finding(
                        kind: .labelOverlap, severity: .error,
                        message: "Connector labels \(label(ca)) and \(label(cb)) overlap.",
                        elements: [ca.id, cb.id], region: ra.union(rb)
                    ))
                }
            }
            for s in checkShapes {
                let inter = ra.intersection(s.rotatedBounds)
                if !inter.isNull && inter.width > 3 && inter.height > 3 {
                    raw.append(Finding(
                        kind: .labelOverlap, severity: .warning,
                        message: "Connector label \(label(ca)) overlaps \(label(s)).",
                        elements: [ca.id, s.id], region: ra.union(s.rotatedBounds),
                        fix: .increaseSpacing
                    ))
                    break
                }
            }
        }

        // 5d. Almost-bound free endpoints
        for c in connectors {
            guard let cd = c.connector else { continue }
            for (which, ep) in [("start", cd.start), ("end", cd.end)] where ep.elementID == nil {
                let p = CGPoint(x: ep.x, y: ep.y)
                if let near = nearestShape(to: p, in: checkShapes, maxDistance: 18) {
                    raw.append(Finding(
                        kind: .almostBound, severity: .warning,
                        message: "Connector \(label(c))'s \(which) is \(Int(near.distance.rounded()))px from \(label(near.shape)) but not bound to it.",
                        elements: [c.id, near.shape.id],
                        region: CGRect(x: p.x - 14, y: p.y - 14, width: 28, height: 28),
                        measured: near.distance, recommended: 0, fix: .rebind
                    ))
                }
            }
        }

        // 6. Near-alignment & uneven spacing among sibling bands
        raw.append(contentsOf: checkAlignmentAndSpacing(checkShapes, enclosingFrame: enclosingFrame, profile: profile))

        // 7. Flowchart-specific peer sizing check
        if profile == .flowchart {
            raw.append(contentsOf: checkPeerSizing(checkShapes))
        }

        // 8. Page density suggestion
        let densityLimit = profile == .architecture ? 20 : 28
        if checkShapes.count > densityLimit && containers.isEmpty {
            let bounds = Exporter.bounds(of: doc, padding: 0)
            raw.append(Finding(
                kind: .pageDensity, severity: .suggestion,
                message: "Page has \(checkShapes.count) ungrouped shapes. Consider grouping related elements in containers or splitting detail into drill-in sub-pages.",
                elements: [], region: bounds,
                measured: Double(checkShapes.count), recommended: Double(densityLimit)
            ))
        }

        // Deterministic sort: highest severity first, then top-to-bottom, left-to-right, then kind.
        raw.sort { a, b in
            if a.severity != b.severity { return a.severity > b.severity }
            if abs(a.region.y - b.region.y) > 1 { return a.region.y < b.region.y }
            if abs(a.region.x - b.region.x) > 1 { return a.region.x < b.region.x }
            return a.kind.rawValue < b.kind.rawValue
        }

        let capped = Array(raw.prefix(limit)).enumerated().map { idx, f -> Finding in
            var copy = f
            copy.id = "F\(idx + 1)"
            return copy
        }

        let summary = summarize(findings: capped, elementCount: visible.count, connectorCount: connectors.count)
        let warnings = DiagramOps.stateWarnings(doc)
        return Report(profile: profile, summary: summary, findings: capped, stateWarnings: warnings)
    }

    private static func summarize(findings: [Finding], elementCount: Int, connectorCount: Int) -> Summary {
        Summary(
            errors: findings.filter { $0.severity == .error }.count,
            warnings: findings.filter { $0.severity == .warning }.count,
            suggestions: findings.filter { $0.severity == .suggestion }.count,
            fixable: findings.filter { $0.fix != nil }.count,
            elementCount: elementCount,
            connectorCount: connectorCount
        )
    }

    // MARK: - Individual Checks

    private static func usableLabelSize(for e: Element) -> CGSize {
        switch e.kind {
        case .diamond:
            return CGSize(width: max(12, e.width * 0.56 - 8), height: max(12, e.height * 0.56 - 8))
        case .ellipse:
            return CGSize(width: max(12, e.width * 0.72 - 8), height: max(12, e.height * 0.72 - 8))
        default:
            let lf = e.labelFrame
            return CGSize(width: max(12, lf.width - 8), height: max(12, lf.height - 6))
        }
    }

    private static func measuredLabelSize(for e: Element, maxWidth: Double) -> CGSize {
        let raw = e.text ?? ""
        let plain = e.style.richText == true ? RichText.plainText(raw) : raw
        return Renderer.textSize(plain, fontSize: e.style.fontSize, font: e.style.font,
                                 weight: e.style.fontWeight ?? .regular, italic: e.style.italic == true,
                                 letterSpacing: e.style.letterSpacing, maxWidth: max(20, maxWidth))
    }

    private static func checkTextOverflow(_ e: Element) -> Finding? {
        guard e.kind == .rectangle || e.kind == .diamond || e.kind == .ellipse || e.kind == .path else { return nil }
        guard let raw = e.text, !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        let plain = e.style.richText == true ? RichText.plainText(raw) : raw
        let avail = usableLabelSize(for: e)
        let needed = measuredLabelSize(for: e, maxWidth: avail.width)
        // Check whether the longest single word exceeds available width (causes ugly mid-word breaks).
        let longestWord = plain.components(separatedBy: .whitespacesAndNewlines).max(by: { $0.count < $1.count }) ?? ""
        let wordWidth = longestWord.isEmpty ? 0 : Renderer.textSize(
            longestWord, fontSize: e.style.fontSize, font: e.style.font,
            weight: e.style.fontWeight ?? .regular, italic: e.style.italic == true,
            letterSpacing: e.style.letterSpacing, maxWidth: 10000
        ).width

        let heightOver = needed.height - avail.height
        let wordOver = wordWidth - avail.width
        guard heightOver > 3 || wordOver > 3 else { return nil }
        let over = max(heightOver, wordOver)
        return Finding(
            kind: .textOverflow, severity: .error,
            message: "\(label(e)) text overflows its interior by ~\(Int(ceil(over)))px (needs ~\(Int(ceil(max(needed.width, wordWidth))))×\(Int(ceil(needed.height)))px inside \(Int(avail.width))×\(Int(avail.height))px).",
            elements: [e.id], region: e.rotatedBounds,
            measured: over, recommended: 0, fix: .fitText
        )
    }

    private static func checkContrast(_ e: Element, doc: DottieDocument, index: [UUID: Element], pageBg: RGBA, ink: RGBA) -> Finding? {
        let resolved = e.resolvingInk(to: ink)
        let fg = resolved.labelColor
        let bg: RGBA
        if e.kind == .text || e.kind == .connector || e.style.fillStyle != .solid || resolved.style.fill.a < 0.05 {
            bg = pageBg
        } else {
            bg = composite(resolved.style.fill, over: pageBg)
        }
        let ratio = contrastRatio(fg, bg)
        let isLarge = e.style.fontSize >= 18 || (e.style.fontSize >= 14 && (e.style.fontWeight == .bold || e.style.fontWeight == .semibold))
        let threshold = isLarge ? 3.0 : 4.5
        guard ratio < threshold else { return nil }
        let region = e.kind == .connector ? Renderer.labelRect(for: e, in: doc, index: index) : e.rotatedBounds
        return Finding(
            kind: .lowContrast,
            severity: ratio < 2.5 ? .warning : .suggestion,
            message: "\(label(e)) text contrast is \(String(format: "%.1f", ratio)):1 (recommend ≥ \(String(format: "%.1f", threshold)):1).",
            elements: [e.id], region: region,
            measured: ratio, recommended: threshold, fix: .fixContrast
        )
    }

    private static func checkAlignmentAndSpacing(_ shapes: [Element], enclosingFrame: [UUID: UUID], profile: Profile) -> [Finding] {
        var out: [Finding] = []
        let byParent = Dictionary(grouping: shapes) { e -> UUID? in e.containerID ?? enclosingFrame[e.id] }
        for (_, group) in byParent where group.count >= 2 {
            // Near-alignment: pairs that are horizontally or vertically close and off by 2...12px on center.
            var seenAlign: Set<Set<UUID>> = []
            for i in 0..<group.count {
                for j in (i + 1)..<group.count {
                    let a = group[i], b = group[j]
                    let dx = abs(a.frame.midX - b.frame.midX)
                    let dy = abs(a.frame.midY - b.frame.midY)
                    let horizGap = max(0, max(a.frame.minX - b.frame.maxX, b.frame.minX - a.frame.maxX))
                    let vertGap = max(0, max(a.frame.minY - b.frame.maxY, b.frame.minY - a.frame.maxY))
                    if dy >= 2 && dy <= 12 && horizGap < 260 && horizGap > 0 {
                        if seenAlign.insert([a.id, b.id]).inserted {
                            out.append(Finding(
                                kind: .nearAligned, severity: .suggestion,
                                message: "\(label(a)) and \(label(b)) are nearly horizontally aligned (midY differs by \(Int(dy.rounded()))px).",
                                elements: [a.id, b.id], region: a.frame.union(b.frame),
                                measured: dy, recommended: 0, fix: .snapAlign
                            ))
                        }
                    } else if dx >= 2 && dx <= 12 && vertGap < 260 && vertGap > 0 {
                        if seenAlign.insert([a.id, b.id]).inserted {
                            out.append(Finding(
                                kind: .nearAligned, severity: .suggestion,
                                message: "\(label(a)) and \(label(b)) are nearly vertically aligned (midX differs by \(Int(dx.rounded()))px).",
                                elements: [a.id, b.id], region: a.frame.union(b.frame),
                                measured: dx, recommended: 0, fix: .snapAlign
                            ))
                        }
                    }
                }
            }

            // Uneven spacing in rows (same midY within 14px) and columns (same midX within 14px) of 3+ shapes.
            func checkBands(horizontal: Bool) {
                let sorted = group.sorted { horizontal ? $0.frame.midY < $1.frame.midY : $0.frame.midX < $1.frame.midX }
                var bands: [[Element]] = []
                for e in sorted {
                    let pos = horizontal ? e.frame.midY : e.frame.midX
                    if let last = bands.last, abs((horizontal ? last[0].frame.midY : last[0].frame.midX) - pos) <= 14 {
                        bands[bands.count - 1].append(e)
                    } else {
                        bands.append([e])
                    }
                }
                for band in bands where band.count >= 3 {
                    let ordered = band.sorted { horizontal ? $0.frame.minX < $1.frame.minX : $0.frame.minY < $1.frame.minY }
                    let gaps = (0..<(ordered.count - 1)).map { k in
                        horizontal
                            ? ordered[k + 1].frame.minX - ordered[k].frame.maxX
                            : ordered[k + 1].frame.minY - ordered[k].frame.maxY
                    }
                    guard gaps.allSatisfy({ $0 > 0 && $0 < 260 }) else { continue }
                    let minG = gaps.min()!, maxG = gaps.max()!
                    let avg = gaps.reduce(0, +) / Double(gaps.count)
                    let spread = maxG - minG
                    if spread > max(12, avg * (profile == .flowchart ? 0.25 : 0.4)) {
                        let union = ordered.dropFirst().reduce(ordered[0].frame) { $0.union($1.frame) }
                        let axis = horizontal ? "row" : "column"
                        out.append(Finding(
                            kind: .unevenSpacing, severity: .suggestion,
                            message: "Shapes in \(axis) have uneven spacing (\(Int(minG.rounded()))px to \(Int(maxG.rounded()))px).",
                            elements: ordered.map(\.id), region: union,
                            measured: spread, recommended: 0
                        ))
                    }
                }
            }
            checkBands(horizontal: true)
            checkBands(horizontal: false)
        }
        return out
    }

    private static func checkPeerSizing(_ shapes: [Element]) -> [Finding] {
        var out: [Finding] = []
        let byParent = Dictionary(grouping: shapes.filter { $0.kind == .rectangle }, by: \.containerID)
        for (_, group) in byParent where group.count >= 3 {
            let widths = group.map(\.width).sorted()
            let heights = group.map(\.height).sorted()
            let medW = widths[widths.count / 2], medH = heights[heights.count / 2]
            guard medW > 20, medH > 20 else { continue }
            let drifted = group.filter { e in
                let dw = abs(e.width - medW) / medW
                let dh = abs(e.height - medH) / medH
                return (dw > 0.08 && dw < 0.35) || (dh > 0.08 && dh < 0.35)
            }
            if drifted.count >= 2 {
                let union = drifted.dropFirst().reduce(drifted[0].frame) { $0.union($1.frame) }
                out.append(Finding(
                    kind: .inconsistentPeerSize, severity: .suggestion,
                    message: "\(drifted.count) peer rectangles have slight size drift around ~\(Int(medW.rounded()))×\(Int(medH.rounded()))px; consider matching sizes.",
                    elements: drifted.map(\.id), region: union
                ))
            }
        }
        return out
    }

    // MARK: - Deterministic Auto-Fix

    /// Applies deterministic, minimal-displacement fixes to `doc`.
    /// - Parameters:
    ///   - findings: Optional list of finding IDs (e.g. `["F1", "F3"]`) to address; nil applies all matching `fixes`.
    ///   - fixes: Optional list of fix categories to allow; nil uses `FixAction.defaultSafe`.
    @discardableResult
    public static func fix(_ doc: inout DottieDocument, findings findingIDs: [String]? = nil,
                           fixes allowedFixes: [FixAction]? = nil, profile: Profile = .general) -> FixResult {
        let initial = analyze(doc, profile: profile)
        let allowedSet = Set(allowedFixes ?? FixAction.defaultSafe)
        let idSet = findingIDs.map(Set.init)
        let selected = initial.findings.filter { f in
            guard let action = f.fix, allowedSet.contains(action) else { return false }
            return idSet?.contains(f.id) ?? true
        }
        let targetElementsByFix: [FixAction: Set<UUID>] = Dictionary(grouping: selected, by: { $0.fix! })
            .mapValues { Set($0.flatMap(\.elements)) }

        var applied: [String] = []
        var changed: Set<UUID> = []

        // 1. Reconcile unparented shapes inside containers
        if let targets = targetElementsByFix[.reconcileContainers], !targets.isEmpty {
            let containers = doc.elements.filter(\.isContainer)
            var count = 0
            for i in doc.elements.indices {
                let e = doc.elements[i]
                guard targets.contains(e.id), !e.isContainer, e.kind != .connector else { continue }
                let center = CGPoint(x: e.frame.midX, y: e.frame.midY)
                if let box = containers.filter({ $0.id != e.id && $0.frame.contains(center) })
                    .min(by: { $0.frame.width * $0.frame.height < $1.frame.width * $1.frame.height }),
                   e.containerID != box.id {
                    doc.elements[i].containerID = box.id
                    changed.insert(e.id)
                    count += 1
                }
            }
            if count > 0 {
                doc = doc.reconcilingContainers(from: nil)
                applied.append("reconcile_containers (\(count))")
            }
        }

        // 2. Rebind almost-bound free connector endpoints
        if let targets = targetElementsByFix[.rebind], !targets.isEmpty {
            let shapes = doc.elements.filter { $0.kind != .connector && $0.kind != .freehand && !$0.isContainer }
            var count = 0
            for i in doc.elements.indices {
                guard doc.elements[i].kind == .connector, targets.contains(doc.elements[i].id),
                      var cd = doc.elements[i].connector else { continue }
                var didChange = false
                let startPt = CGPoint(x: cd.start.x, y: cd.start.y)
                if cd.start.elementID == nil, let near = nearestShape(to: startPt, in: shapes, maxDistance: 18) {
                    cd.start = Connector.endpoint(near: startPt, on: near.shape, radius: 1000)
                    didChange = true
                }
                let endPt = CGPoint(x: cd.end.x, y: cd.end.y)
                if cd.end.elementID == nil, let near = nearestShape(to: endPt, in: shapes, maxDistance: 18) {
                    cd.end = Connector.endpoint(near: endPt, on: near.shape, radius: 1000)
                    didChange = true
                }
                if didChange {
                    doc.elements[i].connector = cd
                    changed.insert(doc.elements[i].id)
                    count += 1
                }
            }
            if count > 0 { applied.append("rebind (\(count))") }
        }

        // 3. Fit overflowing text
        if let targets = targetElementsByFix[.fitText], !targets.isEmpty {
            let fitted = fitText(&doc, ids: targets)
            if !fitted.isEmpty {
                changed.formUnion(fitted)
                applied.append("fit_text (\(fitted.count))")
            }
        }

        // 4. Fix low contrast text
        if let targets = targetElementsByFix[.fixContrast], !targets.isEmpty {
            let pageBg = doc.resolvedTheme?.background ?? RGBA(r: 1, g: 1, b: 1)
            let darkInk = RGBA(r: 0.1, g: 0.1, b: 0.12)
            let lightInk = RGBA(r: 0.98, g: 0.98, b: 0.99)
            var count = 0
            for i in doc.elements.indices where targets.contains(doc.elements[i].id) {
                let e = doc.elements[i]
                let bg: RGBA = (e.kind == .text || e.kind == .connector || e.style.fillStyle != .solid || e.style.fill.a < 0.05)
                    ? pageBg : composite(e.style.fill, over: pageBg)
                let best = contrastRatio(darkInk, bg) >= contrastRatio(lightInk, bg) ? darkInk : lightInk
                if e.kind == .text {
                    doc.elements[i].style.stroke = best
                    doc.elements[i].style.named?.stroke = nil
                } else {
                    doc.elements[i].style.textColor = best
                    doc.elements[i].style.named?.textColor = nil
                }
                changed.insert(e.id)
                count += 1
            }
            if count > 0 { applied.append("fix_contrast (\(count))") }
        }

        // 5. Snap near-aligned siblings
        if let targets = targetElementsByFix[.snapAlign], !targets.isEmpty {
            let snapFindings = selected.filter { $0.fix == .snapAlign }
            var count = 0
            for f in snapFindings where f.elements.count == 2 {
                guard let ia = doc.elements.firstIndex(where: { $0.id == f.elements[0] }),
                      let ib = doc.elements.firstIndex(where: { $0.id == f.elements[1] }) else { continue }
                let a = doc.elements[ia].frame, b = doc.elements[ib].frame
                let dx = abs(a.midX - b.midX), dy = abs(a.midY - b.midY)
                if dy >= 2 && dy <= 12 && dy < dx {
                    let avgY = ((a.midY + b.midY) / 2).rounded()
                    doc.elements[ia].y = avgY - a.height / 2
                    doc.elements[ib].y = avgY - b.height / 2
                    changed.insert(doc.elements[ia].id); changed.insert(doc.elements[ib].id)
                    count += 1
                } else if dx >= 2 && dx <= 12 && dx < dy {
                    let avgX = ((a.midX + b.midX) / 2).rounded()
                    doc.elements[ia].x = avgX - a.width / 2
                    doc.elements[ib].x = avgX - b.width / 2
                    changed.insert(doc.elements[ia].id); changed.insert(doc.elements[ib].id)
                    count += 1
                }
            }
            if count > 0 { applied.append("snap_align (\(count))") }
        }

        // 6. Minimal-displacement deoverlap / spacing relaxation
        let wantDeoverlap = targetElementsByFix[.deoverlap]?.isEmpty == false
        let wantSpacing = targetElementsByFix[.increaseSpacing]?.isEmpty == false
        if wantDeoverlap || wantSpacing {
            let targetIDs = (targetElementsByFix[.deoverlap] ?? []).union(targetElementsByFix[.increaseSpacing] ?? [])
            let minGap: Double = wantSpacing ? (profile == .flowchart ? 36 : 24) : 16
            let moved = relaxOverlaps(&doc, onlyTouching: idSet != nil ? targetIDs : nil, minGap: minGap)
            if !moved.isEmpty {
                changed.formUnion(moved)
                applied.append("\(wantDeoverlap ? "deoverlap" : "increase_spacing") (\(moved.count))")
            }
        }

        // 7. Avoid obstacles on connectors
        if let targets = targetElementsByFix[.avoidObstacles], !targets.isEmpty {
            var count = 0
            for i in doc.elements.indices {
                guard doc.elements[i].kind == .connector, targets.contains(doc.elements[i].id),
                      var cd = doc.elements[i].connector else { continue }
                cd.routing = .elbow
                cd.avoid = true
                cd.waypoints = nil
                doc.elements[i].connector = cd
                changed.insert(doc.elements[i].id)
                count += 1
            }
            if count > 0 { applied.append("avoid_obstacles (\(count))") }
        }

        // 8. Enable hops on crossing connectors
        if let targets = targetElementsByFix[.enableHops], !targets.isEmpty {
            var count = 0
            for i in doc.elements.indices {
                guard doc.elements[i].kind == .connector, targets.contains(doc.elements[i].id),
                      var cd = doc.elements[i].connector, cd.hops != true else { continue }
                cd.hops = true
                doc.elements[i].connector = cd
                changed.insert(doc.elements[i].id)
                count += 1
            }
            if count > 0 { applied.append("enable_hops (\(count))") }
        }

        if !changed.isEmpty {
            doc = doc.reconcilingContainers(from: nil)
        }

        let afterReport = analyze(doc, profile: profile)
        return FixResult(
            applied: applied,
            changedElements: Array(changed).sorted { $0.uuidString < $1.uuidString },
            before: initial.summary,
            after: afterReport.summary,
            remaining: afterReport.findings
        )
    }

    /// Expands shapes in `ids` (or all non-container shapes if nil) so their labels fit comfortably, keeping centers fixed.
    @discardableResult
    public static func fitText(_ doc: inout DottieDocument, ids: Set<UUID>? = nil, padding: Double = 14) -> [UUID] {
        var changed: [UUID] = []
        for i in doc.elements.indices {
            let e = doc.elements[i]
            if let ids, !ids.contains(e.id) { continue }
            guard e.kind == .rectangle || e.kind == .diamond || e.kind == .ellipse || e.kind == .path else { continue }
            guard !e.isContainer, let raw = e.text, !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
            let plain = e.style.richText == true ? RichText.plainText(raw) : raw
            let factor: Double = switch e.kind {
            case .diamond: 1.0 / 0.56
            case .ellipse: 1.0 / 0.72
            default: 1.0
            }
            let longestWord = plain.components(separatedBy: .whitespacesAndNewlines).max(by: { $0.count < $1.count }) ?? ""
            let wordW = longestWord.isEmpty ? 0 : Renderer.textSize(
                longestWord, fontSize: e.style.fontSize, font: e.style.font,
                weight: e.style.fontWeight ?? .regular, italic: e.style.italic == true,
                letterSpacing: e.style.letterSpacing, maxWidth: 10000
            ).width
            let availW = max(usableLabelSize(for: e).width, wordW + 8)
            let needed = measuredLabelSize(for: e, maxWidth: availW)
            let targetW = max(e.width, ceil((max(needed.width, wordW) + padding * 2) * factor / 2) * 2)
            let targetH = max(e.height, ceil((needed.height + padding * 1.4) * factor / 2) * 2)
            if targetW > e.width + 1 || targetH > e.height + 1 {
                let cx = e.frame.midX, cy = e.frame.midY
                doc.elements[i].width = targetW
                doc.elements[i].height = targetH
                doc.elements[i].x = (cx - targetW / 2).rounded()
                doc.elements[i].y = (cy - targetH / 2).rounded()
                changed.append(e.id)
            }
        }
        return changed
    }

    /// Minimal-displacement relaxation that separates overlapping or tightly spaced sibling shapes while preserving
    /// their relative order.
    @discardableResult
    public static func relaxOverlaps(_ doc: inout DottieDocument, onlyTouching: Set<UUID>? = nil,
                                     minGap: Double = 24, iterations: Int = 16) -> [UUID] {
        var moved: Set<UUID> = []
        let shapeIndices = doc.elements.indices.filter {
            let e = doc.elements[$0]
            return e.kind != .connector && e.kind != .freehand && !e.isContainer
        }
        guard shapeIndices.count >= 2 else { return [] }

        // Group by container so relaxation stays within each sibling scope.
        let byParent = Dictionary(grouping: shapeIndices, by: { doc.elements[$0].containerID })
        for _ in 0..<iterations {
            var anyMoved = false
            for (_, indices) in byParent where indices.count >= 2 {
                for aPos in 0..<indices.count {
                    for bPos in (aPos + 1)..<indices.count {
                        let ia = indices[aPos], ib = indices[bPos]
                        if let filter = onlyTouching, !filter.contains(doc.elements[ia].id) && !filter.contains(doc.elements[ib].id) {
                            continue
                        }
                        let ra = doc.elements[ia].frame, rb = doc.elements[ib].frame
                        let overlapX = (ra.width + rb.width) / 2 + minGap - abs(ra.midX - rb.midX)
                        let overlapY = (ra.height + rb.height) / 2 + minGap - abs(ra.midY - rb.midY)
                        guard overlapX > 0.5 && overlapY > 0.5 else { continue }
                        // Push apart along the axis needing the smaller shift.
                        if overlapX <= overlapY {
                            let shift = ceil(overlapX / 2)
                            let dir: Double = ra.midX <= rb.midX ? -1 : 1
                            doc.elements[ia].x += dir * shift
                            doc.elements[ib].x -= dir * shift
                        } else {
                            let shift = ceil(overlapY / 2)
                            let dir: Double = ra.midY <= rb.midY ? -1 : 1
                            doc.elements[ia].y += dir * shift
                            doc.elements[ib].y -= dir * shift
                        }
                        moved.insert(doc.elements[ia].id)
                        moved.insert(doc.elements[ib].id)
                        anyMoved = true
                    }
                }
            }
            if !anyMoved { break }
        }
        return Array(moved)
    }

    // MARK: - Annotated PNG Highlight Overlay

    /// Renders `doc` to PNG with a non-destructive diagnostic overlay highlighting every finding in `report`.
    public static func annotatedPNG(_ doc: DottieDocument, report: Report, scale: Double = 2) -> Data? {
        let baseBounds = Exporter.bounds(of: doc, padding: 36)
        let b = report.findings.reduce(baseBounds) { acc, f in
            acc.union(f.region.cgRect.insetBy(dx: -18, dy: -18))
        }
        let background = doc.resolvedTheme?.background.cgColor ?? CGColor(gray: 1, alpha: 1)
        let ink = doc.resolvedTheme?.ink ?? .black
        let w = max(1, Int((b.width * scale).rounded())), h = max(1, Int((b.height * scale).rounded()))
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.setFillColor(background)
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        ctx.translateBy(x: 0, y: CGFloat(h))
        ctx.scaleBy(x: scale, y: -scale)
        ctx.translateBy(x: -b.minX, y: -b.minY)
        Renderer.draw(doc.resolvingInk(to: ink), in: ctx, background: background)

        // Draw finding overlays on top: lowest severity first so errors always sit above warnings/suggestions,
        // and offset colliding badge pills horizontally so stacked findings on the same shape remain visible.
        let font = Fonts.font("Inter", size: 11, weight: .bold)
        let orderedFindings = report.findings.sorted { a, b in
            if a.severity != b.severity { return a.severity < b.severity }
            return a.id > b.id
        }
        var placedBadges: [CGRect] = []
        for f in orderedFindings {
            let color: CGColor = switch f.severity {
            case .error: CGColor(srgbRed: 0.88, green: 0.16, blue: 0.18, alpha: 1)
            case .warning: CGColor(srgbRed: 0.85, green: 0.48, blue: 0.05, alpha: 1)
            case .suggestion: CGColor(srgbRed: 0.14, green: 0.45, blue: 0.85, alpha: 1)
            }
            let fill: CGColor = switch f.severity {
            case .error: CGColor(srgbRed: 0.88, green: 0.16, blue: 0.18, alpha: 0.10)
            case .warning: CGColor(srgbRed: 0.85, green: 0.48, blue: 0.05, alpha: 0.10)
            case .suggestion: CGColor(srgbRed: 0.14, green: 0.45, blue: 0.85, alpha: 0.08)
            }
            let r = f.region.cgRect.insetBy(dx: -3, dy: -3)
            // Skip full-canvas tint for page-level findings so the rest of the diagram stays crisp.
            if f.kind != .pageDensity {
                ctx.saveGState()
                ctx.setFillColor(fill)
                ctx.fill(r)
                ctx.setStrokeColor(color)
                ctx.setLineWidth(1.75)
                ctx.setLineDash(phase: 0, lengths: [5, 3])
                ctx.stroke(r)
                ctx.restoreGState()
            }

            // Badge pill in top-left corner of region, nudged right if another badge already occupies that spot.
            let badgeW: Double = max(22, Double(f.id.count) * 7.5 + 10)
            let badgeH: Double = 16
            var badge = CGRect(x: r.minX, y: r.minY - badgeH - 2, width: badgeW, height: badgeH)
            for _ in 0..<12 {
                guard let hit = placedBadges.first(where: { $0.insetBy(dx: -2, dy: -1).intersects(badge) }) else { break }
                badge.origin.x = hit.maxX + 3
            }
            placedBadges.append(badge)
            ctx.saveGState()
            ctx.setFillColor(color)
            ctx.addPath(Renderer.roundedRectPath(badge, radius: 4))
            ctx.fillPath()
            // Draw badge label (flip vertically for CoreText)
            ctx.translateBy(x: badge.minX + 5, y: badge.maxY - 4)
            ctx.scaleBy(x: 1, y: -1)
            let attrs: [CFString: Any] = [
                kCTFontAttributeName: font,
                kCTForegroundColorAttributeName: CGColor(gray: 1, alpha: 1),
            ]
            let line = CTLineCreateWithAttributedString(CFAttributedStringCreate(nil, f.id as CFString, attrs as CFDictionary)!)
            ctx.textPosition = .zero
            CTLineDraw(line, ctx)
            ctx.restoreGState()
        }

        guard let img = ctx.makeImage() else { return nil }
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, img, nil)
        return CGImageDestinationFinalize(dest) ? data as Data : nil
    }

    // MARK: - Geometry & Color Helpers

    private static func label(_ e: Element) -> String {
        if let t = e.text?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty {
            let first = t.components(separatedBy: "\n")[0]
            let short = first.count > 28 ? String(first.prefix(27)) + "…" : first
            return "\"\(short)\""
        }
        if let a = e.anchor, !a.isEmpty { return "#\(a)" }
        return "\(e.kind.rawValue) (\(e.id.uuidString.prefix(6)))"
    }

    private static func composite(_ fg: RGBA, over bg: RGBA) -> RGBA {
        let a = min(max(fg.a, 0), 1)
        return RGBA(r: fg.r * a + bg.r * (1 - a), g: fg.g * a + bg.g * (1 - a), b: fg.b * a + bg.b * (1 - a), a: 1)
    }

    private static func relativeLuminance(_ c: RGBA) -> Double {
        func lin(_ v: Double) -> Double {
            let s = min(max(v, 0), 1)
            return s <= 0.03928 ? s / 12.92 : pow((s + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * lin(c.r) + 0.7152 * lin(c.g) + 0.0722 * lin(c.b)
    }

    public static func contrastRatio(_ a: RGBA, _ b: RGBA) -> Double {
        let la = relativeLuminance(a), lb = relativeLuminance(b)
        return (max(la, lb) + 0.05) / (min(la, lb) + 0.05)
    }

    private static func nearestShape(to p: CGPoint, in shapes: [Element], maxDistance: Double) -> (shape: Element, distance: Double)? {
        var best: (Element, Double)?
        for s in shapes {
            let r = s.frame
            let dx = max(r.minX - p.x, 0, p.x - r.maxX)
            let dy = max(r.minY - p.y, 0, p.y - r.maxY)
            let d = hypot(dx, dy)
            if d > 0.5 && d <= maxDistance && (best == nil || d < best!.1) {
                best = (s, d)
            }
        }
        return best
    }

    private static func polylineIntersectsRect(_ pts: [CGPoint], _ r: CGRect) -> Bool {
        for i in 0..<(pts.count - 1) {
            if segmentIntersectsRect(pts[i], pts[i + 1], r) { return true }
        }
        return false
    }

    /// Liang-Barsky segment-rect intersection test.
    private static func segmentIntersectsRect(_ a: CGPoint, _ b: CGPoint, _ r: CGRect) -> Bool {
        let dx = b.x - a.x, dy = b.y - a.y
        var t0 = 0.0, t1 = 1.0
        let checks: [(Double, Double)] = [
            (-dx, a.x - r.minX), (dx, r.maxX - a.x),
            (-dy, a.y - r.minY), (dy, r.maxY - a.y),
        ]
        for (p, q) in checks {
            if abs(p) < 1e-9 {
                if q < 0 { return false }
            } else {
                let t = q / p
                if p < 0 {
                    if t > t1 { return false }
                    if t > t0 { t0 = t }
                } else {
                    if t < t0 { return false }
                    if t < t1 { t1 = t }
                }
            }
        }
        return t0 <= t1
    }

    private static func polylineCrossing(_ pa: [CGPoint], _ pb: [CGPoint], ignoreNearEnds: Double) -> CGPoint? {
        for i in 0..<(pa.count - 1) {
            for j in 0..<(pb.count - 1) {
                if let pt = segmentIntersection(pa[i], pa[i + 1], pb[j], pb[j + 1]) {
                    let nearEnd = [pa.first!, pa.last!, pb.first!, pb.last!].contains { hypot($0.x - pt.x, $0.y - pt.y) < ignoreNearEnds }
                    if !nearEnd { return pt }
                }
            }
        }
        return nil
    }

    private static func segmentIntersection(_ a: CGPoint, _ b: CGPoint, _ c: CGPoint, _ d: CGPoint) -> CGPoint? {
        let r = CGPoint(x: b.x - a.x, y: b.y - a.y)
        let s = CGPoint(x: d.x - c.x, y: d.y - c.y)
        let denom = r.x * s.y - r.y * s.x
        guard abs(denom) > 1e-6 else { return nil }
        let qp = CGPoint(x: c.x - a.x, y: c.y - a.y)
        let t = (qp.x * s.y - qp.y * s.x) / denom
        let u = (qp.x * r.y - qp.y * r.x) / denom
        guard t > 0.01 && t < 0.99 && u > 0.01 && u < 0.99 else { return nil }
        return CGPoint(x: a.x + t * r.x, y: a.y + t * r.y)
    }
}
