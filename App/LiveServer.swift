import SwiftUI
import Darwin
import DottieKit

/// Open documents by file path, so socket requests can find the right window's model.
@MainActor
final class LiveRegistry {
    static let shared = LiveRegistry()

    private struct Entry {
        weak var document: DrawingDocument?
        weak var undoManager: UndoManager?
        var filePath: String?
        var threadHandler: ((LiveThreadRequest) -> LiveResponse)?
        var onAgentEdit: ((String, DottieFile, DottieFile) -> Void)?
    }
    private var entries: [String: Entry] = [:]
    /// The document whose window was most recently key; reachable as path "current", even unsaved.
    private var frontmost: Entry?
    /// Handles `debug` requests; only Debug builds of the app set it (see `DebugDriver`).
    var debugHandler: (([String]) -> LiveResponse)?

    func markFront(_ document: DrawingDocument, undoManager: UndoManager?,
                   threadHandler: ((LiveThreadRequest) -> LiveResponse)? = nil,
                   onAgentEdit: ((String, DottieFile, DottieFile) -> Void)? = nil) {
        let handler = threadHandler ?? existingHandler(for: document)
        let editHook = onAgentEdit ?? existingEditHook(for: document)
        let path = existingPath(for: document)
        frontmost = Entry(document: document, undoManager: undoManager, filePath: path, threadHandler: handler, onAgentEdit: editHook)
    }

    private func existingHandler(for document: DrawingDocument) -> ((LiveThreadRequest) -> LiveResponse)? {
        if frontmost?.document === document, let h = frontmost?.threadHandler { return h }
        return entries.values.first(where: { $0.document === document })?.threadHandler
    }

    private func existingEditHook(for document: DrawingDocument) -> ((String, DottieFile, DottieFile) -> Void)? {
        if frontmost?.document === document, let h = frontmost?.onAgentEdit { return h }
        return entries.values.first(where: { $0.document === document })?.onAgentEdit
    }

    private func existingPath(for document: DrawingDocument) -> String? {
        if let hit = entries.first(where: { $0.value.document === document }) { return hit.key }
        if frontmost?.document === document { return frontmost?.filePath }
        return nil
    }

    private func entry(forPath path: String) -> Entry? {
        let key = LiveSocket.key(forPath: path)
        if key == LiveSocket.currentKey { return frontmost?.document == nil ? nil : frontmost }
        return entries[key]
    }

    /// Paths of documents currently reachable by agents.
    var openPaths: [String] { entries.filter { $0.value.document != nil }.keys.sorted() }

    /// Call whenever a window's file URL (or undo manager) may have changed.
    func register(_ document: DrawingDocument, fileURL: URL?, undoManager: UndoManager?,
                  threadHandler: ((LiveThreadRequest) -> LiveResponse)? = nil,
                  onAgentEdit: ((String, DottieFile, DottieFile) -> Void)? = nil) {
        let handler = threadHandler ?? existingHandler(for: document)
        let editHook = onAgentEdit ?? existingEditHook(for: document)
        let key = fileURL.map { LiveSocket.key(forPath: $0.path) }
        entries = entries.filter { $0.value.document != nil && $0.value.document !== document }
        if frontmost?.document === document {
            frontmost = Entry(document: document, undoManager: undoManager, filePath: key, threadHandler: handler, onAgentEdit: editHook)
        }
        guard let key else { return }
        entries[key] = Entry(document: document, undoManager: undoManager, filePath: key, threadHandler: handler, onAgentEdit: editHook)
    }

    func handle(_ request: LiveRequest) -> LiveResponse {
        switch request.op {
        case .ping:
            return LiveResponse(open: true)
        case .get:
            guard let path = request.path, let doc = entry(forPath: path)?.document else {
                return LiveResponse(open: false)
            }
            return LiveResponse(open: true, file: doc.file)
        case .put:
            guard let path = request.path, let entry = entry(forPath: path), let doc = entry.document,
                  let new = request.file else { return LiveResponse(open: false) }
            let old = doc.file
            let action = request.actionName ?? "Agent Edit"
            doc.commitFile(new, actionName: action, undoManager: entry.undoManager)
            if old != doc.file { entry.onAgentEdit?(action, old, doc.file) }
            return LiveResponse(open: true)
        case .debug:
            return debugHandler?(request.args ?? [])
                ?? LiveResponse(open: false, error: "Debug commands need a Debug build of Dottie")
        case .threads:
            guard let path = request.path, let entry = entry(forPath: path), entry.document != nil,
                  let req = request.threadRequest else { return LiveResponse(open: false) }
            var resp = entry.threadHandler?(req) ?? LiveResponse(open: true, error: "Threads not available for this window")
            if resp.threadContext?.filePath == nil {
                resp.threadContext?.filePath = entry.filePath
            }
            return resp
        }
    }
}

/// Unix-socket listener for `dottie-mcp`. Blocking accept loop on its own thread; each request is
/// handed to the main actor, where the documents live.
final class LiveServer: @unchecked Sendable {
    static let shared = LiveServer()
    private var started = false
    /// True once the socket is bound and listening.
    private(set) var isListening = false

    func start() {
        guard !started else { return }
        started = true
        let path = LiveSocket.path
        try? FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent,
                                                 withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        unlink(path)
        guard var addr = LiveSocket.address(path) else { return }
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return }
        let bound = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        guard bound == 0, listen(fd, 8) == 0 else { close(fd); return }
        chmod(path, 0o600)
        isListening = true
        Thread.detachNewThread { [self] in acceptLoop(fd) }
    }

    private func acceptLoop(_ listener: Int32) {
        while true {
            let client = accept(listener, nil, nil)
            if client < 0 { if errno == EINTR { continue }; return }
            DispatchQueue.global().async { [self] in serve(client) }
        }
    }

    private func serve(_ fd: Int32) {
        defer { close(fd) }
        var tv = timeval(tv_sec: 10, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        guard let line = LiveSocket.readLine(fd: fd),
              let request = try? JSONDecoder().decode(LiveRequest.self, from: line) else { return }
        if request.op == .debug, let wait = request.wait, wait > 0 { Thread.sleep(forTimeInterval: min(wait, 30)) }
        let response = DispatchQueue.main.sync {
            MainActor.assumeIsolated { LiveRegistry.shared.handle(request) }
        }
        if let body = try? JSONEncoder().encode(response) { _ = LiveSocket.writeAll(fd: fd, body) }
    }
}
