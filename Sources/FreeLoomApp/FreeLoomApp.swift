import AppKit
import FreeLoomCore

@main
@MainActor
final class FreeLoomAppDelegate: NSObject, NSApplicationDelegate {
    private let coordinator = RecordingCoordinator()
    private var bubbleController: CameraBubblePanelController?
    private var controlBarController: ControlBarPanelController?
    private var savedToastController: SavedToastPanelController?
    private var menuBarController: MenuBarController?

    static func main() {
        let app = NSApplication.shared
        let delegate = FreeLoomAppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.regular)
        app.run()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        setupApplicationMenu()

        let bubble = CameraBubblePanelController(coordinator: coordinator)
        let controlBar = ControlBarPanelController(coordinator: coordinator)
        let toast = SavedToastPanelController(coordinator: coordinator)
        let menuBar = MenuBarController(coordinator: coordinator) { [weak bubble, weak controlBar] in
            bubble?.show()
            controlBar?.show()
        }

        self.bubbleController = bubble
        self.controlBarController = controlBar
        self.savedToastController = toast
        self.menuBarController = menuBar

        Task {
            await coordinator.bootstrap()
            bubble.syncLayout(animated: false)
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        bubbleController?.show()
        controlBarController?.show()
        return true
    }

    func applicationWillTerminate(_ notification: Notification) {
        coordinator.cameraService.stop()
    }

    private func setupApplicationMenu() {
        let mainMenu = NSMenu()
        let appMenuItem = NSMenuItem()
        mainMenu.addItem(appMenuItem)

        let appMenu = NSMenu()
        appMenu.addItem(
            withTitle: "Show Controls & Face Bubble",
            action: #selector(showWindows),
            keyEquivalent: ""
        )
        appMenu.addItem(.separator())
        appMenu.addItem(
            withTitle: "Quit FreeLoom",
            action: #selector(NSApplication.terminate(_:)),
            keyEquivalent: "q"
        )
        appMenuItem.submenu = appMenu
        NSApp.mainMenu = mainMenu
    }

    @objc private func showWindows() {
        bubbleController?.show()
        controlBarController?.show()
    }
}
