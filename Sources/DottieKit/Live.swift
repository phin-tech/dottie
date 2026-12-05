import Foundation
#if canImport(Darwin)
import Darwin
#endif

/// Thread operations exchanged over `live.sock` for Design mode.
public struct LiveThreadRequest: Codable, Sendable {
    public enum Action: String, Codable, Sendable { case list, add, reply, setStatus, delete }
    public var action: Action
    public var threadID: UUID?
    public var pageID: UUID?
    public var anchor: DesignThread.Anchor?
    public var fallbackPoint: CGPoint?
    public var intent: DesignThread.Intent?
    public var body: String?
    public var status: DesignThread.Status?
    public var linkedPageID: UUID?
    public var options: [String]?
    public var multiSelect: Bool?
    /// True while `wait_for_comments` is actively polling, so the app can show an "Agent listening" indicator.
    public var waiting: Bool?

    public init(action: Action, threadID: UUID? = nil, pageID: UUID? = nil, anchor: DesignThread.Anchor? = nil,
                fallbackPoint: CGPoint? = nil, intent: DesignThread.Intent? = nil, body: String? = nil,
                status: DesignThread.Status? = nil, linkedPageID: UUID? = nil, options: [String]? = nil,
                multiSelect: Bool? = nil, waiting: Bool? = nil) {
        self.action = action
        self.threadID = threadID
        self.pageID = pageID
        self.anchor = anchor
        self.fallbackPoint = fallbackPoint
        self.intent = intent
        self.body = body
        self.status = status
        self.linkedPageID = linkedPageID
        self.options = options
        self.multiSelect = multiSelect
        self.waiting = waiting
    }
}

/// Snapshot of Design mode threads and active viewport context returned by `LiveServer`.
public struct LiveThreadContext: Codable, Sendable {
    public var threads: [DesignThread]
    public var currentPageID: UUID
    public var currentPageName: String
    public var selectedElementIDs: [UUID]
    public var mode: String
    /// Canonical file path of the open document, if saved on disk.
    public var filePath: String?

    public init(threads: [DesignThread], currentPageID: UUID, currentPageName: String,
                selectedElementIDs: [UUID], mode: String, filePath: String? = nil) {
        self.threads = threads
        self.currentPageID = currentPageID
        self.currentPageName = currentPageName
        self.selectedElementIDs = selectedElementIDs
        self.mode = mode
        self.filePath = filePath
    }
}

/// Live mode: the Dottie app listens on a Unix socket so `dottie-mcp` can read and edit documents
/// that are open in the app (undoable, no file-change conflicts). Newline-delimited JSON, one
/// request and one response per connection.
public struct LiveRequest: Codable, Sendable {
    /// `debug` drives a Debug build of the app for visual checks (see `scripts/dottie-debug.py`); release
    /// builds refuse it.
    public enum Op: String, Codable, Sendable { case ping, get, put, debug, threads }
    public var op: Op
    public var path: String?
    /// The whole file, every page, for `put`.
    public var file: DottieFile?
    public var actionName: String?
    /// For `debug`: the command and its arguments, e.g. `["playhead", "1.5"]` or `["snapshot", "/tmp/a.png"]`.
    public var args: [String]?
    /// For `debug`: seconds to wait before handling it, so animations and layout settle.
    public var wait: Double?
    /// For `threads`: Design mode thread query or mutation.
    public var threadRequest: LiveThreadRequest?
    public init(op: Op, path: String? = nil, file: DottieFile? = nil, actionName: String? = nil,
                args: [String]? = nil, wait: Double? = nil, threadRequest: LiveThreadRequest? = nil) {
        self.op = op; self.path = path; self.file = file; self.actionName = actionName
        self.args = args; self.wait = wait; self.threadRequest = threadRequest
    }
}

public struct LiveResponse: Codable, Sendable {
    /// True when the app has the requested document open and handled the request.
    public var open: Bool
    public var file: DottieFile?
    public var error: String?
    /// For `debug`: what the command found or did, as readable text.
    public var text: String?
    /// For `threads`: the document's live Design mode threads and active selection context.
    public var threadContext: LiveThreadContext?
    public init(open: Bool, file: DottieFile? = nil, error: String? = nil, text: String? = nil,
                threadContext: LiveThreadContext? = nil) {
        self.open = open; self.file = file; self.error = error; self.text = text
        self.threadContext = threadContext
    }
}

public enum LiveSocket {
    /// Short enough for sockaddr_un (104 bytes on Darwin). `DOTTIE_LIVE_SOCKET` overrides it, so a second
    /// copy of the app (a Debug build being driven by an agent) doesn't take over the user's socket.
    public static var path: String {
        if let custom = ProcessInfo.processInfo.environment["DOTTIE_LIVE_SOCKET"], !custom.isEmpty { return custom }
        let dir = (NSHomeDirectory() as NSString).appendingPathComponent("Library/Application Support/Dottie")
        return (dir as NSString).appendingPathComponent("live.sock")
    }

