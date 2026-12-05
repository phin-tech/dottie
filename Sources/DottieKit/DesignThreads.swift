import Foundation
import CoreGraphics
import CryptoKit

/// A Figma-style comment/request thread pinned to an element, canvas region, or point in Design mode.
/// Stored outside `.dottie` as an append-only JSONL event log (`DesignThreadLog`) so diagrams and git diffs stay clean.
public struct DesignThread: Codable, Identifiable, Equatable, Sendable {
    public enum Anchor: Codable, Equatable, Sendable {
        case element(UUID)
        case region(CGRect)
        case lasso([CGPoint])
        case point(CGPoint)
    }

    public enum Intent: String, Codable, CaseIterable, Equatable, Sendable {
        case explain
        case drillDown
        case change
        case question

        public var title: String {
            switch self {
            case .explain: "Explain"
            case .drillDown: "Drill down"
            case .change: "Change"
            case .question: "Question"
            }
        }
    }

    public enum Status: String, Codable, CaseIterable, Equatable, Sendable {
        case open
        case working
        case answered
        case resolved

        public var title: String {
            switch self {
            case .open: "Open"
            case .working: "Working"
            case .answered: "Answered"
            case .resolved: "Resolved"
            }
        }
    }

    public enum Author: String, Codable, Equatable, Sendable {
        case user
        case agent
    }

    public struct Message: Codable, Identifiable, Equatable, Sendable {
        public var id: UUID
        public var author: Author
        /// Markdown text.
        public var body: String
        public var createdAt: Date
        /// Optional page created or referenced by an agent reply (renders as a jump pill in the thread popover).
        public var linkedPageID: UUID?
        /// Optional structured choices for an agent question (rendered as clickable buttons in the popover).
        public var options: [String]?
        /// When true, the user may pick multiple `options` before sending their answer.
        public var multiSelect: Bool?

        public init(id: UUID = UUID(), author: Author, body: String, createdAt: Date = Date(),
                    linkedPageID: UUID? = nil, options: [String]? = nil, multiSelect: Bool? = nil) {
            self.id = id
            self.author = author
            self.body = body
            self.createdAt = createdAt
            self.linkedPageID = linkedPageID
            self.options = options
            self.multiSelect = multiSelect
        }
    }

    public var id: UUID
    public var pageID: UUID
    public var anchor: Anchor
    /// Canvas point to show the pin at if an anchored element is deleted.
    public var fallbackPoint: CGPoint
    public var intent: Intent?
    public var status: Status
    public var messages: [Message]
    public var createdAt: Date
    public var updatedAt: Date
    /// When the user last submitted this thread to an agent (used by `wait_for_comments`).
    public var submittedAt: Date?

    public init(id: UUID = UUID(), pageID: UUID, anchor: Anchor, fallbackPoint: CGPoint,
                intent: Intent? = nil, status: Status = .open, messages: [Message] = [],
                createdAt: Date = Date(), updatedAt: Date = Date(), submittedAt: Date? = nil) {
        self.id = id
        self.pageID = pageID
        self.anchor = anchor
        self.fallbackPoint = fallbackPoint
        self.intent = intent
        self.status = status
        self.messages = messages
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.submittedAt = submittedAt
    }

    /// Canvas point where this thread's pin badge should be drawn on `page`.
    public func pinPoint(in page: DottieDocument) -> CGPoint {
        switch anchor {
        case .element(let eid):
            guard let el = page.elements.first(where: { $0.id == eid }) else { return fallbackPoint }
            let r = el.kind == .connector ? Connector.bounds(of: el, in: page, index: page.elementIndex) : el.rotatedBounds
            return CGPoint(x: r.maxX, y: r.minY)
        case .region(let r):
            return CGPoint(x: r.maxX, y: r.minY)
        case .lasso(let pts):
            guard let b = Self.boundingRect(of: pts) else { return fallbackPoint }
            return CGPoint(x: b.maxX, y: b.minY)
        case .point(let p):
            return p
        }
    }

    public static func boundingRect(of points: [CGPoint]) -> CGRect? {
        guard let first = points.first else { return nil }
        var minX = first.x, maxX = first.x, minY = first.y, maxY = first.y
        for p in points.dropFirst() {
            if p.x < minX { minX = p.x }
            if p.x > maxX { maxX = p.x }
            if p.y < minY { minY = p.y }
            if p.y > maxY { maxY = p.y }
        }
        return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }

    /// True when point `p` lies inside the closed polygon `poly` (even-odd ray cast).
    public static func polygon(_ poly: [CGPoint], contains p: CGPoint) -> Bool {
        guard poly.count >= 3 else { return false }
        var inside = false
        var j = poly.count - 1
        for i in 0..<poly.count {
            let a = poly[i], b = poly[j]
            if (a.y > p.y) != (b.y > p.y) {
                let xHit = (b.x - a.x) * (p.y - a.y) / (b.y - a.y) + a.x
                if p.x < xHit { inside.toggle() }
            }
            j = i
        }
        return inside
    }

    /// True when a closed lasso polygon captures `rect` (contains its center or any corner, or has a vertex inside it).
    public static func polygon(_ poly: [CGPoint], intersects rect: CGRect) -> Bool {
        guard let bounds = boundingRect(of: poly), bounds.intersects(rect) else { return false }
        let samples = [
            CGPoint(x: rect.midX, y: rect.midY),
            CGPoint(x: rect.minX, y: rect.minY),
            CGPoint(x: rect.maxX, y: rect.minY),
            CGPoint(x: rect.minX, y: rect.maxY),
            CGPoint(x: rect.maxX, y: rect.maxY),
        ]
        if samples.contains(where: { polygon(poly, contains: $0) }) { return true }
        return poly.contains(where: { rect.contains($0) })
    }
}

/// Resolved target summary for presenting a thread in the UI or returning it to an MCP agent.
public struct ResolvedThreadTarget: Equatable, Sendable {
    public struct ElementSummary: Equatable, Sendable {
        public var id: UUID
        public var kind: ElementKind
        public var text: String?
        public var anchor: String?
        public var link: UUID?
        public var frame: CGRect
    }

    public var kind: String // "element", "region", "point"
    public var elements: [ElementSummary]
    public var region: CGRect?
    public var point: CGPoint?
    public var elementDeleted: Bool
}

extension DesignThread {
    /// Resolves this thread's anchor against the current `file`, capturing element labels/links and
    /// any visible elements intersecting a region anchor.
    public func resolvedTarget(in file: DottieFile) -> ResolvedThreadTarget {
        guard let page = file.page(pageID) else {
            return ResolvedThreadTarget(kind: anchorKindName, elements: [], region: regionRect,
                                        point: anchorPoint, elementDeleted: isElementAnchor)
        }
        let visible = Set(page.layers.filter(\.visible).map(\.id))
        let index = page.elementIndex

        func summarize(_ el: Element) -> ResolvedThreadTarget.ElementSummary {
            let r = el.kind == .connector ? Connector.bounds(of: el, in: page, index: index) : el.rotatedBounds
            return .init(id: el.id, kind: el.kind, text: el.text, anchor: el.anchor, link: el.link, frame: r)
        }

        switch anchor {
        case .element(let eid):
            if let el = page.elements.first(where: { $0.id == eid }) {
                return ResolvedThreadTarget(kind: "element", elements: [summarize(el)], region: nil,
                                            point: nil, elementDeleted: false)
            }
            return ResolvedThreadTarget(kind: "element", elements: [], region: nil,
                                        point: fallbackPoint, elementDeleted: true)
        case .region(let rect):
            let hits = page.orderedElements.filter { el in
                guard visible.contains(el.layerID) else { return false }
                let r = el.kind == .connector ? Connector.bounds(of: el, in: page, index: index) : el.rotatedBounds
                return r.intersects(rect)
            }.map(summarize)
            return ResolvedThreadTarget(kind: "region", elements: hits, region: rect,
                                        point: nil, elementDeleted: false)
        case .lasso(let pts):
            let bounds = Self.boundingRect(of: pts)
            let hits = page.orderedElements.filter { el in
                guard visible.contains(el.layerID) else { return false }
                let r = el.kind == .connector ? Connector.bounds(of: el, in: page, index: index) : el.rotatedBounds
                return Self.polygon(pts, intersects: r)
            }.map(summarize)
            return ResolvedThreadTarget(kind: "lasso", elements: hits, region: bounds,
                                        point: nil, elementDeleted: false)
        case .point(let p):
            return ResolvedThreadTarget(kind: "point", elements: [], region: nil,
                                        point: p, elementDeleted: false)
        }
    }

