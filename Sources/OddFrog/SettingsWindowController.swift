import AppKit
import Carbon
import OddFrogCore
import SwiftUI

@MainActor
final class SettingsWindowController: NSWindowController, NSWindowDelegate {
    let pluginsPane = PluginsPaneModel()
    var onChange: ((OddFrogCore.Settings) -> Void)?
    var onAppearance: ((OddFrogCore.Settings.Appearance) -> Void)?
    var onApplyLink: ((CommandItem?, LinkDraft?) throws -> [CommandItem])?
    var onHotkey: ((Hotkey) -> Void)?
    var onNotifications: ((Bool) -> Void)?
    var onInputSource: ((String?) -> Void)?
    var onHints: ((Bool) -> Void)?
    var links: [CommandItem] = []
    /// Item hotkeys declared in config, shown in the Items pane until an override replaces them.
    var defaultHotkeys: [String: Hotkey] {
        get { itemsPane.defaultHotkeys }
        set { itemsPane.defaultHotkeys = newValue }
    }
    /// Why an item's hotkey is not active, keyed by item id.
    var hotkeyConflicts: [String: String] {
        get { itemsPane.hotkeyConflicts }
        set { itemsPane.hotkeyConflicts = newValue }
    }

    private lazy var linkManager = LinkManagerController()
    private let sidebar = SettingsSidebarController()
    private var paneController: NSTabViewController?
    private let general = GeneralPaneModel()
    private let appearancePane = AppearancePaneModel()
    private let itemsPane: ItemsPaneController

    private var currentPane = SettingsPane.general
    private var inputSourcesObserver: (any NSObjectProtocol)?
    private var release: Task<Void, Never>?
    private var lastFrame: NSRect?

    init(icons: IconCache) {
        itemsPane = ItemsPaneController(icons: icons)
        super.init(window: nil)
        wireCallbacks()
    }

    required init?(coder: NSCoder) { nil }

    func present(settings: OddFrogCore.Settings, items: [LauncherItem], hotkey: Hotkey, focusing id: String? = nil) {
        release?.cancel()
        if window == nil { buildWindow() }
        itemsPane.settings = settings
        appearancePane.show(settings.appearance)
        showHotkey(hotkey)
        general.refreshLogin()
        general.refreshPlacement()
        general.showNotifications(settings.notifications.enabled)
        general.refreshNotificationAccess()
        general.showInputSource(settings.launcher.inputSource)
        general.showHints(settings.launcher.showHints)
        let revealing = itemsPane.show(items: items, revealing: id)
        NSApp.activate(ignoringOtherApps: true)
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
        if revealing, let id {
            showPane(.items)
            itemsPane.edit(itemID: id)
        } else {
            showPane(currentPane)
        }
    }

    func update(items: [LauncherItem]) {
        itemsPane.update(items: items)
    }

    func update(pluginSettings: [PluginSetting]) { itemsPane.settings.plugins = pluginSettings }

    func update(appearance: OddFrogCore.Settings.Appearance) {
        itemsPane.settings.appearance = appearance
        appearancePane.show(appearance)
    }

    /// The Items pane saves its whole copy of the settings, so a stale copy would undo changes made in General.
    func update(launcher: OddFrogCore.Settings.Launcher, notifications: OddFrogCore.Settings.Notifications) {
        itemsPane.settings.launcher = launcher
        itemsPane.settings.notifications = notifications
        general.showHints(launcher.showHints)
    }

    func showHotkey(_ hotkey: Hotkey, note: String? = nil) {
        general.show(hotkey, note: note)
    }

    func select(_ pane: SettingsPane) { showPane(pane) }

    func manageLinks() {
        guard let window else { return }
        itemsPane.endEditing(commit: true)
        linkManager.onApply = onApplyLink
        linkManager.present(links: links, for: window)
    }

    func windowWillClose(_ notification: Notification) {
        // Ending the edit makes SwiftUI fields commit their text, which takes a moment after focus leaves them.
        window?.makeFirstResponder(nil)
        release?.cancel()
        release = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled else { return }
            self?.releaseWindow()
        }
    }

    private func releaseWindow() {
        guard let window, !window.isVisible, !window.isMiniaturized else { return }
        lastFrame = window.frame
        // These two outlive the window, so they must leave its controllers first.
        itemsPane.removeFromParent()
        sidebar.removeFromParent()
        paneController = nil
        window.contentViewController = nil
        self.window = nil
    }

    private func wireCallbacks() {
        sidebar.onSelect = { [weak self] pane in self?.showPane(pane) }
        general.onHotkey = { [weak self] hotkey in self?.onHotkey?(hotkey) }
        general.onNotifications = { [weak self] on in self?.onNotifications?(on) }
        general.onInputSource = { [weak self] id in self?.onInputSource?(id) }
        general.onHints = { [weak self] on in self?.onHints?(on) }
        inputSourcesObserver = DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name(kTISNotifyEnabledKeyboardInputSourcesChanged as String), object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.general.refreshInputSources() }
        }
        itemsPane.onChange = { [weak self] in self?.onChange?($0) }
        appearancePane.onChange = { [weak self] appearance in self?.onAppearance?(appearance) }
    }

    /// The window lives only while it is open: its SwiftUI panes hold tens of megabytes.
    private func buildWindow() {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 760, height: 560),
            styleMask: [.titled, .closable, .resizable, .miniaturizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.delegate = self
        let paneController = NSTabViewController()
        paneController.tabStyle = .unspecified
        let generalHost = NSHostingController(rootView: GeneralPaneView(model: general))
        generalHost.sizingOptions = []
        paneController.addChild(generalHost)
        let appearanceHost = NSHostingController(rootView: AppearancePaneView(model: appearancePane))
        appearanceHost.sizingOptions = []
        paneController.addChild(appearanceHost)
        paneController.addChild(itemsPane)
        let pluginsHost = NSHostingController(rootView: PluginsPaneView(model: pluginsPane))
        pluginsHost.sizingOptions = []
        paneController.addChild(pluginsHost)

        let sidebarItem = NSSplitViewItem(sidebarWithViewController: sidebar)
        sidebarItem.canCollapse = false
        let splitController = NSSplitViewController()
        splitController.addSplitViewItem(sidebarItem)
        splitController.addSplitViewItem(NSSplitViewItem(viewController: paneController))

        self.paneController = paneController
        window.contentViewController = splitController
        window.setContentSize(NSSize(width: 760, height: 560))
        window.minSize = NSSize(width: 760, height: 560)
        if let lastFrame { window.setFrame(lastFrame, display: false) } else { window.center() }
        self.window = window
    }

    private func showPane(_ pane: SettingsPane) {
        if currentPane == .items, pane != .items { itemsPane.endEditing(commit: true) }
        sidebar.focus()
        currentPane = pane
        sidebar.selected = pane
        paneController?.selectedTabViewItemIndex = pane.rawValue
        window?.title = pane.title
        guard pane == .items else { return }
        itemsPane.focusFilter()
    }
}
