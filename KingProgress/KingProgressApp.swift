import AppKit
import Sparkle
import SwiftUI

@main
struct KingProgressApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        // The app lives in the status bar (see AppDelegate) and opens its
        // windows from code. A Settings scene is the smallest scene there is.
        Settings {
            EmptyView()
        }
    }
}

/// Owns the status item, the main window and the floating cards.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    let settings = AppSettings()
    private(set) lazy var monitor = RunMonitor(settings: settings)
    let clipboard = ClipboardWatcher()
    /// Cards other apps put in the stack, and the socket they come in on.
    let cards = ExternalCards()
    private lazy var cardServer = CardServer(cards: cards)
    /// runs.json, where other apps read how the runs are doing.
    private let runStatus = RunStatusFile()
    private var sharingRuns = false

    /// Sparkle: checks the appcast every six hours, downloads a newer build in
    /// the background and installs it on quit (or on "Restart to update").
    let updates = UpdateController()

    private var statusItem: NSStatusItem!
    private var mainWindow: MainWindow?
    private let fitter = WindowFitter()
    private lazy var popup = PopupController(monitor: monitor, cards: cards) { [weak self] url in self?.openGitHub(url) }
    private var snapshotWindow: NSWindow?
    /// With "cards only on click" on: the stack was opened from the menu
    /// bar icon and stays up until it is clicked again.
    private var stackOpened = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        installStatusItem()

        monitor.onActionsChanged = { [weak self] in
            self?.syncPopup()
            self?.shareRuns()
            self?.updateStatusBadge()
        }
        cards.onChanged = { [weak self] in self?.syncPopup() }
        monitor.onTokenRevoked = { [weak self] in self?.showMainWindow() }

        // Re-apply every launch, not just the first: an update, a move to a
        // different folder or a login item the user removed by hand all
        // leave the OS out of step with what the setting says.
        applyOpenAtLogin()

        let environment = ProcessInfo.processInfo.environment

        if let path = environment["KINGPROGRESS_SNAPSHOT"] {
            let theme = environment["KINGPROGRESS_SNAPSHOT_THEME"].flatMap(CardTheme.init(rawValue:))
            snapshot(kind: environment["KINGPROGRESS_SNAPSHOT_KIND"] ?? "window", theme: theme, to: path)
            return
        }

        followCardSetting()
        followShareSetting()
        followCardsOnClickSetting()

        if environment["KINGPROGRESS_DEBUG"] != nil {
            Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
                Task { @MainActor in
                    guard let self else { return }
                    let frame = self.statusItem.button?.window?.frame ?? .zero
                    self.log("status item frame: \(frame) visible: \(self.statusItem.isVisible); main window: \(self.mainWindow.map { "\($0.frame) visible \($0.isVisible)" } ?? "none"); \(self.popup.debugDescription)")
                }
            }
        }

        if environment["KINGPROGRESS_DEMO"] == "1" {
            log("demo mode")
            monitor.startDemo()
            if settings.showExternalCards {
                cards.startDemo()
            }
            return
        }

        monitor.start()

        if !monitor.isSignedIn {
            log("not signed in yet - opening the window")
            showMainWindow()
        }
    }

    /// Finder double-click (or `open -a KingProgress`) while it already runs.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showMainWindow()
        return false
    }

    func applicationWillTerminate(_ notification: Notification) {
        monitor.stop()
        clipboard.stop()
        cardServer.stop()
        runStatus.remove()
        popup.hide()
    }

    // MARK: - Status item

    private func installStatusItem() {
        // A new status item lands at the far left of the third-party items,
        // which on a MacBook is under the notch. macOS keeps the position per
        // autosave name in UserDefaults, measured from the right edge; seeding
        // a small value once puts the item next to the system icons. Dragging
        // it (with the command key) still wins afterwards.
        //
        // The Electron version shared this bundle id and left its own position
        // behind under AppKit's automatic name, so the icon stays exactly
        // where it was.
        let positionKey = "NSStatusItem Preferred Position KingProgress"
        if !UserDefaults.standard.bool(forKey: "seededStatusItemPosition") {
            let inherited = UserDefaults.standard.object(forKey: "NSStatusItem Preferred Position Item-0")
            UserDefaults.standard.set(inherited ?? 1, forKey: positionKey)
            UserDefaults.standard.set(true, forKey: "seededStatusItemPosition")
        }

        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        statusItem.autosaveName = "KingProgress"

        if let button = statusItem.button {
            let image = NSImage(named: "MenuBarIcon")
            image?.isTemplate = true
            button.image = image
            button.toolTip = "KingProgress - GitHub Actions Monitor"
            button.target = self
            button.action = #selector(statusItemClicked)
            // A left click opens the window; a right click shows the menu.
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        }
    }

    @objc private func statusItemClicked() {
        if NSApp.currentEvent?.type == .rightMouseUp {
            showStatusMenu()
        } else if settings.cardsOnClick {
            toggleStack()
        } else {
            showMainWindow()
        }
    }

    /// "Cards only on click": a click puts the stack up, the next one puts
    /// it away. With nothing to show there is no stack to open, so the
    /// click opens the window like it always did.
    private func toggleStack() {
        if stackOpened {
            stackOpened = false
            popup.hide()
            return
        }
        guard hasCardsToShow else {
            showMainWindow()
            return
        }
        stackOpened = true
        syncPopup()
    }

    /// The runs that are going right now: queued or running.
    private var activeRunCount: Int {
        monitor.actions.filter { $0.state.isActive }.count
    }

    /// The crown with the number of runs going next to it, so a glance at
    /// the menu bar says whether anything is deploying.
    private func updateStatusBadge() {
        guard let button = statusItem?.button else { return }
        let count = activeRunCount
        if count > 0 {
            statusItem.length = NSStatusItem.variableLength
            button.imagePosition = .imageLeading
            button.attributedTitle = NSAttributedString(string: "\(count)", attributes: [
                .font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .semibold),
                .baselineOffset: 0.5,
            ])
            button.toolTip = count == 1 ? "KingProgress - 1 run going" : "KingProgress - \(count) runs going"
        } else {
            button.title = ""
            button.imagePosition = .imageOnly
            statusItem.length = NSStatusItem.squareLength
            button.toolTip = "KingProgress - GitHub Actions Monitor"
        }
    }

    private func showStatusMenu() {
        let menu = NSMenu()

        menu.addItem(withTitle: "Show Window", action: #selector(showWindowAction), keyEquivalent: "").target = self

        let onClick = menu.addItem(withTitle: "Show Cards Only on Click", action: #selector(toggleCardsOnClickAction), keyEquivalent: "")
        onClick.target = self
        onClick.state = settings.cardsOnClick ? .on : .off

        // An update that is on its way, or waiting for a restart, is worth a
        // line here - this menu is the only part of KingProgress that is
        // always reachable.
        switch updates.model.status {
        case .ready:
            menu.addItem(withTitle: "Restart to update to \(updates.model.newVersion ?? "")", action: #selector(installUpdateAction), keyEquivalent: "").target = self
        case .downloading:
            menu.addItem(withTitle: "Downloading \(updates.model.newVersion ?? "the update")…", action: nil, keyEquivalent: "")
        default:
            break
        }

        if monitor.isSignedIn {
            menu.addItem(withTitle: "Disconnect", action: #selector(disconnectAction), keyEquivalent: "").target = self
        }

        menu.addItem(.separator())
        menu.addItem(withTitle: "Quit KingProgress", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")

        // Attach the menu just long enough to pop it up, so a plain left
        // click keeps opening the window.
        statusItem.menu = menu
        statusItem.button?.performClick(nil)
        statusItem.menu = nil
    }

    @objc private func showWindowAction() {
        showMainWindow()
    }

    @objc private func toggleCardsOnClickAction() {
        settings.setCardsOnClick(!settings.cardsOnClick)
    }

    @objc private func installUpdateAction() {
        updates.installUpdate()
    }

    @objc private func disconnectAction() {
        monitor.signOut()
        popup.hide()
    }

    // MARK: - Main window

    private func showMainWindow() {
        if mainWindow == nil {
            let window = MainWindow()
            fitter.window = window
            window.delegate = self
            // The content reports its height and the fitter sizes the window.
            embed(RootView(
                monitor: monitor,
                updates: updates,
                clipboard: clipboard,
                openURL: { [weak self] url in self?.openGitHub(url) },
                fit: { [weak self] height in self?.fitter.fit(height: height) }
            ), in: window)
            if !window.setFrameUsingName("KingProgressMain") {
                window.center()
            }
            mainWindow = window
        }

        // Show the dock icon while the window is open, like any window.
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        mainWindow?.makeKeyAndOrderFront(nil)
        syncPopup(windowChanged: true)
    }

    private var mainWindowIsShowing: Bool {
        guard let mainWindow else { return false }
        return mainWindow.isVisible && !mainWindow.isMiniaturized
    }

    func windowWillClose(_ notification: Notification) {
        guard (notification.object as? NSWindow) === mainWindow else { return }
        clipboard.stop()
        mainWindow = nil
        fitter.window = nil
        NSApp.setActivationPolicy(.accessory)
        syncPopup()
    }

    func windowDidMiniaturize(_ notification: Notification) {
        syncPopup()
    }

    func windowDidDeminiaturize(_ notification: Notification) {
        syncPopup(windowChanged: true)
    }

    // MARK: - Cards

    /// The window and the cards show the same runs, so having both on screen
    /// is just the same information twice. The window wins while it is open.
    /// Cards from other apps are not in the window, so they stay: while the
    /// window is open, the stack shows only those.
    private func syncPopup(windowChanged: Bool = false) {
        let windowOpen = mainWindowIsShowing
        popup.scope.includesRuns = !windowOpen

        if settings.cardsOnClick {
            // Out of sight until the icon is clicked. An opened stack that
            // ran out of cards closes, so the next card does not pop up
            // unasked.
            if stackOpened, hasCardsToShow {
                popup.show()
            } else {
                if stackOpened {
                    stackOpened = false
                    popup.hideWhenSettled()
                } else {
                    popup.hide()
                }
            }
            return
        }

        if hasCardsToShow {
            popup.show()
        } else if windowOpen, windowChanged {
            // The window just came up over a stack of runs: it takes over
            // from them at once rather than watching them slide away.
            popup.hide()
        } else {
            popup.hideWhenSettled()
        }
    }

    /// Whether the stack would have anything in it: cards from other apps,
    /// or runs while the window is not showing them.
    private var hasCardsToShow: Bool {
        !cards.items.isEmpty || (!mainWindowIsShowing && !monitor.actions.isEmpty)
    }

    /// Switching "cards only on click" either way starts from a closed
    /// stack, and lets the cards that are waiting show up as usual when it
    /// goes off.
    private func followCardsOnClickSetting() {
        _ = withObservationTracking {
            settings.cardsOnClick
        } onChange: { [weak self] in
            Task { @MainActor in self?.followCardsOnClickSetting() }
        }
        stackOpened = false
        syncPopup()
    }

    /// Listens on the card socket while "Show cards from other apps" is on.
    /// Switched off, the socket closes, which takes every client's cards
    /// with it.
    private func followCardSetting() {
        let on = withObservationTracking {
            settings.showExternalCards
        } onChange: { [weak self] in
            Task { @MainActor in self?.followCardSetting() }
        }

        if on {
            cardServer.start()
        } else {
            cardServer.stop()
            cards.removeAll()
        }
    }

    /// Writes runs.json while "Share run status with other apps" is on.
    /// Switched off, the file goes, so no app reads runs that are no
    /// longer kept up to date.
    private func followShareSetting() {
        let on = withObservationTracking {
            settings.shareRunStatus
        } onChange: { [weak self] in
            Task { @MainActor in self?.followShareSetting() }
        }

        sharingRuns = on
        if on {
            shareRuns()
        } else {
            runStatus.remove()
        }
    }

    /// Signed out there is nothing to share, and an empty file would claim
    /// there is nothing running.
    private func shareRuns() {
        guard sharingRuns else {
            return
        }
        if monitor.isSignedIn {
            runStatus.write(runs: monitor.sharedRuns, account: monitor.account?.login)
        } else {
            runStatus.remove()
        }
    }

    /// Only ever opens GitHub, so a card can never send us anywhere else.
    private func openGitHub(_ url: URL) {
        guard url.absoluteString.hasPrefix("https://github.com/") else {
            return
        }
        NSWorkspace.shared.open(url)
    }

    // MARK: - Start at login

    private func applyOpenAtLogin() {
        guard LaunchAtLogin.isInstalled else {
            return
        }
        do {
            try LaunchAtLogin.set(settings.openAtLogin)
        } catch {
            log("could not change the start-at-login setting: \(error.localizedDescription)")
        }
    }

    // MARK: - Snapshot

    /// Development aid: `KINGPROGRESS_SNAPSHOT=/tmp/window.png KingProgress`
    /// renders a view into a window, writes it to that path and quits, which
    /// is how the screenshots in the README are made. Screen recording
    /// permission is not needed, which a screenshot would be.
    /// `KINGPROGRESS_SNAPSHOT_KIND` picks window (default), settings, login or popup;
    /// `KINGPROGRESS_SNAPSHOT_THEME` draws the cards as classic or glass
    /// without changing the setting.
    private func snapshot(kind: String, theme: CardTheme?, to path: String) {
        NSApp.appearance = NSAppearance(named: .darkAqua)
        if let theme {
            settings.previewCardTheme(theme)
        }
        monitor.startDemo(account: Account(login: "octocat", name: "The Octocat", avatarUrl: "", scopes: ["repo", "workflow"]))
        // Runs and cards from other apps, mixed, as the stack shows them.
        cards.startDemo()

        let window = SnapshotWindow(contentRect: NSRect(x: 0, y: 0, width: MainView.width, height: 10), styleMask: [.titled, .fullSizeContentView], backing: .buffered, defer: false)
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.backgroundColor = NSColor(Theme.bg)
        window.appearance = NSAppearance(named: .darkAqua)
        fitter.window = window

        let openURL: (URL) -> Void = { _ in }
        let fit: (CGFloat) -> Void = { [weak self] height in self?.fitter.fit(height: height) }

        let root: AnyView
        switch kind {
        case "login":
            root = AnyView(LoginView(monitor: monitor, clipboard: clipboard, openURL: openURL, fit: fit))
        case "settings":
            root = AnyView(MainView(monitor: monitor, updates: updates, openURL: openURL, fit: fit, initialShowSettings: true))
        case "popup":
            root = AnyView(
                PopupView(monitor: monitor, cards: cards, scope: StackScope(), regions: HitRegions(), onOpen: openURL, hoverPreview: ExternalCards.demoHoverKey)
                    .frame(width: PopupController.width + PopupController.margin * 2, height: Self.popupSnapshotHeight)
                    .background(SnapshotBackdrop(glass: settings.cardTheme == .glass))
                    .environment(\.drawnGlass, true)
            )
        default:
            root = AnyView(MainView(monitor: monitor, updates: updates, openURL: openURL, fit: fit))
        }

        let width = kind == "popup" ? PopupController.width + PopupController.margin * 2 : MainView.width
        embed(root.frame(width: width).ignoresSafeArea().preferredColorScheme(.dark), in: window)
        if kind == "popup" {
            window.setContentSize(NSSize(width: width, height: Self.popupSnapshotHeight))
        }
        window.center()
        window.orderFront(nil)
        snapshotWindow = window

        // The demo takes about twenty seconds to reach "one passed, one
        // failed, one running", which is the picture worth taking.
        let delay = kind == "window" || kind == "popup" ? 19.5 : 2.5

        DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
            guard let view = window.contentView else {
                NSApp.terminate(nil)
                return
            }
            view.layoutSubtreeIfNeeded()
            view.settleMotion()

            guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else {
                NSApp.terminate(nil)
                return
            }

            view.cacheDisplay(in: view.bounds, to: rep)
            try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
            NSApp.terminate(nil)
        }
    }

    /// Tall enough for the demo's three runs and four cards from other apps.
    private static let popupSnapshotHeight: CGFloat = 1000

    private func log(_ message: String) {
        FileHandle.standardError.write(Data("[kingprogress] \(message)\n".utf8))
    }
}

/// What the popup snapshot is taken over. Classic cards sit on a plain dark
/// desktop. Glass needs something behind it to be glass over, so it gets a
/// dark window and a light one with a splash of colour, like any desktop.
private struct SnapshotBackdrop: View {
    let glass: Bool

    var body: some View {
        if glass {
            ZStack(alignment: .topLeading) {
                Color(hex: 0x2b3445)
                RoundedRectangle(cornerRadius: 12)
                    .fill(Color(hex: 0x1c1c1f))
                    .frame(width: 240, height: 860)
                    .offset(x: -40, y: 72)
                RoundedRectangle(cornerRadius: 12)
                    .fill(Color.white)
                    .frame(width: 260, height: 860)
                    .offset(x: 200, y: 72)
                RoundedRectangle(cornerRadius: 8)
                    .fill(Color(hex: 0xff5a5f))
                    .frame(width: 200, height: 120)
                    .offset(x: 228, y: 220)
                RoundedRectangle(cornerRadius: 8)
                    .fill(Color(hex: 0x34c77b))
                    .frame(width: 200, height: 90)
                    .offset(x: 228, y: 560)
            }
        } else {
            Color(hex: 0x1b2028)
        }
    }
}

/// A window that can never take the keyboard, so rendering a snapshot does
/// not swallow whatever someone is typing in another app.
private final class SnapshotWindow: NSWindow {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}
