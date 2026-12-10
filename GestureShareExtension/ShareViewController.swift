import Cocoa
import UniformTypeIdentifiers

/// No-UI Share Extension: copies the shared file into our container's
/// Caches directory, opens a gshare:// URL for the main app, then dismisses.
final class ShareViewController: NSViewController {

    override func loadView() {
        // Zero-sized view - this extension has no interactive UI.
        view = NSView(frame: NSRect(x: 0, y: 0, width: 1, height: 1))
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        handleSharedItem()
    }

    private func handleSharedItem() {
        guard let item = extensionContext?.inputItems.first as? NSExtensionItem,
              let provider = item.attachments?.first else {
            cancel("No attachment")
            return
        }

        // Prefer public.image, fall back to public.file-url, then anything else.
        let preferred = [UTType.image.identifier,
                         UTType.fileURL.identifier,
                         UTType.data.identifier]
        let typeID = preferred.first(where: { provider.hasItemConformingToTypeIdentifier($0) })
            ?? provider.registeredTypeIdentifiers.first
            ?? UTType.data.identifier

        provider.loadFileRepresentation(forTypeIdentifier: typeID) { [weak self] url, error in
            guard let self else { return }
            if let error = error { NSLog("GestureShare load error: \(error)") }
            guard let sourceURL = url else {
                self.cancel("Could not read shared file")
                return
            }
            // loadFileRepresentation returns a temp URL valid only during this closure,
            // so copy immediately while we still hold the scope.
            let destURL = self.stagingURL(for: sourceURL)
            do {
                try FileManager.default.createDirectory(
                    at: destURL.deletingLastPathComponent(),
                    withIntermediateDirectories: true)
                try FileManager.default.copyItem(at: sourceURL, to: destURL)
            } catch {
                NSLog("GestureShare copy error: \(error)")
                self.cancel("Could not stage shared file")
                return
            }
            DispatchQueue.main.async { self.openMainApp(with: destURL) }
        }
    }

    private func stagingURL(for sourceURL: URL) -> URL {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        let dir = caches.appendingPathComponent("GestureShare/pending", isDirectory: true)
        let name = UUID().uuidString + "-" + sourceURL.lastPathComponent
        return dir.appendingPathComponent(name)
    }

    private func openMainApp(with stagedURL: URL) {
        guard let handoffURL = ShareHandoff.url(forPath: stagedURL.path) else {
            cancel("Could not build handoff URL")
            return
        }
        NSWorkspace.shared.open(handoffURL)
        complete()
    }

    private func complete() {
        extensionContext?.completeRequest(returningItems: [], completionHandler: nil)
    }

    private func cancel(_ reason: String) {
        NSLog("GestureShare extension cancelled: \(reason)")
        let error = NSError(domain: "dev.gshare.ShareExtension",
                            code: -1,
                            userInfo: [NSLocalizedDescriptionKey: reason])
        extensionContext?.cancelRequest(withError: error)
    }
}
