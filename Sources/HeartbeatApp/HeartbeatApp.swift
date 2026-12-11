import AppKit
import SwiftUI
import UserNotifications
import HeartbeatKit

@main
struct HeartbeatApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    var body: some Scene {
        Settings {
            ThemedRoot { SettingsView() }
                .environment(delegate.store)
        }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    let store = MonitorStore()
    private var statusBar: StatusBarController?
    private var mainWindow: NSWindow?
    private let notifier = AlertNotifier()

    func applicationDidFinishLaunching(_ notification: Notification) {
        Preferences.registerDefaults()
        // `Heartbeat --render-share-image out.png` writes the share card and quits (used to check its layout).
        let arguments = CommandLine.arguments
        // `Heartbeat --render-clawd out.png` writes a sheet of Claw'd frames and quits.
        if let index = arguments.firstIndex(of: "--render-clawd"), index + 1 < arguments.count {
            let times: [Double] = [0.3, 2.9 * 3 + 0.5, 26.3, 31.7, 44.9, 53.2, 61.1, 72.4]
            let sheet = VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) { ForEach(times.prefix(4), id: \.self) { ClawdFrame(mood: .happy, time: $0) } }
                HStack(spacing: 8) { ForEach(times.suffix(4), id: \.self) { ClawdFrame(mood: .happy, time: $0) } }
                HStack(spacing: 8) { ForEach([0.5, 2.6, 4.6, 4.9], id: \.self) { ClawdFrame(mood: .sad, time: $0) } }
            }
            .padding(10).background(Color(white: 0.17))
            let renderer = ImageRenderer(content: sheet)
            renderer.scale = 2
            if let tiff = renderer.nsImage?.tiffRepresentation,
               let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) {
                try? png.write(to: URL(fileURLWithPath: arguments[index + 1]))
            }
            exit(0)
        }
        if let index = arguments.firstIndex(of: "--render-share-image"), index + 1 < arguments.count {
            let monitor = SystemMonitor()
            _ = monitor.sample()
            Thread.sleep(forTimeInterval: 1)
            if let image = ShareImage.render(monitor.sample(), theme: .classic), let tiff = image.tiffRepresentation,
               let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) {
                try? png.write(to: URL(fileURLWithPath: arguments[index + 1]))
            }
            exit(0)
        }
        statusBar = StatusBarController(store: store) { [weak self] in self?.showMainWindow() }
        store.onUpdate = { [weak self] in self?.statusBar?.refresh() }
        notifier.store = store
        notifier.setUp()
        store.onAlerts = { [weak self] events in self?.notifier.post(events) }
        store.start()

        let defaults = UserDefaults.standard
        if !defaults.bool(forKey: "hasLaunchedBefore") {
            defaults.set(true, forKey: "hasLaunchedBefore")
            showMainWindow()
        }
    }

    /// heartbeat://ports, heartbeat://sensors, … opens the window on that tab (handy from Shortcuts).
    func application(_ application: NSApplication, open urls: [URL]) {
        guard let url = urls.first, url.scheme == "heartbeat" else { return }
        let section = url.host() ?? url.path().trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        if !section.isEmpty && section != "open" { store.requestedSection = section }
        showMainWindow()
    }

    /// Opening the app again from Finder or Spotlight shows the window.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showMainWindow()
        return true
    }

    func showMainWindow() {
        if mainWindow == nil {
            let window = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 1040, height: 680),
                styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                backing: .buffered, defer: false)
            window.title = "Heartbeat"
            window.isReleasedWhenClosed = false
            window.contentViewController = NSHostingController(
                rootView: ThemedRoot { MainView() }.environment(store))
            window.setContentSize(NSSize(width: 1040, height: 680))
            window.center()
            window.setFrameAutosaveName("HeartbeatMainWindow")
            window.delegate = self
            mainWindow = window
        }
        store.fastMode = true
        mainWindow?.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }

    func windowWillClose(_ notification: Notification) {
        // Back to the light 5-second rhythm when nobody is watching.
        store.fastMode = false
    }
}

/// Posts a notification when an app stays busy, with a Quit button that still asks first.
@MainActor
final class AlertNotifier: NSObject, UNUserNotificationCenterDelegate {
    nonisolated static let categoryID = "heartbeat.app-alert"
    nonisolated static let quitActionID = "heartbeat.quit"
    weak var store: MonitorStore?
    private var askedForPermission = false

    func setUp() {
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        let quit = UNNotificationAction(identifier: Self.quitActionID, title: "Quit…", options: [.foreground])
        center.setNotificationCategories([
            UNNotificationCategory(identifier: Self.categoryID, actions: [quit], intentIdentifiers: []),
        ])
    }

    func post(_ events: [AlertEvent]) {
        let center = UNUserNotificationCenter.current()
        let send = {
            for event in events {
                let content = UNMutableNotificationContent()
                content.title = Self.title(for: event)
                content.body = event.message
                content.categoryIdentifier = Self.categoryID
                content.userInfo = ["appID": event.appID]
                center.add(UNNotificationRequest(identifier: event.id + "|\(Date().timeIntervalSince1970)", content: content, trigger: nil))
            }
        }
        if askedForPermission {
            send()
        } else {
            askedForPermission = true
            center.requestAuthorization(options: [.alert, .sound]) { granted, _ in
                if granted { DispatchQueue.main.async(execute: send) }
            }
        }
    }

    private static func title(for event: AlertEvent) -> String {
        switch event.kind {
        case .cpu: "\(event.appName) is keeping the CPU busy"
        case .memory: "\(event.appName) is using more and more memory"
        case .disk: "\(event.appName) is using the disk heavily"
        case .network: "\(event.appName) is using a lot of network"
        }
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner, .list, .sound]
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            didReceive response: UNNotificationResponse) async {
        guard response.actionIdentifier == Self.quitActionID,
              let appID = response.notification.request.content.userInfo["appID"] as? String else { return }
        await MainActor.run {
            guard let group = store?.snapshot?.apps.first(where: { $0.id == appID }) else { return }
            NSApp.activate()
            ProcessActions.quit(group, force: false)
        }
    }
}
