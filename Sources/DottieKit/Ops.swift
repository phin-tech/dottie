import Foundation
import CoreGraphics

extension RGBA {
    /// Parses "#RGB", "#RRGGBB" or "#RRGGBBAA" (leading # optional). Returns nil if malformed.
    public init?(hex: String) {
        var h = hex.trimmingCharacters(in: .whitespaces)
        if h.hasPrefix("#") { h.removeFirst() }
        if h.count == 3 { h = h.map { "\($0)\($0)" }.joined() }
        guard h.count == 6 || h.count == 8, let v = UInt64(h, radix: 16) else { return nil }
        let hasAlpha = h.count == 8
        let r = Double((v >> (hasAlpha ? 24 : 16)) & 0xFF) / 255
        let g = Double((v >> (hasAlpha ? 16 : 8)) & 0xFF) / 255
        let b = Double((v >> (hasAlpha ? 8 : 0)) & 0xFF) / 255
        let a = hasAlpha ? Double(v & 0xFF) / 255 : 1
        self.init(r: r, g: g, b: b, a: a)
    }
}

public enum OpsError: Error, CustomStringConvertible, Equatable {
    case notFound(String)
    case invalid(String)
    public var description: String {
        switch self {
        case .notFound(let s), .invalid(let s): return s
        }
    }
}

public enum LayoutDirection: String, Codable, Sendable { case topToBottom = "TB", leftToRight = "LR" }

/// High-level, agent-friendly edits. Pure functions over `DottieDocument` so the CLI,
/// the MCP server and (later) the live app all share one implementation.
public enum DiagramOps {
    public struct NodeSpec: Sendable {
        public var key: String
        public var text: String
        public var kind: ElementKind
        public var fill: RGBA?
        public var width: Double?
        public var height: Double?
        public init(key: String, text: String, kind: ElementKind = .rectangle, fill: RGBA? = nil, width: Double? = nil, height: Double? = nil) {
            self.key = key; self.text = text; self.kind = kind; self.fill = fill; self.width = width; self.height = height
        }
    }

    public struct EdgeSpec: Sendable {
        public var from: String, to: String
        public var routing: Routing?
        public var arrow: Bool
        public var label: String?
        /// Dash, width and arrowheads beyond `arrow` (e.g. both ends for a two-way link).
        public var look: Look
        /// The line's color; nil is the automatic ink.
        public var stroke: RGBA?
        /// A condition on page variables (`Element.when`); nil is always drawn.
        public var when: String?
        public init(from: String, to: String, routing: Routing? = nil, arrow: Bool = true, label: String? = nil, look: Look = Look(),
                    stroke: RGBA? = nil, when: String? = nil) {
            self.from = from; self.to = to; self.routing = routing; self.arrow = arrow; self.label = label; self.look = look
            self.stroke = stroke; self.when = when
        }
    }

    // MARK: Sizing

    /// Rough text width; avoids a CoreText dependency in headless callers.
    public static func defaultSize(for kind: ElementKind, text: String, fontSize: Double = 18) -> CGSize {
        let longest = text.split(separator: "\n").map(\.count).max() ?? 0
        let lines = max(1, text.split(separator: "\n").count)
        let w = Double(longest) * fontSize * 0.56
        switch kind {
        case .diamond: return CGSize(width: max(140, w * 1.7 + 40), height: max(90, Double(lines) * fontSize * 2.6))
        case .ellipse: return CGSize(width: max(120, w * 1.35 + 40), height: max(70, Double(lines) * fontSize * 1.8 + 30))
        case .text: return CGSize(width: max(40, w + 12), height: Double(lines) * fontSize * 1.4 + 6)
        case .note: return CGSize(width: min(max(200, w * 0.9 + 2 * Note.padding), 360),
                                  height: max(160, Double(lines) * fontSize * 1.5 + 2 * Note.padding))
        default: return CGSize(width: max(120, w + 40), height: max(60, Double(lines) * fontSize * 1.4 + 30))
        }
    }

    static func activeLayerID(_ doc: inout DottieDocument) -> UUID {
        if let l = doc.layers.first(where: { !$0.locked }) { return l.id }
        let l = Layer(name: "Layer \(doc.layers.count + 1)")
        doc.layers.append(l)
        return l.id
    }

    /// Look options an agent can set on any element. Everything is optional; nil leaves the field alone.
    public struct Look: Sendable {
        public var fillStyle: FillStyle?
        public var dash: DashStyle?
        public var strokeWidth: Double?
        public var bowing: Double?
        public var startHead: Arrowhead?
        public var endHead: Arrowhead?
        /// Degrees, clockwise.
        public var rotation: Double?
        /// Cell size of a grid fill, in points.
        public var gridSize: Double?
        /// The font text is set in (see `Fonts`); "" or "Helvetica Neue" goes back to the default.
        public var font: String?
        public var fontSize: Double?
        /// A connector's bends, start to end; empty takes them out.
        public var waypoints: [CGPoint]?
        /// Whether a connector hops over the connectors beneath it.
        public var hops: Bool?
        /// Whether an elbow connector goes round the shapes in its way.
        public var avoid: Bool?
        /// What a flow's traffic pays to take a connector; 1 (the default) clears it.
        public var cost: Double?
        /// A shape's or connector's label color; `.some(nil)` goes back to following the stroke.
        public var textColor: RGBA??
        /// Corner radius in points for rectangles and elbow connector bends; 0 clears it.
        public var cornerRadius: Double?
        /// Weight of text and labels; `.regular` clears it.
        public var fontWeight: FontWeight?
        /// Whether text and labels are italic.
        public var italic: Bool?
        /// Soft elevation shadow for shapes; `.none` clears it.
        public var shadow: ShadowStyle?
        /// Whether text and labels parse inline rich formatting (`**bold**`, `*italic*`, `[text](color)`).
        public var richText: Bool?
        /// Extra tracking between characters in points (-4...24); 0 clears it.
        public var letterSpacing: Double?
        /// Horizontal alignment for text boxes and shape labels.
        public var textAlign: TextAlign?
        /// Optional arrowhead drawn along a connector's body; `.none` clears it.
        public var midHead: Arrowhead?
        /// Arc-length fraction (0.05...0.95) where `midHead` sits.
        public var midHeadPosition: Double?
        public init(fillStyle: FillStyle? = nil, dash: DashStyle? = nil, strokeWidth: Double? = nil, bowing: Double? = nil,
                    startHead: Arrowhead? = nil, endHead: Arrowhead? = nil, rotation: Double? = nil, gridSize: Double? = nil,
                    font: String? = nil, fontSize: Double? = nil, waypoints: [CGPoint]? = nil, hops: Bool? = nil,
                    textColor: RGBA?? = nil, cost: Double? = nil, avoid: Bool? = nil,
                    cornerRadius: Double? = nil, fontWeight: FontWeight? = nil, italic: Bool? = nil,
                    shadow: ShadowStyle? = nil, richText: Bool? = nil,
                    letterSpacing: Double? = nil, textAlign: TextAlign? = nil,
                    midHead: Arrowhead? = nil, midHeadPosition: Double? = nil) {
            self.fillStyle = fillStyle; self.dash = dash; self.strokeWidth = strokeWidth; self.bowing = bowing
            self.startHead = startHead; self.endHead = endHead; self.rotation = rotation; self.gridSize = gridSize
            self.font = font; self.fontSize = fontSize; self.waypoints = waypoints; self.hops = hops
            self.textColor = textColor; self.cost = cost; self.avoid = avoid
            self.cornerRadius = cornerRadius; self.fontWeight = fontWeight; self.italic = italic
            self.shadow = shadow; self.richText = richText
            self.letterSpacing = letterSpacing; self.textAlign = textAlign
            self.midHead = midHead; self.midHeadPosition = midHeadPosition
        }

