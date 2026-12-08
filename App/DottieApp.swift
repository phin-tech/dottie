import SwiftUI
import AppKit

final class DottieAppDelegate: NSObject, NSApplicationDelegate {
    func applicationShouldOpenUntitledFile(_ sender: NSApplication) -> Bool {
        ProcessInfo.processInfo.environment["DOTTIE_LIVE_SOCKET"] == nil
    }
}

@main
struct DottieApp: App {
    @NSApplicationDelegateAdaptor(DottieAppDelegate.self) private var appDelegate

    init() {
        // Open a blank canvas on launch instead of macOS's Open File panel.
        UserDefaults.standard.set(false, forKey: "NSShowAppCentricOpenPanelInsteadOfUntitledFile")
        #if DEBUG
        LiveRegistry.shared.debugHandler = { DebugDriver.shared.handle($0) }   // before any window, so `open` works
        #endif
        LiveServer.shared.start()
        AppearanceMode.stored.apply()
        DottieTips.configure()
        ScriptLibrary.refreshTypes()
        ExtensionHost.shared.start()
    }

    var body: some Scene {
        DocumentGroup(newDocument: { DrawingDocument() }) { file in
            ContentView(document: file.document, fileURL: file.fileURL)
        }
        .commands { DottieCommands() }
        DocumentGroup(viewing: LibraryFileDocument.self) { file in
            LibraryViewer(library: file.document.library)
                .navigationTitle(file.document.library.name)
        }
        Settings {
            SettingsView()
        }
    }
}