    /// Addresses the app's frontmost document, saved or not.
    public static let currentKey = "@current"

    /// One spelling per file, so the app's registry and the MCP server agree on keys.
    public static func key(forPath path: String) -> String {
        if path == "current" || path == currentKey { return currentKey }
        var url = URL(fileURLWithPath: (path as NSString).expandingTildeInPath).standardizedFileURL
        // Resolve symlinks (/tmp -> /private/tmp) on the part that exists; keep the rest as written.
        var tail: [String] = []
        func real(_ p: String) -> String? {
            guard let r = realpath(p, nil) else { return nil }
            defer { free(r) }
            return String(cString: r)
        }
        while url.path != "/", real(url.path) == nil {
            tail.insert(url.lastPathComponent, at: 0)
            url.deleteLastPathComponent()
        }
        return tail.reduce(real(url.path) ?? url.path) { ($0 as NSString).appendingPathComponent($1) }
    }

    public static func address(_ path: String) -> sockaddr_un? {
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8CString)
        guard bytes.count <= MemoryLayout.size(ofValue: addr.sun_path) else { return nil }
        withUnsafeMutableBytes(of: &addr.sun_path) { buf in
            for (i, b) in bytes.enumerated() { buf[i] = UInt8(bitPattern: b) }
        }
        return addr
    }

    /// Reads until a newline (or EOF). Returns nil on error or an empty read.
    public static func readLine(fd: Int32) -> Data? {
        var data = Data()
        var buf = [UInt8](repeating: 0, count: 65536)
        while true {
            let n = read(fd, &buf, buf.count)
            if n < 0 { if errno == EINTR { continue }; return nil }
            if n == 0 { break }
            if let nl = buf[0..<n].firstIndex(of: 10) { data.append(contentsOf: buf[0..<nl]); return data }
            data.append(contentsOf: buf[0..<n])
        }
        return data.isEmpty ? nil : data
    }

    public static func writeAll(fd: Int32, _ data: Data) -> Bool {
        var bytes = [UInt8](data) + [10]
        var off = 0
        while off < bytes.count {
            let n = bytes.withUnsafeMutableBytes { write(fd, $0.baseAddress! + off, $0.count - off) }
            if n < 0 { if errno == EINTR { continue }; return false }
            off += n
        }
        return true
    }
}

public enum LiveClient {
    /// nil means the app isn't running (or isn't answering); callers fall back to the file.
    public static func send(_ request: LiveRequest, timeout: TimeInterval = 5) -> LiveResponse? {
        guard FileManager.default.fileExists(atPath: LiveSocket.path),
              var addr = LiveSocket.address(LiveSocket.path) else { return nil }
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        let whole = max(timeout, 0.001).rounded(.down)
        var tv = timeval(tv_sec: Int(whole), tv_usec: Int32((max(timeout, 0.001) - whole) * 1_000_000))
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        var one: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
        let connected = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        guard connected == 0, let body = try? JSONEncoder().encode(request),
              LiveSocket.writeAll(fd: fd, body),
              let line = LiveSocket.readLine(fd: fd) else { return nil }
        return try? JSONDecoder().decode(LiveResponse.self, from: line)
    }

    public static func get(path: String, timeout: TimeInterval = 5) -> DottieFile? {
        let r = send(LiveRequest(op: .get, path: LiveSocket.key(forPath: path)), timeout: timeout)
        return r?.open == true ? r?.file : nil
    }

    /// What the `dottie` command reads for the drawing at `path`: the app's copy when the app has it open, so
    /// unsaved edits (an agent's MCP edits among them) are included, else `disk`. `unsaved` is true when the app's
    /// copy differs from `disk` (or there is no readable file on disk). A missing socket, or an app that doesn't
    /// answer within `timeout`, quietly gives `disk`.
    public static func current(path: String, disk: DottieFile?, timeout: TimeInterval = 1.5) -> (file: DottieFile, unsaved: Bool)? {
        if let live = get(path: path, timeout: timeout) { return (live, live != disk) }
        return disk.map { ($0, false) }
    }

    /// True when the open document accepted the edit; otherwise the caller writes the file.
    public static func put(_ file: DottieFile, path: String, actionName: String) -> Bool {
        send(LiveRequest(op: .put, path: LiveSocket.key(forPath: path), file: file, actionName: actionName))?.open == true
    }

    /// Sends a Design mode thread query or mutation to the open document.
    public static func threads(_ req: LiveThreadRequest, path: String, timeout: TimeInterval = 5) -> LiveResponse? {
        send(LiveRequest(op: .threads, path: LiveSocket.key(forPath: path), threadRequest: req), timeout: timeout)
    }
}
