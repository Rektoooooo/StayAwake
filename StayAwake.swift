import SwiftUI
import Combine

// NSStatusItem + NSPopover instead of SwiftUI's MenuBarExtra, deliberately.
//
// MenuBarExtra produced three distinct bug classes here: it does not reliably
// re-render on ObservableObject changes (the panel went hours stale), it shows
// its window without making it key (dimmed switches, swallowed first clicks,
// gestures dying after an auth dialog), and the every-second re-render used to
// paper over the first problem re-fired NSSwitch actions, flipping toggles the
// user had just set. A popover from a status item is the boring, proven path:
// it becomes key, hosts SwiftUI normally, and observation just works.
@main
struct StayAwakeApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    var body: some Scene {
        // No scene windows; the status item owns all UI.
        Settings { EmptyView() }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var power: PowerController!
    private var statusItem: NSStatusItem!
    private let popover = NSPopover()
    private var iconSink: AnyCancellable?
    private var visibilitySink: AnyCancellable?
    private var link: IslandLink!

    func applicationDidFinishLaunching(_ notification: Notification) {
        power = PowerController()

        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem.button?.image = StatusIcon.image(on: power.sleepDisabled)
        statusItem.button?.target = self
        statusItem.button?.action = #selector(togglePanel)

        popover.contentViewController = NSHostingController(rootView: PanelView(power: power))
        popover.behavior = .transient   // closes on any outside click

        iconSink = power.$sleepDisabled
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] on in
                self?.statusItem.button?.image = StatusIcon.image(on: on)
            }

        SettingsWindow.shared.configure(power: power)

        // Clawd Island shows StayAwake's state and switches it; while it runs, the menu bar icon
        // can step aside (Settings › General › Panel), and the island opens the panel instead.
        link = IslandLink(power: power)
        link.onOpenPanel = { [weak self] in self?.openPanel() }
        link.start()
        let workspace = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification] {
            workspace.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.updateIconVisibility() }
            }
        }
        // And on every poll (2s): catches a quit the notification raced and the setting changing.
        // Not UserDefaults.didChangeNotification: hiding a status item writes its own defaults key
        // before it takes effect, so that observer looped until the stack overflowed (seen).
        visibilitySink = power.objectWillChange.sink { [weak self] _ in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.updateIconVisibility() } }
        }
        updateIconVisibility()

        // First run, or a run where setup is still incomplete: offer to finish
        // it rather than silently doing nothing useful.
        if !Setup.isComplete {
            SettingsWindow.shared.show(tab: .setup)
        }
    }

    /// Without MenuBarExtra's scene keeping the app alive, closing the last
    /// window (the Setup window, say) must not take the whole app with it.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    func applicationWillTerminate(_ notification: Notification) {
        NSLog("StayAwake terminating")
    }

    /// Hidden only while Clawd Island actually runs, so the icon comes back if the island quits.
    private func updateIconVisibility() {
        guard !updatingIcon else { return }   // isVisible's setter can call back in before it lands
        updatingIcon = true
        defer { updatingIcon = false }
        let hide = (UserDefaults.standard.object(forKey: "hideIconWithIsland") as? Bool ?? true) && IslandLink.islandRunning
        if statusItem.isVisible == hide { statusItem.isVisible = !hide }
    }
    private var updatingIcon = false

    /// The island's "StayAwake panel…": the popover from the icon, or Settings while it's hidden.
    private func openPanel() {
        if statusItem.isVisible {
            if !popover.isShown { togglePanel() }
        } else {
            SettingsWindow.shared.show()
            NSApp.activate(ignoringOtherApps: true)
        }
    }

    /// Opening StayAwake again (Finder, Spotlight) while its icon is hidden shows Settings.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !statusItem.isVisible { SettingsWindow.shared.show() }
        return true
    }

    @objc private func togglePanel() {
        if popover.isShown {
            popover.performClose(nil)
            return
        }
        guard let button = statusItem.button else { return }
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        // Key focus is what MenuBarExtra never gave this panel, and its absence
        // was the root of every interaction bug. NSPopover grants it willingly.
        popover.contentViewController?.view.window?.makeKey()
        NSApp.activate(ignoringOtherApps: true)
    }
}
