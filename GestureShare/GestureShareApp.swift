import SwiftUI

@main
struct GestureShareApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var appDelegate

    var body: some Scene {
        // No main window on launch. The app lives in the menu bar; a HUD window
        // appears on demand when a share is invoked (sender) or arrives (receiver).
        // `Settings` is used only to give SwiftUI a valid Scene; it is never shown
        // because the app has LSUIElement=YES and no Preferences UI.
        Settings { EmptyView() }
    }
}