    private var anchorKindName: String {
        switch anchor {
        case .element: "element"
        case .region: "region"
        case .lasso: "lasso"
        case .point: "point"
        }
    }
    private var regionRect: CGRect? {
        switch anchor {
        case .region(let r): r
        case .lasso(let pts): Self.boundingRect(of: pts)
        default: nil
        }
    }
    private var anchorPoint: CGPoint? { if case .point(let p) = anchor { p } else { nil } }
    private var isElementAnchor: Bool { if case .element = anchor { true } else { false } }
}

// MARK: - Append-only JSONL Event Log

public enum DesignThreadEvent: Codable, Equatable, Sendable {
    case create(DesignThread)
    case appendMessage(threadID: UUID, message: DesignThread.Message)
    case setStatus(threadID: UUID, status: DesignThread.Status, at: Date)
    case markSubmitted(threadIDs: [UUID], at: Date)
    case delete(threadID: UUID)
}

/// Reads and appends per-document thread logs stored as JSONL in Application Support.
public enum DesignThreadLog {
    private static func makeEncoder() -> JSONEncoder {
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .iso8601
        enc.outputFormatting = [.sortedKeys]
        return enc
    }

    private static func makeDecoder() -> JSONDecoder {
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        return dec
    }

    /// Directory holding per-document `.jsonl` thread logs.
    public static var directory: URL {
        let dir = (NSHomeDirectory() as NSString).appendingPathComponent("Library/Application Support/Dottie/Threads")
        return URL(fileURLWithPath: dir, isDirectory: true)
    }

    /// Canonical storage URL for a drawing's path (hashed with SHA-256 so arbitrary paths map cleanly).
    public static func storageURL(forFilePath path: String, in baseDirectory: URL? = nil) -> URL {
        let canonical = LiveSocket.key(forPath: path)
        let hash = SHA256.hash(data: Data(canonical.utf8)).map { String(format: "%02x", $0) }.joined()
        return (baseDirectory ?? directory).appendingPathComponent("\(hash).jsonl")
    }

    /// Applies one event in place to an array of threads.
    public static func apply(_ event: DesignThreadEvent, to threads: inout [DesignThread]) {
        switch event {
        case .create(let thread):
            if let idx = threads.firstIndex(where: { $0.id == thread.id }) {
                threads[idx] = thread
            } else {
                threads.append(thread)
            }
        case .appendMessage(let id, let message):
            guard let idx = threads.firstIndex(where: { $0.id == id }) else { return }
            threads[idx].messages.append(message)
            threads[idx].updatedAt = max(threads[idx].updatedAt, message.createdAt)
        case .setStatus(let id, let status, let at):
            guard let idx = threads.firstIndex(where: { $0.id == id }) else { return }
            threads[idx].status = status
            threads[idx].updatedAt = max(threads[idx].updatedAt, at)
        case .markSubmitted(let ids, let at):
            let set = Set(ids)
            for i in threads.indices where set.contains(threads[i].id) {
                threads[i].submittedAt = at
                threads[i].updatedAt = max(threads[i].updatedAt, at)
            }
        case .delete(let id):
            if let idx = threads.firstIndex(where: { $0.id == id }) {
                threads.remove(at: idx)
            }
        }
    }

    /// Folds an ordered sequence of events into the live list of threads.
    public static func fold(_ events: [DesignThreadEvent]) -> [DesignThread] {
        var threads: [DesignThread] = []
        for event in events { apply(event, to: &threads) }
        return threads
    }

    /// Loads and folds all valid JSONL lines from `url`. Returns `[]` if the file doesn't exist.
    public static func load(from url: URL) -> [DesignThread] {
        guard let data = try? Data(contentsOf: url),
              let content = String(data: data, encoding: .utf8) else { return [] }
        let decoder = makeDecoder()
        var events: [DesignThreadEvent] = []
        for raw in content.split(whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty, let lineData = line.data(using: .utf8),
                  let event = try? decoder.decode(DesignThreadEvent.self, from: lineData) else { continue }
            events.append(event)
        }
        return fold(events)
    }

    /// Appends one event as a single JSON line to `url`, creating parent directories as needed.
    public static func append(_ event: DesignThreadEvent, to url: URL) throws {
        let dir = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        var data = try makeEncoder().encode(event)
        data.append(0x0A) // newline
        if FileManager.default.fileExists(atPath: url.path) {
            let handle = try FileHandle(forWritingTo: url)
            defer { try? handle.close() }
            try handle.seekToEnd()
            try handle.write(contentsOf: data)
        } else {
            try data.write(to: url, options: .atomic)
        }
    }
}