        /// Sets the font and text size, the part of the look a shape's default size depends on.
        func applyText(to style: inout Style) {
            if let font {
                let name = font.trimmingCharacters(in: .whitespaces)
                style.font = name.isEmpty || name.caseInsensitiveCompare(Fonts.defaultFamily) == .orderedSame
                    ? nil : Fonts.bundledFamily(name) ?? name
            }
            if let fontSize { style.fontSize = min(max(fontSize, 4), 200) }
        }

        func apply(to e: inout Element) {
            applyText(to: &e.style)
            if let fillStyle { e.style.fillStyle = fillStyle }
            if let dash { e.style.dash = dash }
            if let strokeWidth { e.style.strokeWidth = min(max(strokeWidth, 0.5), 24) }
            if let bowing { e.style.bowing = max(0, bowing) }
            if let gridSize { e.style.gridSize = min(max(gridSize, 8), 400) }
            if let textColor, e.kind != .text, e.kind != .note { e.style.textColor = textColor }
            if let cornerRadius, cornerRadius.isFinite { e.style.cornerRadius = cornerRadius > 0 ? min(cornerRadius, 200) : nil }
            if let fontWeight { e.style.fontWeight = fontWeight == .regular ? nil : fontWeight }
            if let italic { e.style.italic = italic ? true : nil }
            if let shadow { e.style.shadow = shadow == .none ? nil : shadow }
            if let richText { e.style.richText = richText ? true : nil }
            if let letterSpacing, letterSpacing.isFinite { e.style.letterSpacing = abs(letterSpacing) > 1e-9 ? min(max(letterSpacing, -4), 24) : nil }
            if let textAlign { e.style.textAlign = textAlign }
            if e.kind == .connector {
                if let startHead { e.connector?.startHead = startHead }
                if let endHead { e.connector?.endHead = endHead }
                if let midHead { e.connector?.midHead = midHead == .none ? nil : midHead }
                if let midHeadPosition, midHeadPosition.isFinite { e.connector?.midHeadPosition = min(max(midHeadPosition, 0.05), 0.95) }
                if let waypoints { e.connector?.waypoints = waypoints.isEmpty ? nil : waypoints.map(Waypoint.init) }
                if let hops { e.connector?.hops = hops ? true : nil }
                if let avoid { e.connector?.avoid = avoid ? true : nil }
                if let cost, cost.isFinite {
                    let c = min(max(cost, 0), 1_000_000)
                    e.connector?.cost = c == 1 ? nil : c
                }
            } else if let rotation {
                let a = (rotation * .pi / 180).truncatingRemainder(dividingBy: 2 * .pi)
                e.rotation = abs(a) < 1e-9 ? nil : a
            }
        }
    }

    // MARK: Primitive edits

    @discardableResult
    public static func addShape(_ doc: inout DottieDocument, kind: ElementKind, frame: CGRect?, at origin: CGPoint,
                                text: String?, fill: RGBA?, stroke: RGBA?, roughness: Double?,
                                look: Look = Look()) throws -> Element {
        guard kind != .connector else { throw OpsError.invalid("Use add_connector for connectors") }
        guard kind != .image else { throw OpsError.invalid("Use add_image for pictures") }
        var style = Style()
        if let fill { style.fill = fill }
        if let stroke { style.stroke = stroke }
        if let roughness { style.roughness = roughness }
        if kind == .text { style.roughness = 0 }
        if kind == .note { style = Note.style(from: style) }
        look.applyText(to: &style)
        let size = frame?.size ?? defaultSize(for: kind, text: text ?? "", fontSize: style.fontSize)
        let f = CGRect(origin: frame?.origin ?? origin, size: size)
        var e = Element(kind: kind, frame: f, style: style, layerID: activeLayerID(&doc), text: text)
        look.apply(to: &e)
        doc.elements.append(e)
        return e
    }

    /// Adds an extension shape generated from `params`, at `frame`, or at `origin` in the default size. The element
    /// keeps the extension's reference, so it can be regenerated when it is edited.
    @discardableResult
    public static func addExtensionShape(_ doc: inout DottieDocument, runtime: ExtensionRuntime, shape: String,
                                         params: [String: ExtensionValue], frame: CGRect?, at origin: CGPoint,
                                         text: String? = nil, fill: RGBA? = nil, stroke: RGBA? = nil,
                                         look: Look = Look()) throws -> Element {
        var style = Style()
        if let fill { style.fill = fill }
        if let stroke { style.stroke = stroke }
        let size = frame?.size ?? CGSize(width: 100, height: 100)
        var e = Element(kind: .path, frame: CGRect(origin: frame?.origin ?? origin, size: size), style: style,
                        layerID: activeLayerID(&doc), text: text)
        let normal = try runtime.normalized(params, shape: shape)
        e.extension = ExtensionRef(id: runtime.manifest.id, shape: shape, version: runtime.manifest.version, params: normal)
        e.apply(try runtime.generate(shape: shape, params: normal, width: size.width, height: size.height))
        look.apply(to: &e)
        doc.elements.append(e)
        return e
    }

    @discardableResult
    public static func addConnector(_ doc: inout DottieDocument, from: UUID, to: UUID, routing: Routing = .straight,
                                    arrow: Bool = true, port: (Port?, Port?) = (nil, nil), portIndex: (Int?, Int?) = (nil, nil),
                                    roughness: Double? = nil, label: String? = nil, look: Look = Look(),
                                    stroke: RGBA? = nil) throws -> Element {
        func shape(_ id: UUID) throws -> Element {
            guard let e = doc.elements.first(where: { $0.id == id }) else { throw OpsError.notFound("No element \(id.uuidString)") }
            guard e.kind != .connector else { throw OpsError.invalid("Connectors can only attach to shapes") }
            return e
        }
        /// An end bound to `id`, pinned to its connection point `index` (an extension shape's `ports`) when given.
        func end(_ id: UUID, _ named: Port?, _ index: Int?) throws -> Endpoint {
            var ep = Endpoint.bound(id, port: named)
            guard let index else { return ep }
            let count = try shape(id).ports?.count ?? 0
            guard (0..<count).contains(index) else {
                throw OpsError.invalid(count == 0 ? "That shape has no numbered connection points; use top, right, bottom or left"
                    : "Connection point \(index) is out of range: that shape has \(count) (0 to \(count - 1))")
            }
            ep.portIndex = index
            return ep
        }
        _ = try shape(from); _ = try shape(to)
        var style = Style()
        if let roughness { style.roughness = roughness }
        if let stroke { style.stroke = stroke }
        let data = ConnectorData(start: try end(from, port.0, portIndex.0), end: try end(to, port.1, portIndex.1),
                                 routing: routing, endArrow: arrow)
        var e = Element(kind: .connector, frame: .zero, style: style, layerID: activeLayerID(&doc), text: label, connector: data)
        // A new elbow goes round the shapes in its way unless told not to.
        if routing == .elbow { e.connector?.avoid = true }
        look.apply(to: &e)
        doc.elements.append(e)
        return e
    }

