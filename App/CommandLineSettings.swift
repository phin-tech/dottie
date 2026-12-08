import SwiftUI
import AppKit
import DottieKit

/// Settings ▸ Command Line: installs the `dottie` tool (render to png, svg, pdf, html; manage libraries)
/// as a symlink on the PATH, so app updates carry over.
struct CommandLineSettings: View {
    @State private var message: String?
    @State private var refresh = 0

    static let linkName = "dottie"

    /// The tool shipped inside the app, with SwiftPM build fallbacks in Debug builds.
    static var binaryURL: URL? {
        let bundled = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/dottie-cli")
        #if DEBUG
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let candidates = [
            bundled,
            root.appendingPathComponent(".build/release/dottie"),
            root.appendingPathComponent(".build/debug/dottie"),
        ]
        #else
        let candidates = [bundled]
        #endif
        return candidates.first { FileManager.default.isExecutableFile(atPath: $0.path) }
    }

    static var candidateDirectories: [URL] {
        [URL(fileURLWithPath: "/usr/local/bin"),
         FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".local/bin")]
    }

    /// Where a `dottie` link we made (or any `dottie`) currently sits, if anywhere.
    static var installedLink: URL? {
        candidateDirectories.map { $0.appendingPathComponent(linkName) }
            .first { (try? FileManager.default.destinationOfSymbolicLink(atPath: $0.path)) != nil }
    }

    /// The cask links `dottie` itself and removes it on uninstall, so Settings leaves that link alone.
    static var homebrewLink: URL? {
        guard ["/opt/homebrew/Caskroom/dottie", "/usr/local/Caskroom/dottie"].contains(where: { FileManager.default.fileExists(atPath: $0) })
        else { return nil }
        return ["/opt/homebrew/bin/dottie", "/usr/local/bin/dottie"].map { URL(fileURLWithPath: $0) }
            .first { (try? FileManager.default.destinationOfSymbolicLink(atPath: $0.path)) != nil }
    }

    var body: some View {
        let _ = refresh
        let binary = Self.binaryURL
        let link = Self.installedLink
        if let brew = Self.homebrewLink {
            Form {
                Section {
                    LabeledContent("Installed") { Text(brew.path).font(.caption.monospaced()).textSelection(.enabled) }
                } header: {
                    Text("dottie command")
                } footer: {
                    Text("Homebrew installed the dottie command with the app, and updates and removes it with the app.")
                        .foregroundStyle(.secondary)
                }
            }
            .formStyle(.grouped)
            .fixedSize(horizontal: false, vertical: true)
        } else {
        Form {
            Section {
                LabeledContent("Tool") {
                    Label(binary == nil ? "Not built" : "Found", systemImage: binary == nil ? "xmark.circle.fill" : "checkmark.circle.fill")
                        .foregroundStyle(binary == nil ? Color.red : Color.green)
                }
                if let binary {
                    LabeledContent("Path") {
                        Text(binary.path).font(.caption.monospaced()).textSelection(.enabled)
                            .lineLimit(2).truncationMode(.middle)
                    }
                }
                LabeledContent("Installed") {
                    if let link { Text(link.path).font(.caption.monospaced()).textSelection(.enabled) }
                    else { Text("No").foregroundStyle(.secondary) }
                }
                HStack {
                    Button("Install in /usr/local/bin…") { install(binary, into: Self.candidateDirectories[0], admin: true) }
                        .disabled(binary == nil)
                    Button("Install in ~/.local/bin") { install(binary, into: Self.candidateDirectories[1], admin: false) }
                        .disabled(binary == nil)
                    Spacer()
                    if link != nil { Button("Uninstall") { uninstall() } }
                }
                if let message { Text(message).font(.caption).foregroundStyle(.secondary) }
            } header: {
                Text("dottie command")
            } footer: {
                if binary == nil {
                    Text("Build it with: swift build -c release --product dottie").foregroundStyle(.secondary)
                } else {
                    Text("Then: dottie render drawing.dottie -o drawing.svg   (png, svg, pdf, html). Run dottie --help for more.")
                        .foregroundStyle(.secondary)
                }
            }
        }
        .formStyle(.grouped)
        .fixedSize(horizontal: false, vertical: true)
        }
    }

    /// Installs a symlink for `binary` into `dir` and returns a human-readable status message.
    @MainActor
    static func installBinary(_ binary: URL?, into dir: URL, admin: Bool) -> String {
        guard let binary else { return "dottie CLI binary not found." }
        let link = dir.appendingPathComponent(Self.linkName)
        do {
            if (try? FileManager.default.destinationOfSymbolicLink(atPath: link.path)) != nil {
                try FileManager.default.removeItem(at: link)
            } else if FileManager.default.fileExists(atPath: link.path) {
                return "\(link.path) exists and is not a link from Dottie. Remove it first."
            }
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try FileManager.default.createSymbolicLink(at: link, withDestinationURL: binary)
            return "Installed \(link.path)." + (admin ? "" : " Make sure ~/.local/bin is on your PATH.")
        } catch {
            guard admin else { return error.localizedDescription }
            // /usr/local/bin is often root-owned: retry through the system's admin prompt.
            let script = "do shell script \"mkdir -p \(shellEscape(dir.path)) && ln -sf \(shellEscape(binary.path)) \(shellEscape(link.path))\" with administrator privileges"
            var err: NSDictionary?
            NSAppleScript(source: script)?.executeAndReturnError(&err)
            return err == nil ? "Installed \(link.path)." : "Could not install: \((err?[NSAppleScript.errorMessage] as? String) ?? "cancelled")"
        }
    }

    private func install(_ binary: URL?, into dir: URL, admin: Bool) {
        message = Self.installBinary(binary, into: dir, admin: admin)
        refresh += 1
    }

    private func uninstall() {
        guard let link = Self.installedLink else { return }
        do {
            try FileManager.default.removeItem(at: link)
            message = "Removed \(link.path)."
        } catch {
            let script = "do shell script \"rm \(shell(link.path))\" with administrator privileges"
            var err: NSDictionary?
            NSAppleScript(source: script)?.executeAndReturnError(&err)
            message = err == nil ? "Removed \(link.path)." : "Could not remove: \((err?[NSAppleScript.errorMessage] as? String) ?? "cancelled")"
        }
        refresh += 1
    }

    /// Single-quoted for the shell, then escaped for inside an AppleScript string.
    private static func shellEscape(_ s: String) -> String {
        ("'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'")
            .replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
    }

    private func shell(_ s: String) -> String { Self.shellEscape(s) }
}
