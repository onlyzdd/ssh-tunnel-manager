import SwiftUI
import Darwin
import UserNotifications

@main
struct SSHTunnelManagerApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var appDelegate

    /// Set only by the macOS UI probe. The shipping app stays a menu-bar accessory.
    static var isUIProbe: Bool {
        ProcessInfo.processInfo.environment["SSH_TUNNEL_UI_PROBE"] == "1"
    }

    /// SceneBuilder has no `buildEither`, so `body` cannot contain `if`.
    /// The probe decision lives in `openProbeWindowIfNeeded()`, a normal function.
    var body: some Scene {
        MenuBarExtra {
            MenuBarView()
                .environment(appDelegate.tunnelManager)
                .environment(appDelegate.settings)
        } label: {
            Image(systemName: "point.3.connected.trianglepath.dotted")
                .background(ProbeWindowOpener())
        }
        .menuBarExtraStyle(.window)

        Window("SSH Tunnel Manager", id: "main") {
            mainContent
        }
        .windowStyle(.automatic)
        .windowResizability(.contentSize)
        .defaultSize(width: 800, height: 600)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("New Tunnel") {
                    appDelegate.tunnelManager.addTunnel(name: AppLanguage.string("New Tunnel"))
                }
                .keyboardShortcut("n", modifiers: .command)
            }
        }
    }

    private var mainContent: some View {
        ContentView()
            .environment(appDelegate.tunnelManager)
            .environment(appDelegate.settings)
            .frame(minWidth: 720, minHeight: 460)
    }

    private static var didOpenProbeWindow = false

    /// Not a SceneBuilder. Opens the main window only for the UI probe.
    static func openProbeWindowIfNeeded(open: OpenWindowAction) {
        guard isUIProbe, !didOpenProbeWindow else { return }
        didOpenProbeWindow = true
        open(id: "main")
    }
}

/// Lives in the menu-bar label so it exists at launch without an `if` in `App.body`.
private struct ProbeWindowOpener: View {
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Color.clear
            .frame(width: 0, height: 0)
            .onAppear {
                SSHTunnelManagerApp.openProbeWindowIfNeeded(open: openWindow)
            }
    }
}

@MainActor
class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate, UNUserNotificationCenterDelegate {
    let tunnelManager = TunnelManager()
    let settings = AppSettings()

    func applicationDidFinishLaunching(_ notification: Notification) {
        if SSHTunnelManagerApp.isUIProbe {
            // The probe needs a regular app so the test can click the window.
            // Shipping launches stay accessory (no Dock icon).
            NSApp.setActivationPolicy(.regular)
            NSApp.activate(ignoringOtherApps: true)
            Task { @MainActor in
                for window in NSApp.windows where window.canBecomeKey {
                    window.makeKeyAndOrderFront(nil)
                }
            }
        } else {
            // Make app accessory - no dock icon, proper focus handling
            NSApp.setActivationPolicy(.accessory)
        }
        // Disable Sudden Termination - ensures cleanup handlers run
        ProcessInfo.processInfo.disableSuddenTermination()

        // Deliver connect/disconnect notifications as banners even while the app
        // is the active app (otherwise the system suppresses foreground alerts).
        UNUserNotificationCenter.current().delegate = self

        // Register for additional termination signals
        setupSignalHandlers()

        // Register for workspace notifications (logout, shutdown, restart)
        NSWorkspace.shared.notificationCenter.addObserver(
            self,
            selector: #selector(workspaceWillPowerOff),
            name: NSWorkspace.willPowerOffNotification,
            object: nil
        )

        // Observe window closing to return focus to previous app
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleWindowClose),
            name: NSWindow.willCloseNotification,
            object: nil
        )
    }

    @objc private func handleWindowClose(_ notification: Notification) {
        // When Settings window closes, hide app to return focus to previous app
        // Small delay to ensure window is fully closed
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
            // Only hide if no windows are visible
            if NSApp.windows.filter({ $0.isVisible && $0.className != "NSStatusBarWindow" }).isEmpty {
                NSApp.hide(nil)
            }
        }
    }

    @objc private func workspaceWillPowerOff(_ notification: Notification) {
        tunnelManager.disconnectAll()
    }

    private func setupSignalHandlers() {
        // Handle common termination signals
        let signals: [Int32] = [SIGTERM, SIGINT, SIGHUP]

        for sig in signals {
            signal(sig) { _ in
                // Signal handlers must be synchronous and non-blocking
                // Use the sync version that reads PIDs from file
                if let delegate = NSApplication.shared.delegate as? AppDelegate {
                    delegate.tunnelManager.disconnectAllSync()
                }
                exit(0)
            }
        }
    }

    // Show notifications as banners even when this app is frontmost.
    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner, .list])
    }

    func applicationWillTerminate(_ notification: Notification) {
        tunnelManager.disconnectAll()
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        // Cleanup before termination is confirmed
        tunnelManager.disconnectAll()
        return .terminateNow
    }
}