    /// Places a stencil item with its top-left corner at (`x`, `y`) on the first open layer.
    /// Returns the new element ids and the size it was placed at.
    @discardableResult
    public static func addStencil(_ doc: inout DottieDocument, item: StencilItem, x: Double, y: Double, scale: Double = 1,
                                  keepOriginalColors: Bool = false, roughness: Double? = nil) -> (ids: Set<UUID>, size: CGSize) {
        let k = item.readableScale * max(0.05, scale)
        let size = CGSize(width: item.width * k, height: item.height * k)
        let layer = doc.layers.first { !$0.locked && $0.visible }?.id ?? doc.layers[0].id
        let art = item.placed(keepOriginalColors: keepOriginalColors, roughness: roughness ?? Style().roughness, scale: k)
        let ids = doc.insert(art, size: size, center: CGPoint(x: x + size.width / 2, y: y + size.height / 2), layerID: layer,
                             symbols: item.symbols ?? [])
        return (ids, size)
    }

    public static func update(_ doc: inout DottieDocument, id: UUID, text: String?? = nil, x: Double? = nil, y: Double? = nil,
                              width: Double? = nil, height: Double? = nil, fill: RGBA? = nil, stroke: RGBA? = nil,
                              roughness: Double? = nil, routing: Routing? = nil, look: Look = Look(),
                              link: UUID?? = nil, url: String?? = nil, anchor: String?? = nil, click: ClickAction?? = nil,
                              hover: HoverLook?? = nil, otherPages: [DottieDocument] = []) throws {
        guard let i = doc.elements.firstIndex(where: { $0.id == id }) else { throw OpsError.notFound("No element \(id.uuidString)") }
        if let anchor { doc.elements[i].anchor = anchor.flatMap { $0.isEmpty ? nil : $0 } }
        if doc.elements[i].kind == .symbol, (hover ?? nil) != nil {
            throw OpsError.invalid("A symbol's copy takes no hover colors; make the symbol a button and draw its over state")
        }
        if let click { doc.elements[i].click = click.flatMap { $0.isEmpty ? nil : $0 } }
        if let hover { doc.elements[i].hover = hover.flatMap { $0.isEmpty ? nil : $0 } }
        if let link { try doc.setLink([id], to: link, otherPages: otherPages) }
        if let url { try doc.setURL([id], to: url) }
        if let text { doc.elements[i].text = text }
        if doc.elements[i].kind != .connector {
            if let x { doc.elements[i].x = x }
            if let y { doc.elements[i].y = y }
            if let width { doc.elements[i].width = max(1, width) }
            if let height { doc.elements[i].height = max(1, height) }
        }
        if let fill { doc.elements[i].style.fill = fill }
        if let stroke { // recolors the label too, as in Excalidraw, unless `look` gives it its own color
            doc.elements[i].style.stroke = stroke
            doc.elements[i].style.textColor = nil
        }
        if let roughness { doc.elements[i].style.roughness = roughness }
        if let routing { doc.elements[i].connector?.setRouting(routing) }
        look.apply(to: &doc.elements[i])
    }

    public static func delete(_ doc: inout DottieDocument, id: UUID) throws {
        guard doc.elements.contains(where: { $0.id == id }) else { throw OpsError.notFound("No element \(id.uuidString)") }
        doc.remove([id])
    }

    // MARK: Bulk build

    /// A container `build` lays out its nodes in (ADR 0006): `nodes` are node keys, `parent` another cluster's key.
    public struct ClusterSpec: Sendable {
        public var key: String
        public var title: String?
        public var nodes: [String]
        public var parent: String?
        public var lanes: LaneDirection?
        public init(key: String, title: String? = nil, nodes: [String] = [], parent: String? = nil, lanes: LaneDirection? = nil) {
            self.key = key; self.title = title; self.nodes = nodes; self.parent = parent; self.lanes = lanes
        }
    }

    /// Adds nodes and edges as one laid-out block placed below existing content, in `clusters` (containers) when
    /// given. Returns key -> element id.
    @discardableResult
    public static func build(_ doc: inout DottieDocument, nodes: [NodeSpec], edges: [EdgeSpec],
                             direction: LayoutDirection = .topToBottom, roughness: Double = 1,
                             defaultRouting: Routing = .elbow, font: String? = nil,
                             clusters: [ClusterSpec] = []) throws -> [String: UUID] {
        let text = Look(font: font)
        var seen = Set<String>()
        for n in nodes {
            guard n.kind != .image, n.kind != .connector else { throw OpsError.invalid("Node '\(n.key)' cannot be a \(n.kind.rawValue)") }
            guard !n.key.isEmpty else { throw OpsError.invalid("Node key must not be empty") }
            guard seen.insert(n.key).inserted else { throw OpsError.invalid("Duplicate node key '\(n.key)'") }
        }
        // An edge can end at a cluster too: its container.
        let clusterKeys = Set(clusters.map(\.key))
        for e in edges where !(seen.contains(e.from) || clusterKeys.contains(e.from)) || !(seen.contains(e.to) || clusterKeys.contains(e.to)) {
            throw OpsError.invalid("Edge \(e.from) -> \(e.to) references an unknown node or cluster key")
        }
        let whens = try edges.map { try $0.when.flatMap { try PageState.checked($0) } }

        let top = doc.elements.isEmpty ? 40 : Exporter.bounds(of: doc, padding: 0).maxY + 80
        let layerID = activeLayerID(&doc)
        var ids: [String: UUID] = [:]
        var added: [Element] = []
        for n in nodes {
            var style = Style()
            style.roughness = roughness
            if let f = n.fill { style.fill = f }
            if n.kind == .note { style = Note.style(from: style) }
            text.applyText(to: &style)
            let auto = defaultSize(for: n.kind, text: n.text, fontSize: style.fontSize)
            let size = CGSize(width: n.width ?? auto.width, height: n.height ?? auto.height)
            let e = Element(kind: n.kind, frame: CGRect(origin: .zero, size: size), style: style, layerID: layerID,
                            text: n.text.isEmpty ? nil : n.text)
            ids[n.key] = e.id
            added.append(e)
        }
        var tmp = DottieDocument(layers: doc.layers, elements: added)
        let clusterIDs = Dictionary(clusters.map { ($0.key, UUID()) }, uniquingKeysWith: { a, _ in a })
        for (k, id) in clusterIDs where ids[k] == nil { ids[k] = id }
        let looks = edges.map { edge -> Look in var l = edge.look; l.font = l.font ?? font; return l }
        let laid = edges.enumerated().map { k, edge in
            Layout.Edge(from: ids[edge.from]!, to: ids[edge.to]!, label: labelSize(edge.label, look: looks[k], layerID: layerID))
        }
        let lanes: [Layout.Lane?]
        if clusters.isEmpty {
            lanes = Layout.layered(&tmp, edges: laid, direction: direction)
        } else {
            // Each cluster laid out on its own, then as one block among its parent's; edges between clusters go
            // round the boxes in their way instead of through lanes.
            try layOutClusters(&tmp, clusters: clusters, clusterIDs: clusterIDs, nodeIDs: ids, edges: laid, direction: direction,
                               roughness: roughness, layerID: layerID)
            lanes = edges.map { _ in nil }
        }
        var origin = Exporter.bounds(of: tmp, padding: 0).origin
        if tmp.elements.isEmpty { origin = .zero }
        let shift = CGPoint(x: 40 - origin.x, y: top - origin.y)
        for var e in tmp.elements {
            e.x += shift.x; e.y += shift.y
            doc.elements.append(e)
        }
        if !clusters.isEmpty {
            doc.fitContainers()
            doc.keepContainersBehind()
        }
        let pairs = Set(laid.map { [$0.from, $0.to] })
        for (k, edge) in edges.enumerated() {
            // Ports follow the flow direction so laid-out diagrams read as clean flowcharts, and an edge that skips
            // ranks runs through its lane between them (see Layout.layered).
            let routing = edge.routing ?? defaultRouting
            var ports: (Port?, Port?) = direction == .topToBottom ? (.bottom, .top) : (.right, .left)
            var bends: [CGPoint] = []
            if let lane = lanes[k] {
                let r = Layout.route(lane, routing: routing, direction: direction, twin: pairs.contains([laid[k].to, laid[k].from]))
                ports = (r.0, r.1)
                bends = r.2.map { CGPoint(x: $0.x + shift.x, y: $0.y + shift.y) }
            }
            let c = try addConnector(&doc, from: ids[edge.from]!, to: ids[edge.to]!, routing: routing,
                                     arrow: edge.arrow, port: ports, roughness: roughness, label: edge.label, look: looks[k])
            if let i = doc.elements.lastIndex(where: { $0.id == c.id }) {
                // The layout has routed it, lanes and labels and all: it goes round shapes only when asked to.
                // Between clusters there are no lanes, so an elbow goes round the boxes in its way.
                if looks[k].avoid != true && (clusters.isEmpty || looks[k].avoid == false) { doc.elements[i].connector?.avoid = nil }
                if !bends.isEmpty { doc.elements[i].connector?.waypoints = bends.map { Waypoint($0) } }
                if let stroke = edge.stroke { doc.elements[i].style.stroke = stroke }
                doc.elements[i].when = whens[k]
            }
        }
        return ids
    }

