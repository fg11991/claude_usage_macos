import AppKit

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var controller: NotchController?

    func applicationDidFinishLaunching(_ notification: Notification) {
        Log.write("launched")
        let controller = NotchController()
        self.controller = controller
        controller.start()
    }
}