    /// Lays `doc`'s nodes out in their clusters, innermost first: each cluster's members and child clusters are laid
    /// out as a graph of their own (child clusters as blocks of their size), and an edge counts at the level where
    /// its ends are in different blocks. The clusters become containers, added to `doc` before their contents.
    private static func layOutClusters(_ doc: inout DottieDocument, clusters: [ClusterSpec], clusterIDs: [String: UUID],
                                       nodeIDs: [String: UUID], edges: [Layout.Edge], direction: LayoutDirection,
                                       roughness: Double, layerID: UUID) throws {
        var byKey: [String: ClusterSpec] = [:], nodeIn: [UUID: String] = [:]
        for c in clusters {
            guard !c.key.isEmpty, byKey[c.key] == nil, nodeIDs[c.key] == clusterIDs[c.key] else {
                throw OpsError.invalid("Cluster key '\(c.key)' is empty, repeated or a node's key")
            }
            byKey[c.key] = c
        }
        for c in clusters {
            if let p = c.parent, byKey[p] == nil { throw OpsError.invalid("Cluster '\(c.key)' has an unknown parent '\(p)'") }
            var seen: Set<String> = [c.key], at = c.parent
            while let p = at { guard seen.insert(p).inserted else { throw OpsError.invalid("Cluster '\(c.key)' is inside itself") }; at = byKey[p]?.parent }
            for n in c.nodes {
                guard let id = nodeIDs[n] else { throw OpsError.invalid("Cluster '\(c.key)' names an unknown node '\(n)'") }
                if let other = nodeIn[id] { throw OpsError.invalid("Node '\(n)' is in two clusters, '\(other)' and '\(c.key)'") }
                nodeIn[id] = c.key
            }
        }
        // The containers, styled as add_container makes them.
        var boxes: [String: Element] = [:]
        for c in clusters {
            var style = Style()
            style.fill = RGBA(r: 0.5, g: 0.55, b: 0.65, a: 0.08); style.strokeWidth = 1.5; style.fontSize = 16; style.roughness = roughness
            var e = Element(id: clusterIDs[c.key]!, kind: .rectangle, frame: .zero, style: style, layerID: layerID,
                            text: c.title.flatMap { $0.isEmpty ? nil : $0 })
            e.container = ContainerData(lanes: c.lanes)
            boxes[c.key] = e
        }
        for c in clusters { boxes[c.key]!.containerID = c.parent.flatMap { boxes[$0]?.id } }
        let nodes = Dictionary(doc.elements.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let keyOf = Dictionary(clusterIDs.map { ($1, $0) }, uniquingKeysWith: { a, _ in a })
        // The block at level `level` (nil: the page) holding node or container `id`, if it is inside that level.
        func block(_ id: UUID, at level: String?) -> UUID? {
            var at = keyOf[id].map { byKey[$0]?.parent } ?? nodeIn[id], child: String? = nil
            if at == level { return id }
            while let k = at {
                if byKey[k]?.parent == level { child = k; break }
                at = byKey[k]?.parent
            }
            return child.flatMap { boxes[$0]?.id }
        }
        let pad = DottieDocument.containerPadding
        // Frames relative to the level's own top left.
        func lay(_ level: String?) -> (frames: [UUID: CGRect], size: CGSize) {
            let kids = clusters.filter { $0.parent == level }.map(\.key)
            var inner: [String: (frames: [UUID: CGRect], size: CGSize)] = [:]
            for k in kids { inner[k] = lay(k) }
            var items: [Element] = doc.elements.filter { nodeIn[$0.id] == level && nodes[$0.id] != nil }
            for k in kids {
                var b = boxes[k]!
                b.frame = CGRect(origin: .zero, size: inner[k]!.size)
                items.append(b)
            }
            var level_doc = DottieDocument(layers: doc.layers, elements: items)
            if let level, byKey[level]?.lanes != nil {
                // A swimlane's lanes, one after another; fitting stretches them across it.
                var at = 0.0
                for i in level_doc.elements.indices {
                    if byKey[level]?.lanes == .rows { level_doc.elements[i].y = at; at += level_doc.elements[i].height }
                    else { level_doc.elements[i].x = at; at += level_doc.elements[i].width }
                }
            } else {
                var seen = Set<[UUID]>()
                let here = edges.compactMap { e -> Layout.Edge? in
                    guard let a = block(e.from, at: level), let b = block(e.to, at: level), a != b, seen.insert([a, b]).inserted else { return nil }
                    return Layout.Edge(from: a, to: b, label: e.label)
                }
                _ = Layout.layered(&level_doc, edges: here, direction: direction)
            }
            let bounds = level_doc.elements.map(\.frame).reduce(CGRect.null) { $0.union($1) }
            let band = level.map { DottieDocument.titleBand(boxes[$0]!) } ?? 0
            let inset = level == nil ? CGPoint.zero : CGPoint(x: pad, y: pad + band)
            let lanesHere = level.flatMap { byKey[$0]?.lanes } != nil
            let offset = CGPoint(x: inset.x - (bounds.isNull ? 0 : bounds.minX) - (lanesHere ? pad : 0),
                                 y: inset.y - (bounds.isNull ? 0 : bounds.minY) - (lanesHere ? pad : 0))
            var frames: [UUID: CGRect] = [:]
            for e in level_doc.elements {
                let f = e.frame.offsetBy(dx: offset.x, dy: offset.y)
                frames[e.id] = f
                if let k = kids.first(where: { boxes[$0]?.id == e.id }) {
                    for (id, g) in inner[k]!.frames { frames[id] = g.offsetBy(dx: f.minX, dy: f.minY) }
                }
            }
            let size = bounds.isNull ? CGSize(width: 120, height: 80)
                : CGSize(width: bounds.width + (lanesHere ? 0 : 2 * pad), height: bounds.height + band + (lanesHere ? 0 : 2 * pad))
            return (frames, size)
        }
        let placed = lay(nil).frames
        // Containers first, outermost first, so each is behind what it holds; then the nodes.
        func depth(_ k: String) -> Int { var d = 0, at = byKey[k]?.parent; while let p = at { d += 1; at = byKey[p]?.parent }; return d }
        var out: [Element] = clusters.map(\.key).sorted { depth($0) < depth($1) }.compactMap { k in
            guard var b = boxes[k], let f = placed[b.id] else { return nil }
            b.frame = f
            return b
        }
        for var e in doc.elements {
            if let f = placed[e.id] { e.frame = f }
            e.containerID = nodeIn[e.id].flatMap { boxes[$0]?.id }
            out.append(e)
        }
        doc.elements = out
    }

    /// The size a connector label `text` takes with `look` (nil for no label), for making room for it.
    private static func labelSize(_ text: String?, look: Look, layerID: UUID) -> CGSize? {
        guard let text, !text.isEmpty else { return nil }
        var probe = Element(kind: .connector, frame: .zero, layerID: layerID, text: text)
        look.apply(to: &probe)
        return Renderer.labelSize(for: probe)
    }

    public enum LayoutMode: String, CaseIterable, Codable, Sendable {
        case layered
        case tidy
        case grid
        case row
        case column
        case comparison
        case radial
    }

    public enum ArrangeOp: String, CaseIterable, Codable, Sendable {
        case alignLeft = "align_left"
        case alignCenterX = "align_center_x"
        case alignRight = "align_right"
        case alignTop = "align_top"
        case alignCenterY = "align_center_y"
        case alignBottom = "align_bottom"
        case distributeHorizontal = "distribute_horizontal"
        case distributeVertical = "distribute_vertical"
        case matchWidth = "match_width"
        case matchHeight = "match_height"
        case matchSize = "match_size"
        case fitText = "fit_text"
        case reroute
    }

    /// Re-lays out shapes on `doc` (all shapes, a subset `ids`, or the children of `containerID`) using `mode`.
    ///
    /// - `layered`: Sugiyama-lite ranked layout along existing connectors; container-aware when laying out the whole page.
    /// - `tidy`: minimal-displacement overlap/spacing relaxation + near-alignment snap that preserves manual structure.
    /// - `grid`, `row`, `column`: uniform alignment and spacing for non-graph collections.
    /// - `comparison`: balanced 2-column A vs B layout.
    /// - `radial`: hub-and-spoke layout placing the highest-degree (or first) shape at the center.
    public static func autoLayout(_ doc: inout DottieDocument, direction: LayoutDirection = .topToBottom,
                                  mode: LayoutMode = .layered, rankGap: Double = 90, nodeGap: Double = 50,
                                  ids: [UUID]? = nil, containerID: UUID? = nil, columns: Int? = nil,
                                  fitText: Bool = false) {
        let scopeSet: Set<UUID>? = {
            if let ids, !ids.isEmpty { return Set(ids) }
            if let cid = containerID { return Set(doc.children(of: cid).map(\.id)) }
            return nil
        }()
        if fitText {
            LayoutCritique.fitText(&doc, ids: scopeSet)
        }

        switch mode {
        case .layered:
            if let scope = scopeSet {
                layoutLayeredSubset(&doc, scope: scope, direction: direction, rankGap: rankGap, nodeGap: nodeGap)
            } else if doc.elements.contains(where: \.isContainer) {
                layoutLayeredWithContainers(&doc, direction: direction, rankGap: rankGap, nodeGap: nodeGap)
            } else {
                layoutLayeredFlat(&doc, direction: direction, rankGap: rankGap, nodeGap: nodeGap)
            }
        case .tidy:
            LayoutCritique.fix(&doc, fixes: [.reconcileContainers, .rebind, .snapAlign, .deoverlap, .increaseSpacing, .avoidObstacles, .enableHops])
        case .grid:
            layoutGrid(&doc, scope: scopeSet, columns: columns, colGap: nodeGap, rowGap: rankGap)
        case .row:
            layoutLine(&doc, scope: scopeSet, horizontal: true, gap: nodeGap)
        case .column:
            layoutLine(&doc, scope: scopeSet, horizontal: false, gap: rankGap)
        case .comparison:
            layoutGrid(&doc, scope: scopeSet, columns: 2, colGap: max(nodeGap, 60), rowGap: max(rankGap * 0.5, 32))
        case .radial:
            layoutRadial(&doc, scope: scopeSet, gap: max(nodeGap, 60))
        }

        if doc.elements.contains(where: \.isContainer) {
            doc = doc.reconcilingContainers(from: nil)
        }
    }

    private static func layoutLayeredFlat(_ doc: inout DottieDocument, direction: LayoutDirection, rankGap: Double, nodeGap: Double) {
        let connectors = doc.elements.indices.filter {
            doc.elements[$0].connector?.start.elementID != nil && doc.elements[$0].connector?.end.elementID != nil
        }
        let laid = connectors.map { i -> Layout.Edge in
            let e = doc.elements[i]
            return Layout.Edge(from: e.connector!.start.elementID!, to: e.connector!.end.elementID!,
                               label: (e.text ?? "").isEmpty ? nil : Renderer.labelSize(for: e))
        }
        let lanes = Layout.layered(&doc, edges: laid, direction: direction, rankGap: rankGap, nodeGap: nodeGap)
        for i in doc.elements.indices where doc.elements[i].connector?.waypoints != nil { doc.elements[i].connector?.waypoints = nil }
        let pairs = Set(laid.map { [$0.from, $0.to] })
        for (k, i) in connectors.enumerated() {
            guard let lane = lanes[k], var c = doc.elements[i].connector else { continue }
            let r = Layout.route(lane, routing: c.routing, direction: direction, twin: pairs.contains([laid[k].to, laid[k].from]))
            if c.start.portIndex == nil { c.start.port = r.0 }
            if c.end.portIndex == nil { c.end.port = r.1 }
            c.waypoints = r.2.isEmpty ? nil : r.2.map { Waypoint($0) }
            doc.elements[i].connector = c
        }
    }

    private static func layoutLayeredSubset(_ doc: inout DottieDocument, scope: Set<UUID>, direction: LayoutDirection,
                                            rankGap: Double, nodeGap: Double) {
        let indices = doc.elements.indices.filter { scope.contains(doc.elements[$0].id) && doc.elements[$0].kind != .connector }
        guard !indices.isEmpty else { return }
        let origin = indices.dropFirst().reduce(doc.elements[indices[0]].frame) { $0.union(doc.elements[$1].frame) }.origin
        var sub = DottieDocument(name: doc.name, layers: doc.layers, elements: indices.map { doc.elements[$0] })
        let internalConnectors = doc.elements.indices.filter {
            guard let c = doc.elements[$0].connector,
                  let a = c.start.elementID, let b = c.end.elementID else { return false }
            return scope.contains(a) && scope.contains(b)
        }
        let edges = internalConnectors.map { i -> Layout.Edge in
            let e = doc.elements[i]
            return Layout.Edge(from: e.connector!.start.elementID!, to: e.connector!.end.elementID!,
                               label: (e.text ?? "").isEmpty ? nil : Renderer.labelSize(for: e))
        }
        let lanes = Layout.layered(&sub, edges: edges, direction: direction, rankGap: rankGap, nodeGap: nodeGap)
        let newBounds = sub.elements.dropFirst().reduce(sub.elements[0].frame) { $0.union($1.frame) }
        let dx = origin.x - newBounds.minX, dy = origin.y - newBounds.minY
        var placed: [UUID: CGRect] = [:]
        for e in sub.elements { placed[e.id] = e.frame.offsetBy(dx: dx, dy: dy) }
        for i in indices {
            if let f = placed[doc.elements[i].id] { doc.elements[i].frame = f }
        }
        let pairs = Set(edges.map { [$0.from, $0.to] })
        for (k, i) in internalConnectors.enumerated() {
            guard let lane = lanes[k], var c = doc.elements[i].connector else { continue }
            let r = Layout.route(lane, routing: c.routing, direction: direction, twin: pairs.contains([edges[k].to, edges[k].from]))
            if c.start.portIndex == nil { c.start.port = r.0 }
            if c.end.portIndex == nil { c.end.port = r.1 }
            c.waypoints = r.2.isEmpty ? nil : r.2.map { Waypoint(CGPoint(x: $0.x + dx, y: $0.y + dy)) }
            doc.elements[i].connector = c
        }
    }

    private static func layoutLayeredWithContainers(_ doc: inout DottieDocument, direction: LayoutDirection,
                                                    rankGap: Double, nodeGap: Double) {
        // Depth of each container (deepest first so inner containers fit before outer ones).
        let byID = doc.elementIndex
        func depth(_ id: UUID) -> Int {
            var d = 0, cur = byID[id]?.containerID
            while let p = cur { d += 1; cur = byID[p]?.containerID }
            return d
        }
        let containers = doc.elements.filter(\.isContainer).sorted { depth($0.id) > depth($1.id) }
        for c in containers {
            let childIDs = Set(doc.children(of: c.id).map(\.id))
            guard !childIDs.isEmpty else { continue }
            layoutLayeredSubset(&doc, scope: childIDs, direction: direction, rankGap: rankGap, nodeGap: nodeGap)
            doc = doc.reconcilingContainers(from: nil)
        }
        // Now lay out top-level elements (containers + unparented shapes), translating descendants when a container moves.
        let topIDs = Set(doc.elements.filter { $0.containerID == nil && $0.kind != .connector }.map(\.id))
        guard topIDs.count >= 2 else { return }
        let oldFrames = Dictionary(uniqueKeysWithValues: doc.elements.filter { topIDs.contains($0.id) }.map { ($0.id, $0.frame) })
        // Map any descendant ID up to its top-level ancestor for cross-container edges.
        let freshIndex = doc.elementIndex
        func topAncestor(_ id: UUID) -> UUID? {
            var cur = id
            while let p = freshIndex[cur]?.containerID { cur = p }
            return topIDs.contains(cur) ? cur : nil
        }
        var sub = DottieDocument(name: doc.name, layers: doc.layers,
                                 elements: doc.elements.filter { topIDs.contains($0.id) })
        var edges: [Layout.Edge] = []
        for e in doc.elements where e.kind == .connector {
            guard let a = e.connector?.start.elementID.flatMap(topAncestor),
                  let b = e.connector?.end.elementID.flatMap(topAncestor), a != b else { continue }
            edges.append(Layout.Edge(from: a, to: b, label: (e.text ?? "").isEmpty ? nil : Renderer.labelSize(for: e)))
        }
        Layout.layered(&sub, edges: edges, direction: direction, rankGap: rankGap, nodeGap: nodeGap)
        for moved in sub.elements {
            guard let old = oldFrames[moved.id] else { continue }
            let dx = moved.frame.minX - old.minX, dy = moved.frame.minY - old.minY
            guard abs(dx) > 0.01 || abs(dy) > 0.01 else { continue }
            let desc = doc.descendants(of: moved.id)
            for i in doc.elements.indices {
                if doc.elements[i].id == moved.id || desc.contains(doc.elements[i].id) {
                    doc.elements[i].x += dx
                    doc.elements[i].y += dy
                }
            }
        }
        // Reroute cross-container connectors cleanly after containers moved.
        rerouteConnectors(&doc, scope: nil)
    }

    private static func targetShapeIndices(in doc: DottieDocument, scope: Set<UUID>?) -> [Int] {
        doc.elements.indices.filter { i in
            let e = doc.elements[i]
            guard e.kind != .connector && e.kind != .freehand else { return false }
            if let scope { return scope.contains(e.id) }
            return e.containerID == nil
        }
    }

    private static func layoutGrid(_ doc: inout DottieDocument, scope: Set<UUID>?, columns: Int?, colGap: Double, rowGap: Double) {
        let indices = targetShapeIndices(in: doc, scope: scope)
        guard !indices.isEmpty else { return }
        let origin = indices.dropFirst().reduce(doc.elements[indices[0]].frame) { $0.union(doc.elements[$1].frame) }.origin
        let cols = max(1, columns ?? Int(ceil(sqrt(Double(indices.count)))))
        let rows = (indices.count + cols - 1) / cols
        var colW = [Double](repeating: 0, count: cols)
        var rowH = [Double](repeating: 0, count: rows)
        for (k, i) in indices.enumerated() {
            let r = k / cols, c = k % cols
            colW[c] = max(colW[c], doc.elements[i].width)
            rowH[r] = max(rowH[r], doc.elements[i].height)
        }
        var colX = [Double](repeating: origin.x, count: cols)
        for c in 1..<cols { colX[c] = colX[c - 1] + colW[c - 1] + colGap }
        var rowY = [Double](repeating: origin.y, count: rows)
        for r in 1..<rows { rowY[r] = rowY[r - 1] + rowH[r - 1] + rowGap }
        for (k, i) in indices.enumerated() {
            let r = k / cols, c = k % cols
            let dx = (colX[c] + (colW[c] - doc.elements[i].width) / 2).rounded() - doc.elements[i].x
            let dy = (rowY[r] + (rowH[r] - doc.elements[i].height) / 2).rounded() - doc.elements[i].y
            moveWithDescendants(&doc, rootIndex: i, dx: dx, dy: dy)
        }
    }

    private static func layoutLine(_ doc: inout DottieDocument, scope: Set<UUID>?, horizontal: Bool, gap: Double) {
        let indices = targetShapeIndices(in: doc, scope: scope)
        guard indices.count >= 2 else { return }
        let sorted = indices.sorted { horizontal ? doc.elements[$0].frame.minX < doc.elements[$1].frame.minX : doc.elements[$0].frame.minY < doc.elements[$1].frame.minY }
        let anchorCross = horizontal
            ? (sorted.map { doc.elements[$0].frame.midY }.reduce(0, +) / Double(sorted.count)).rounded()
            : (sorted.map { doc.elements[$0].frame.midX }.reduce(0, +) / Double(sorted.count)).rounded()
        var cursor = horizontal ? doc.elements[sorted[0]].frame.minX : doc.elements[sorted[0]].frame.minY
        for i in sorted {
            let e = doc.elements[i]
            let newX = horizontal ? cursor : (anchorCross - e.width / 2).rounded()
            let newY = horizontal ? (anchorCross - e.height / 2).rounded() : cursor
            moveWithDescendants(&doc, rootIndex: i, dx: newX - e.x, dy: newY - e.y)
            cursor += (horizontal ? e.width : e.height) + gap
        }
    }

    private static func layoutRadial(_ doc: inout DottieDocument, scope: Set<UUID>?, gap: Double) {
        let indices = targetShapeIndices(in: doc, scope: scope)
        guard indices.count >= 2 else { return }
        // Pick highest-degree node in scope as hub (ties go to first element).
        let idSet = Set(indices.map { doc.elements[$0].id })
        var degree: [UUID: Int] = [:]
        for e in doc.elements where e.kind == .connector {
            if let a = e.connector?.start.elementID, idSet.contains(a) { degree[a, default: 0] += 1 }
            if let b = e.connector?.end.elementID, idSet.contains(b) { degree[b, default: 0] += 1 }
        }
        let hubIdx = indices.max { (degree[doc.elements[$0].id] ?? 0) < (degree[doc.elements[$1].id] ?? 0) } ?? indices[0]
        let satellites = indices.filter { $0 != hubIdx }
        let hub = doc.elements[hubIdx]
        let cx = hub.frame.midX, cy = hub.frame.midY
        let maxSatDim = satellites.map { hypot(doc.elements[$0].width, doc.elements[$0].height) / 2 }.max() ?? 60
        let hubRad = hypot(hub.width, hub.height) / 2
        let minCircumference = Double(satellites.count) * (maxSatDim * 2 + gap * 0.6)
        let radius = max(hubRad + maxSatDim + gap, minCircumference / (2 * .pi))
        for (k, i) in satellites.enumerated() {
            let angle = -Double.pi / 2 + 2 * Double.pi * Double(k) / Double(satellites.count)
            let targetX = (cx + radius * cos(angle) - doc.elements[i].width / 2).rounded()
            let targetY = (cy + radius * sin(angle) - doc.elements[i].height / 2).rounded()
            moveWithDescendants(&doc, rootIndex: i, dx: targetX - doc.elements[i].x, dy: targetY - doc.elements[i].y)
        }
        rerouteConnectors(&doc, scope: idSet)
    }

    private static func moveWithDescendants(_ doc: inout DottieDocument, rootIndex: Int, dx: Double, dy: Double) {
        guard abs(dx) > 0.01 || abs(dy) > 0.01 else { return }
        let rootID = doc.elements[rootIndex].id
        let desc = doc.elements[rootIndex].isContainer ? doc.descendants(of: rootID) : []
        doc.elements[rootIndex].x += dx
        doc.elements[rootIndex].y += dy
        if !desc.isEmpty {
            for i in doc.elements.indices where desc.contains(doc.elements[i].id) {
                doc.elements[i].x += dx
                doc.elements[i].y += dy
            }
        }
    }

    /// Surgical layout polish on `ids` (align, distribute, match size, fit text, or reroute connectors).
    /// Returns the IDs of elements that changed.
    @discardableResult
    public static func arrange(_ doc: inout DottieDocument, op: ArrangeOp, ids: [UUID], gap: Double? = nil) throws -> [UUID] {
        let idSet = Set(ids)
        if op == .fitText {
            let changed = LayoutCritique.fitText(&doc, ids: idSet.isEmpty ? nil : idSet)
            if !changed.isEmpty && doc.elements.contains(where: \.isContainer) {
                doc = doc.reconcilingContainers(from: nil)
            }
            return changed
        }
        if op == .reroute {
            return rerouteConnectors(&doc, scope: idSet.isEmpty ? nil : idSet)
        }

        let indices = doc.elements.indices.filter { idSet.contains(doc.elements[$0].id) && doc.elements[$0].kind != .connector }
        guard indices.count >= 2 else {
            throw OpsError.invalid("'\(op.rawValue)' needs at least 2 shape ids")
        }
        var changed: [UUID] = []
        let frames = indices.map { doc.elements[$0].frame }

        switch op {
        case .alignLeft:
            let target = frames.map(\.minX).min()!
            for i in indices where abs(doc.elements[i].x - target) > 0.1 {
                moveWithDescendants(&doc, rootIndex: i, dx: target - doc.elements[i].x, dy: 0)
                changed.append(doc.elements[i].id)
            }
        case .alignRight:
            let target = frames.map(\.maxX).max()!
            for i in indices where abs(doc.elements[i].frame.maxX - target) > 0.1 {
                moveWithDescendants(&doc, rootIndex: i, dx: target - doc.elements[i].frame.maxX, dy: 0)
                changed.append(doc.elements[i].id)
            }
        case .alignCenterX:
            let target = (frames.map(\.midX).reduce(0, +) / Double(frames.count)).rounded()
            for i in indices where abs(doc.elements[i].frame.midX - target) > 0.1 {
                moveWithDescendants(&doc, rootIndex: i, dx: target - doc.elements[i].frame.midX, dy: 0)
                changed.append(doc.elements[i].id)
            }
        case .alignTop:
            let target = frames.map(\.minY).min()!
            for i in indices where abs(doc.elements[i].y - target) > 0.1 {
                moveWithDescendants(&doc, rootIndex: i, dx: 0, dy: target - doc.elements[i].y)
                changed.append(doc.elements[i].id)
            }
        case .alignBottom:
            let target = frames.map(\.maxY).max()!
            for i in indices where abs(doc.elements[i].frame.maxY - target) > 0.1 {
                moveWithDescendants(&doc, rootIndex: i, dx: 0, dy: target - doc.elements[i].frame.maxY)
                changed.append(doc.elements[i].id)
            }
        case .alignCenterY:
            let target = (frames.map(\.midY).reduce(0, +) / Double(frames.count)).rounded()
            for i in indices where abs(doc.elements[i].frame.midY - target) > 0.1 {
                moveWithDescendants(&doc, rootIndex: i, dx: 0, dy: target - doc.elements[i].frame.midY)
                changed.append(doc.elements[i].id)
            }
        case .distributeHorizontal:
            let sorted = indices.sorted { doc.elements[$0].frame.minX < doc.elements[$1].frame.minX }
            let step: Double
            if let gap {
                step = gap
            } else {
                guard sorted.count >= 3 else { throw OpsError.invalid("distribute_horizontal without 'gap' needs at least 3 shapes") }
                let span = doc.elements[sorted.last!].frame.maxX - doc.elements[sorted.first!].frame.minX
                let totalW = sorted.map { doc.elements[$0].width }.reduce(0, +)
                step = (span - totalW) / Double(sorted.count - 1)
            }
            var cursor = doc.elements[sorted[0]].frame.minX
            for i in sorted {
                let dx = cursor.rounded() - doc.elements[i].x
                if abs(dx) > 0.1 {
                    moveWithDescendants(&doc, rootIndex: i, dx: dx, dy: 0)
                    changed.append(doc.elements[i].id)
                }
                cursor += doc.elements[i].width + step
            }
        case .distributeVertical:
            let sorted = indices.sorted { doc.elements[$0].frame.minY < doc.elements[$1].frame.minY }
            let step: Double
            if let gap {
                step = gap
            } else {
                guard sorted.count >= 3 else { throw OpsError.invalid("distribute_vertical without 'gap' needs at least 3 shapes") }
                let span = doc.elements[sorted.last!].frame.maxY - doc.elements[sorted.first!].frame.minY
                let totalH = sorted.map { doc.elements[$0].height }.reduce(0, +)
                step = (span - totalH) / Double(sorted.count - 1)
            }
            var cursor = doc.elements[sorted[0]].frame.minY
            for i in sorted {
                let dy = cursor.rounded() - doc.elements[i].y
                if abs(dy) > 0.1 {
                    moveWithDescendants(&doc, rootIndex: i, dx: 0, dy: dy)
                    changed.append(doc.elements[i].id)
                }
                cursor += doc.elements[i].height + step
            }
        case .matchWidth:
            let target = frames.map(\.width).max()!
            for i in indices where abs(doc.elements[i].width - target) > 0.1 {
                let cx = doc.elements[i].frame.midX
                doc.elements[i].width = target
                doc.elements[i].x = (cx - target / 2).rounded()
                changed.append(doc.elements[i].id)
            }
        case .matchHeight:
            let target = frames.map(\.height).max()!
            for i in indices where abs(doc.elements[i].height - target) > 0.1 {
                let cy = doc.elements[i].frame.midY
                doc.elements[i].height = target
                doc.elements[i].y = (cy - target / 2).rounded()
                changed.append(doc.elements[i].id)
            }
        case .matchSize:
            let w = frames.map(\.width).max()!, h = frames.map(\.height).max()!
            for i in indices where abs(doc.elements[i].width - w) > 0.1 || abs(doc.elements[i].height - h) > 0.1 {
                let cx = doc.elements[i].frame.midX, cy = doc.elements[i].frame.midY
                doc.elements[i].width = w; doc.elements[i].height = h
                doc.elements[i].x = (cx - w / 2).rounded(); doc.elements[i].y = (cy - h / 2).rounded()
                changed.append(doc.elements[i].id)
            }
        case .fitText, .reroute:
            break
        }
        if !changed.isEmpty && doc.elements.contains(where: \.isContainer) {
            doc = doc.reconcilingContainers(from: nil)
        }
        return changed
    }

    /// Re-picks optimal facing ports and enables obstacle avoidance on connectors touching `scope` (or all connectors).
    @discardableResult
    private static func rerouteConnectors(_ doc: inout DottieDocument, scope: Set<UUID>?) -> [UUID] {
        let index = doc.elementIndex
        var changed: [UUID] = []
        for i in doc.elements.indices {
            guard doc.elements[i].kind == .connector, var c = doc.elements[i].connector else { continue }
            guard let aID = c.start.elementID, let bID = c.end.elementID,
                  let a = index[aID], let b = index[bID] else { continue }
            if let scope, !scope.contains(doc.elements[i].id) && !scope.contains(aID) && !scope.contains(bID) { continue }
            let dx = b.frame.midX - a.frame.midX, dy = b.frame.midY - a.frame.midY
            let (pStart, pEnd): (Port, Port) = abs(dx) >= abs(dy)
                ? (dx >= 0 ? (.right, .left) : (.left, .right))
                : (dy >= 0 ? (.bottom, .top) : (.top, .bottom))
            if c.start.portIndex == nil { c.start.port = pStart }
            if c.end.portIndex == nil { c.end.port = pEnd }
            if c.routing == .elbow { c.avoid = true }
            c.waypoints = nil
            doc.elements[i].connector = c
            changed.append(doc.elements[i].id)
        }
        return changed
    }

    // MARK: Inspection

    /// Where each element landed in an exported PNG, so an agent can point at things it sees in the image.
    public struct Annotation: Codable, Equatable, Sendable {
        public var id: String
        public var kind: String
        public var text: String?
        /// Pixels from the image's top-left corner.
        public var x, y, width, height: Double
    }

    public static func annotations(_ doc: DottieDocument, scale: Double) -> [Annotation] {
        let origin = Exporter.bounds(of: doc).origin
        let index = doc.elementIndex
        let visible = Set(doc.layers.filter(\.visible).map(\.id))
        func px(_ v: Double) -> Double { (v * scale * 10).rounded() / 10 }
        return doc.orderedElements.filter { visible.contains($0.layerID) }.map { e in
            let b = e.kind == .connector ? Connector.bounds(of: e, in: doc, index: index) : e.rotatedBounds
            return Annotation(id: e.id.uuidString, kind: e.kind.rawValue, text: e.text,
                              x: px(b.minX - origin.x), y: px(b.minY - origin.y), width: px(b.width), height: px(b.height))
        }
    }

    /// The pixel scale to render `doc` at: `scale` (0.25-4), lowered so the image is at most `maxWidth` pixels wide.
    public static func exportScale(_ doc: DottieDocument, scale: Double?, maxWidth: Double?) -> Double {
        var s = min(max(scale ?? 2, 0.25), 4)
        if let maxWidth, maxWidth >= 1 {
            let width = Exporter.bounds(of: doc).width
            if width * s > maxWidth { s = max(0.01, maxWidth / width) }
        }
        return s
    }

    /// `annotations` as one short line each, `id kind x,y wxh "text"`, with whole pixels and the first line of the
    /// text cut to 40 characters: a fraction of the JSON map's size, for a page with many elements.
    public static func compactAnnotations(_ list: [Annotation]) -> String {
        list.map { a in
            var line = "\(a.id) \(a.kind) \(Int(a.x.rounded())),\(Int(a.y.rounded())) \(Int(a.width.rounded()))x\(Int(a.height.rounded()))"
            if let t = a.text?.components(separatedBy: "\n").first, !t.isEmpty {
                line += " \"" + (t.count > 40 ? t.prefix(39) + "…" : t) + "\""
            }
            return line
        }.joined(separator: "\n")
    }

    public struct ElementSummary: Codable, Equatable, Sendable {
        public var id: String
        public var kind: String
        public var x, y, width, height: Double
        public var text: String?
        public var from: String?
        public var to: String?
        public var routing: String?
        public var sketchy: Bool
        public var rotation: Double?
        public var fillStyle: String?
        public var dash: String?
        public var link: String?
        /// A web address or another drawing it links to, instead of `link`.
        public var url: String?
        public var anchor: String?
        /// The scene a click plays, or the link it opens, in the web players.
        public var clickScene: String?
        public var clickURL: String?
        /// For a symbol instance: its symbol's name, and how it plays.
        public var symbol: String?
        public var playback: String?
        /// For a symbol instance: its values for the symbol's params.
        public var args: [String: String]?
        /// For a connector: the bends it runs through, and whether it hops the lines beneath it.
        public var waypoints: [Waypoint]?
        public var hops: Bool?
        /// For an elbow connector: whether it goes round the shapes in its way.
        public var avoid: Bool?
        /// For a connector: what a flow's traffic pays to take it, when not 1.
        public var cost: Double? = nil
        /// The page variables a click sets and flips, and the condition the element is drawn under.
        public var clickSet: [String: ClickValue]? = nil
        public var clickToggle: [String]? = nil
        public var when: String? = nil
        /// Its overrides, one line each: "down: opacity 0.3, text …, reroutes 1".
        public var overrides: [String]? = nil
    }

    public static func summarize(_ doc: DottieDocument) -> [ElementSummary] {
        let index = doc.elementIndex
        return doc.elements.map { e in
            let b = e.kind == .connector ? Connector.bounds(of: e, in: doc, index: index) : e.frame
            var s = ElementSummary(id: e.id.uuidString, kind: e.kind.rawValue,
                                  x: (b.minX * 10).rounded() / 10, y: (b.minY * 10).rounded() / 10,
                                  width: (b.width * 10).rounded() / 10, height: (b.height * 10).rounded() / 10,
                                  text: e.text, from: e.connector?.start.elementID?.uuidString,
                                  to: e.connector?.end.elementID?.uuidString,
                                  routing: e.connector?.routing.rawValue, sketchy: e.style.roughness > 0,
                                  rotation: e.rotation.map { ($0 * 180 / .pi * 10).rounded() / 10 },
                                  fillStyle: e.style.fillStyle == .solid ? nil : e.style.fillStyle.rawValue,
                                  dash: e.style.dash == .solid ? nil : e.style.dash.rawValue,
                                  link: e.link?.uuidString, url: e.url, anchor: e.anchor,
                                  clickScene: e.click?.scene, clickURL: e.click?.url,
                                  symbol: e.symbol.map { id in doc.symbolIndex[id]?.name ?? id.uuidString },
                                  playback: e.kind == .symbol ? (e.playback ?? .loop).rawValue : nil, args: e.args,
                                  waypoints: e.connector?.waypoints, hops: e.connector?.hops)
            s.avoid = e.connector?.avoid
            s.clickSet = e.click?.set; s.clickToggle = e.click?.toggle; s.when = e.when
            s.cost = e.connector?.cost
            s.overrides = e.overrides.map { $0.map(\.summary) }
            return s
        }
    }
}

