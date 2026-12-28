import AppKit
import OddFrogCore
import OddFrogBuiltins
import OddFrogPluginAPI
import OddFrogHostServicesAPI
import EventKit

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let calendarService = CalendarService()
    private let remindersService = RemindersService()
    private lazy var plugins = makePluginCoordinator()

    private func makePluginCoordinator() -> PluginCoordinator {
        let registry = HostServiceRegistry()
        registerHostServices(registry)
        let coordinator = PluginCoordinator(services: registry)
        coordinator.builtins = BuiltinProviders.factories
        coordinator.secrets = KeychainSecretStore()
        coordinator.onSecretFailure = { [weak self] _, message in
            self?.report(message)
        }
        return coordinator
    }

    private var pluginTimer: Timer?
    private var calendarObserver: (any NSObjectProtocol)?
    private let icons = IconCache()
    private let notifier = Notifier()
    private let hotkeys = HotKeyManager()
    private let inputSource = InputSourceSwitch()
    private lazy var frecency = FrecencyStore(url: FrecencyStore.defaultURL)
    private let queryHistory = QueryHistoryStore()
    private let status = StatusMenu()
    private let noteStore = StatusNoteStore()
    private var noteExpiry: DispatchWorkItem?
    private lazy var controller = LauncherViewController(icons: icons)
    lazy var panel = LauncherPanel(contentViewController: controller)
    private lazy var executor = ActionExecutor(config: config, frecency: frecency, notifier: notifier)
    lazy var settingsWindow = SettingsWindowController(icons: icons)
    private lazy var documents = DocumentWindowController()
    private lazy var chats = ChatWindowController()
    private lazy var months = MonthWindowController()
    private let configWatcher = ConfigWatcher(path: ConfigLoader.defaultPath)
    private let settingsWatcher = ConfigWatcher(path: SettingsLoader.defaultPath)
    private let packageWatcher = DirectoryWatcher()
    private var migrationReady = false

    private var config = Config.empty
    private var settings = Settings.empty {
        didSet {
            executor.terminal = TerminalChoice(values: settings.plugins.first { $0.id == TerminalChoice.pluginID }?.values)
            plugins.showsEntriesWhenEmpty = settings.launcher.showPlugins
            notifier.isOn = settings.notifications.enabled
            controller.showsHints = settings.launcher.showHints
            settingsWindow.update(launcher: settings.launcher, notifications: settings.notifications)
            if settings.notifications.enabled && !oldValue.notifications.enabled {
                notifier.requestAuthorizationIfNeeded()
            }
            if settings.appearance != oldValue.appearance {
                applyAppearance()
            }
        }
    }
    private var allItems: [LauncherItem] = []
    private var savedSecrets: Set<SecretReference> = []
    private var reportedHotkeys: [String: Hotkey] = [:]
    private var reportedItemHotkeys: [String: String] = [:]
    private var itemHotkeyFailures: [String: String] = [:]
    private var lastWeightsRefresh: Date?
    private var toggleSignal: DispatchSourceSignal?
    private var snapshotSignal: DispatchSourceSignal?

    func applicationDidFinishLaunching(_ notification: Notification) {
        TerminalLauncher.cleanupStaleFiles()
        installMainMenu()
        guard migrateIfNeeded() else { return }
        QueryHistoryStore.removeLegacyFile()
        loadInitialConfig()
        loadInitialSettings()
        notifier.requestAuthorizationIfNeeded()
        wirePanel()
        wirePlugins()
        wireStatusMenu()
        if status.note == nil, let note = noteStore.load() { showNote(note) }
        wireHotkey()
        wireSignals()
        configWatcher.start(lastContents: try? Data(contentsOf: ConfigLoader.defaultPath)) { data in
            DispatchQueue.main.async {
                MainActor.assumeIsolated { delegate.reloadConfig(from: data, source: "config changed") }
            }
        }
        settingsWatcher.start(lastContents: try? Data(contentsOf: SettingsLoader.defaultPath)) { data in
            DispatchQueue.main.async {
                MainActor.assumeIsolated { delegate.reloadSettings(from: data) }
            }
        }
        Task { await refreshWeights() }
        Task { await refreshQueryHistory() }

    }

    private func installMainMenu() {
        let main = NSMenu()

        let app = NSMenu(title: "Odd Frog")
        app.addItem(NSMenuItem(title: "About Odd Frog", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: ""))
        app.addItem(.separator())
        let settingsItem = NSMenuItem(title: "Settings…", action: #selector(openSettings(_:)), keyEquivalent: ",")
        settingsItem.target = self
        app.addItem(settingsItem)
        app.addItem(.separator())
        app.addItem(NSMenuItem(title: "Hide Odd Frog", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h"))
        let hideOthers = NSMenuItem(title: "Hide Others", action: #selector(NSApplication.hideOtherApplications(_:)), keyEquivalent: "h")
        hideOthers.keyEquivalentModifierMask = [.command, .option]
        app.addItem(hideOthers)
        app.addItem(NSMenuItem(title: "Show All", action: #selector(NSApplication.unhideAllApplications(_:)), keyEquivalent: ""))
        app.addItem(.separator())
        app.addItem(NSMenuItem(title: "Quit Odd Frog", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))

        let file = NSMenu(title: "File")
        file.addItem(NSMenuItem(title: "Save", action: #selector(DocumentWindowController.saveDocument(_:)), keyEquivalent: "s"))
        let submit = NSMenuItem(title: "Submit", action: #selector(DocumentWindowController.submitDocument(_:)), keyEquivalent: "\r")
        submit.keyEquivalentModifierMask = [.command]
        file.addItem(submit)
        file.addItem(NSMenuItem(title: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w"))

        let edit = NSMenu(title: "Edit")
        edit.addItem(NSMenuItem(title: "Undo", action: Selector(("undo:")), keyEquivalent: "z"))
        let redo = NSMenuItem(title: "Redo", action: Selector(("redo:")), keyEquivalent: "z")
        redo.keyEquivalentModifierMask = [.command, .shift]
        edit.addItem(redo)
        edit.addItem(.separator())
        edit.addItem(NSMenuItem(title: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x"))
        edit.addItem(NSMenuItem(title: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c"))
        edit.addItem(NSMenuItem(title: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v"))
        edit.addItem(NSMenuItem(title: "Delete", action: #selector(NSText.delete(_:)), keyEquivalent: ""))
        edit.addItem(NSMenuItem(title: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a"))
        edit.addItem(.separator())
        edit.addItem(findMenu())
        edit.addItem(spellingMenu())
        edit.addItem(substitutionsMenu())
        edit.addItem(.separator())
        for writingItem in NSMenuItem.writingToolsItems { edit.addItem(writingItem) }

        let view = NSMenu(title: "View")
        view.addItem(NSMenuItem(title: "Month", action: #selector(MonthWindowController.showMonthView(_:)), keyEquivalent: "1"))
        view.addItem(NSMenuItem(title: "Year", action: #selector(MonthWindowController.showYearView(_:)), keyEquivalent: "2"))
        view.addItem(.separator())
        let previous = NSMenuItem(title: "Previous", action: #selector(MonthWindowController.showPrevious(_:)), keyEquivalent: String(NSEvent.SpecialKey.leftArrow.unicodeScalar))
        previous.keyEquivalentModifierMask = [.command, .option]
        view.addItem(previous)
        let next = NSMenuItem(title: "Next", action: #selector(MonthWindowController.showNext(_:)), keyEquivalent: String(NSEvent.SpecialKey.rightArrow.unicodeScalar))
        next.keyEquivalentModifierMask = [.command, .option]
        view.addItem(next)
        view.addItem(.separator())
        view.addItem(NSMenuItem(title: "Go to Today", action: #selector(MonthWindowController.goToToday(_:)), keyEquivalent: "t"))

        let window = NSMenu(title: "Window")
        window.addItem(NSMenuItem(title: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m"))
        window.addItem(NSMenuItem(title: "Zoom", action: #selector(NSWindow.performZoom(_:)), keyEquivalent: ""))
        window.addItem(.separator())
        window.addItem(NSMenuItem(title: "Bring All to Front", action: #selector(NSApplication.arrangeInFront(_:)), keyEquivalent: ""))

        main.addItem(submenuItem(app))
        main.addItem(submenuItem(file))
        main.addItem(submenuItem(edit))
        main.addItem(submenuItem(view))
        main.addItem(submenuItem(window))
        NSApp.mainMenu = main
        NSApp.windowsMenu = window
    }

    private func submenuItem(_ menu: NSMenu) -> NSMenuItem {
        let item = NSMenuItem()
        item.submenu = menu
        return item
    }

    private func findMenu() -> NSMenuItem {
        let menu = NSMenu(title: "Find")
        menu.addItem(finder("Find…", tag: .showFindInterface, key: "f"))
        let replace = finder("Find and Replace…", tag: .showReplaceInterface, key: "f")
        replace.keyEquivalentModifierMask = [.command, .option]
        menu.addItem(replace)
        menu.addItem(finder("Find Next", tag: .nextMatch, key: "g"))
        let previous = finder("Find Previous", tag: .previousMatch, key: "g")
        previous.keyEquivalentModifierMask = [.command, .shift]
        menu.addItem(previous)
        menu.addItem(finder("Use Selection for Find", tag: .setSearchString, key: "e"))
        menu.addItem(NSMenuItem(title: "Jump to Selection", action: #selector(NSResponder.centerSelectionInVisibleArea(_:)), keyEquivalent: "j"))
        return submenuItem(menu)
    }

    private func finder(_ title: String, tag: NSTextFinder.Action, key: String) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: #selector(NSResponder.performTextFinderAction(_:)), keyEquivalent: key)
        item.tag = tag.rawValue
        return item
    }

    private func spellingMenu() -> NSMenuItem {
        let menu = NSMenu(title: "Spelling and Grammar")
        menu.addItem(NSMenuItem(title: "Show Spelling and Grammar", action: #selector(NSText.showGuessPanel(_:)), keyEquivalent: ":"))
        menu.addItem(NSMenuItem(title: "Check Document Now", action: #selector(NSText.checkSpelling(_:)), keyEquivalent: ";"))
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "Check Spelling While Typing", action: #selector(NSTextView.toggleContinuousSpellChecking(_:)), keyEquivalent: ""))
        menu.addItem(NSMenuItem(title: "Check Grammar With Spelling", action: #selector(NSTextView.toggleGrammarChecking(_:)), keyEquivalent: ""))
        menu.addItem(NSMenuItem(title: "Correct Spelling Automatically", action: #selector(NSTextView.toggleAutomaticSpellingCorrection(_:)), keyEquivalent: ""))
        return submenuItem(menu)
    }

    private func substitutionsMenu() -> NSMenuItem {
        let menu = NSMenu(title: "Substitutions")
        menu.addItem(NSMenuItem(title: "Show Substitutions", action: #selector(NSTextView.orderFrontSubstitutionsPanel(_:)), keyEquivalent: ""))
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "Smart Copy/Paste", action: #selector(NSTextView.toggleSmartInsertDelete(_:)), keyEquivalent: ""))
        menu.addItem(NSMenuItem(title: "Smart Quotes", action: #selector(NSTextView.toggleAutomaticQuoteSubstitution(_:)), keyEquivalent: ""))
        menu.addItem(NSMenuItem(title: "Smart Dashes", action: #selector(NSTextView.toggleAutomaticDashSubstitution(_:)), keyEquivalent: ""))
        menu.addItem(NSMenuItem(title: "Smart Links", action: #selector(NSTextView.toggleAutomaticLinkDetection(_:)), keyEquivalent: ""))
        menu.addItem(NSMenuItem(title: "Data Detectors", action: #selector(NSTextView.toggleAutomaticDataDetection(_:)), keyEquivalent: ""))
        menu.addItem(NSMenuItem(title: "Text Replacement", action: #selector(NSTextView.toggleAutomaticTextReplacement(_:)), keyEquivalent: ""))
        return submenuItem(menu)
    }

    @objc private func openSettings(_ sender: Any?) { showSettings() }

    private func report(_ message: String) {
        status.lastFailure = message
        notifier.failure(message)
    }

    private func loadInitialConfig() {
        let template = Bundle.main.resourceURL?.appendingPathComponent("config.example.toml")
        do {
            try ConfigLoader.ensureExists(at: ConfigLoader.defaultPath, template: template)
            config = try ConfigLoader.load(from: ConfigLoader.defaultPath).config
        } catch {
            report("Config error: \(error). Using defaults.")
            config = .empty
        }
    }

    private func loadInitialSettings() {
        guard FileManager.default.fileExists(atPath: SettingsLoader.defaultPath.path) else { return }
        do {
            settings = try SettingsLoader.load(from: SettingsLoader.defaultPath).settings
        } catch {
            report("Settings error: \(error). Ignoring settings.toml.")
        }
    }

    private func wirePanel() {
        controller.maxResults = config.general.maxResults
        settingsWindow.defaultHotkeys = commandHotkeys
        controller.onSubmit = { [weak self] item, argument, action in
            guard let self else { return }
            if (action ?? item.result.item.primary)?.staysOpen != true { hidePanel() }
            executor.run(item, argument: argument, action: action)
        }
        controller.isAvailable = { action in
            action.kind != .quitApplication || !ActionExecutor.runningApplications(action.value).isEmpty
        }
        controller.onDismiss = { [weak self] in self?.hidePanel() }
        controller.onRecordQuery = { [weak self] query in
            Task { [weak self] in
                guard let self else { return }
                await queryHistory.record(query)
                await refreshQueryHistory()
            }
        }
        controller.onEnterPlugin = { [weak self] item in self?.executor.recordPlugin(item.result) }
        controller.onReveal = { [weak self] item in
            guard let self else { return }
            hidePanel()
            settingsWindow.links = config.commands.filter { if case .url = $0.action { true } else { false } }
        settingsWindow.present(settings: settings, items: allItems, hotkey: hotkeys.current ?? config.general.hotkey, focusing: item.id)
        }
        controller.onSettings = { [weak self] in
            guard let self else { return }
            hidePanel()
            showSettings()
        }
        panel.onKeyEquivalent = { [weak self] event in self?.controller.handleKeyEquivalent(event) ?? false }
        panel.onRowShortcut = { [weak self] event in self?.controller.handleRowShortcut(event) ?? false }
        panel.onCommandHold = { [weak self] held in self?.controller.commandHeld(held) }
        panel.onClose = { [weak self] in self?.controller.closeShortcutList() }
        panel.onCommandUsed = { [weak self] in self?.controller.commandUsed() }
        controller.onHeightChange = { [weak self] height in
            guard let self, panel.isVisible else { return }
            panel.resize(height: height)
        }
        panel.onResignKey = { [weak self] in self?.hidePanel() }
        executor.onFailure = { [weak self] message in
            self?.status.lastFailure = message
        }
        executor.onRecorded = { [weak self] in Task { await self?.refreshWeights() } }
        settingsWindow.onChange = { [weak self] updated in self?.applySettings(updated, persist: true) }
        settingsWindow.onAppearance = { [weak self] appearance in
            guard let self else { return }
            var updated = settings
            updated.appearance = appearance
            applySettings(updated, persist: true)
        }
        settingsWindow.onApplyLink = { [weak self] original, draft in
            guard let self else { throw LinkEditError.message("Settings is no longer available.") }
            return try applyLink(original: original, draft: draft)
        }
        settingsWindow.onHotkey = { [weak self] hotkey in self?.setHotkey(hotkey) }
        settingsWindow.onNotifications = { [weak self] on in
            guard let self else { return }
            var updated = settings
            updated.notifications.enabled = on
            applySettings(updated, persist: true)
        }
        settingsWindow.onInputSource = { [weak self] id in
            guard let self else { return }
            var updated = settings
            updated.launcher.inputSource = id
            applySettings(updated, persist: true)
        }
        settingsWindow.onHints = { [weak self] on in
            guard let self else { return }
            var updated = settings
            updated.launcher.showHints = on
            applySettings(updated, persist: true)
        }
    }

    private func wirePlugins() {
        controller.pluginQuery = { [weak self] query, items, weights, limit in
            guard let self else { return [] }
            guard panel.isVisible else { return SearchEngine.search(query: query, items: items, weights: weights, maxResults: limit) }
            return plugins.search(query, items: items, weights: weights, maxResults: limit)
        }
        plugins.onChange = { [weak self] in
            guard let self else { return }
            rebuildItems()
            updatePluginsPane()
            if panel.isVisible { controller.refresh(keepSelection: true) }
        }
        executor.onActionStarted = { [weak self] result, after in self?.plugins.notifyStarted(result, after: after) }
        executor.onPluginAction = { [weak self] result, argument, action in self?.runPluginAction(result, argument: argument, action: action) }
        documents.performSave = { [weak self] session, revision, text, completion in
            _ = self?.plugins.activate(session.result, action: session.save, argument: nil, text: text, completion: completion)
        }
        documents.performSubmit = { [weak self] session, text in
            self?.runSubmit(session, text: text)
        }
        chats.performSend = { [weak self] session, text, completion in
            self?.plugins.activate(session.result, action: session.send, argument: nil, text: text, completion: completion)
        }
        chats.cancelSend = { [weak self] token in
            self?.plugins.cancelAction(token)
        }
        plugins.onMessageDelta = { [weak self] pluginID, delta in
            self?.chats.apply(delta, pluginID: pluginID)
        }
        settingsWindow.pluginsPane.onReload = { [weak self] in self?.reloadPlugins() }
        settingsWindow.pluginsPane.onToggle = { [weak self] id, enabled in
            guard let self else { return }
            var updated = settings
            updated.plugins.removeAll { $0.id == id }
            guard let package = plugins.packages.first(where: { $0.manifest.id == id }) else { return }
            let previous = package.setting(in: settings.plugins)
            updated.plugins.append(PluginSetting(id: id, enabled: enabled, source: package.source, values: previous?.values, trigger: previous?.trigger, hotkey: previous?.hotkey, rootResults: previous?.rootResults))
            applySettings(updated, persist: true)
        }
        settingsWindow.pluginsPane.onSetting = { [weak self] id, key, value in
            guard let self, let package = plugins.packages.first(where: { $0.manifest.id == id }) else { return }
            var updated = settings
            var setting = package.setting(in: updated.plugins)
                ?? PluginSetting(id: id, enabled: package.isEnabled(settings: settings.plugins), source: package.source)
            var values = setting.values ?? [:]; values[key] = value; setting.values = values
            updated.plugins.removeAll { $0.id == id }; updated.plugins.append(setting)
            applySettings(updated, persist: true)
        }
        settingsWindow.pluginsPane.onSecret = { [weak self] reference, value in
            guard let self else { return }
            if let value { try plugins.secrets.write(value, for: reference) } else { try plugins.secrets.remove(reference) }
            plugins.secretDidChange(pluginID: reference.pluginID)
            refreshSavedSecrets()
            updatePluginsPane()
        }
        settingsWindow.pluginsPane.onTrigger = { [weak self] id, trigger in
            guard let self, let package = plugins.packages.first(where: { $0.manifest.id == id }) else {
                return
            }
            var updated = settings
            var setting = package.setting(in: updated.plugins)
                ?? PluginSetting(id: id, enabled: package.isEnabled(settings: settings.plugins), source: package.source)
            setting.trigger = trigger
            updated.plugins.removeAll { $0.id == id }
            updated.plugins.append(setting)
            applySettings(updated, persist: true)
        }
        settingsWindow.pluginsPane.onRootResults = { [weak self] id, count in
            guard let self, let package = plugins.packages.first(where: { $0.manifest.id == id }) else { return }
            var updated = settings
            var setting = package.setting(in: updated.plugins)
                ?? PluginSetting(id: id, enabled: package.isEnabled(settings: settings.plugins), source: package.source)
            setting.rootResults = count
            updated.plugins.removeAll { $0.id == id }
            updated.plugins.append(setting)
            applySettings(updated, persist: true)
        }
        settingsWindow.pluginsPane.onShowPlugins = { [weak self] show in
            guard let self else { return }
            var updated = settings
            updated.launcher.showPlugins = show
            applySettings(updated, persist: true)
        }
        settingsWindow.pluginsPane.onManageLinks = { [weak self] in
            guard let self else { return }
            settingsWindow.links = config.commands.filter { if case .url = $0.action { true } else { false } }; settingsWindow.manageLinks()
        }
        status.onReloadPlugins = { [weak self] in self?.reloadPlugins(retryHotkeys: true) }
        calendarObserver = NotificationCenter.default.addObserver(forName: .EKEventStoreChanged, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.storeDidChange() }
        }
        NotificationCenter.default.addObserver(self, selector: #selector(storeDidChange), name: NSApplication.didBecomeActiveNotification, object: nil)
        reloadPlugins()
        if let migrated = movePlainSecrets(in: settings.plugins) {
            var updated = settings
            updated.plugins = migrated
            applySettings(updated, persist: true)
        }
    }

    private func movePlainSecrets(in pluginSettings: [PluginSetting]) -> [PluginSetting]? {
        let extracted = SecretMigration.extract(from: pluginSettings, packages: plugins.packages)
        guard !extracted.secrets.isEmpty else { return nil }
        var failed = false
        for (reference, value) in extracted.secrets.sorted(by: { $0.key.account < $1.key.account }) {
            do {
                try plugins.secrets.write(value, for: reference)
                plugins.secretDidChange(pluginID: reference.pluginID)
            } catch {
                failed = true
                report("\(pluginName(reference.pluginID)): could not move \(reference.key) from settings.toml to the Keychain: \(error.localizedDescription)")
            }
        }
        refreshSavedSecrets()
        guard !failed else { return nil }
        Log.write("moved \(extracted.secrets.count) secrets from settings.toml to the Keychain")
        return extracted.settings
    }

    private func reloadPlugins(retryHotkeys: Bool = false) {
        let bundled = Bundle.main.resourceURL?.appendingPathComponent("Plugins", isDirectory: true)
        let user = ConfigLoader.defaultDirectory.appendingPathComponent("plugins", isDirectory: true)
        let discovery = PluginDiscovery.scan(bundled: bundled, user: user)
        plugins.reload(discovery: discovery, settings: settings.plugins)
        refreshSavedSecrets()
        documents.pluginsDidReload()
        chats.pluginsDidReload()
        var watched = discovery.packages.map(\.directory) + [user]
        // Settings and config live beside the plugins folder; watching it would restart every provider on each save.
        if !FileManager.default.fileExists(atPath: user.path) { watched.append(user.deletingLastPathComponent()) }
        for package in discovery.packages {
            if let enumerator = FileManager.default.enumerator(at: package.directory, includingPropertiesForKeys: [.isDirectoryKey]) {
                for case let url as URL in enumerator { watched.append(url) }
            }
        }
        packageWatcher.watch(watched) { [weak self] in Task { @MainActor in self?.reloadPlugins() } }
        // The watcher reloads on any file change, so only an explicit reload repeats a hotkey complaint.
        if retryHotkeys { reportedHotkeys = [:]; reportedItemHotkeys = [:]; itemHotkeyFailures = [:] }
        syncPluginHotkeys()
    }

    private func syncPluginHotkeys() {
        let resolution = PluginHotkeys.resolve(packages: plugins.packages, settings: settings.plugins,
                                               failures: Set(plugins.failures.keys), reserved: config.general.hotkey)
        for id in hotkeys.pluginIDs where resolution.assigned[id] == nil {
            try? hotkeys.apply(nil, for: .plugin(id))
        }
        var requested: [String: Hotkey] = resolution.assigned
        for id in resolution.conflicts.keys {
            if let package = plugins.packages.first(where: { $0.manifest.id == id }), let hotkey = try? package.hotkey(in: settings.plugins) {
                requested[id] = hotkey
            }
        }
        reportedHotkeys = reportedHotkeys.filter { requested[$0.key] == $0.value }
        for (id, message) in resolution.conflicts.sorted(by: { $0.key < $1.key }) where reportedHotkeys[id] != requested[id] {
            reportedHotkeys[id] = requested[id]
            report("\(pluginName(id)): \(message)")
        }
        for (id, hotkey) in resolution.assigned.sorted(by: { $0.key < $1.key }) where reportedHotkeys[id] != hotkey && hotkeys.hotkey(for: .plugin(id)) != hotkey {
            // An item may hold the hotkey a plugin now asks for; the plugin wins and the item is told below.
            if let slot = hotkeys.slot(holding: hotkey), case .item = slot { try? hotkeys.apply(nil, for: slot) }
            do {
                try hotkeys.apply(hotkey, for: .plugin(id))
                Log.write("\(pluginName(id)) hotkey \(hotkey.description) registered")
            } catch {
                reportedHotkeys[id] = hotkey
                report("\(pluginName(id)) hotkey: \(error)")
            }
        }
        syncItemHotkeys()
    }

    /// Items take whatever the launcher and plugins left free, so this runs after `syncPluginHotkeys`.
    private func syncItemHotkeys() {
        let defaults = commandHotkeys
        let requests = ItemHotkeys.requests(settings: settings, defaults: defaults)
        guard !requests.isEmpty || !hotkeys.itemIDs.isEmpty else {
            settingsWindow.hotkeyConflicts = [:]
            return
        }
        var reserved: [Hotkey: String] = [config.general.hotkey: "the launcher"]
        for id in hotkeys.pluginIDs {
            if let hotkey = hotkeys.hotkey(for: .plugin(id)) { reserved[hotkey] = pluginName(id) }
        }
        let resolution = ItemHotkeys.resolve(items: allItems, holding: Set(hotkeys.itemIDs), settings: settings,
                                             defaults: defaults, reserved: reserved)
        for id in hotkeys.itemIDs where resolution.assigned[id] == nil {
            try? hotkeys.apply(nil, for: .item(id))
        }
        reportedItemHotkeys = reportedItemHotkeys.filter { requests[$0.key] == $0.value }
        itemHotkeyFailures = itemHotkeyFailures.filter { reportedItemHotkeys[$0.key] != nil }
        for (id, message) in resolution.conflicts.sorted(by: { $0.key < $1.key }) where reportedItemHotkeys[id] != requests[id] {
            reportedItemHotkeys[id] = requests[id]
            report("\(itemTitle(id)): \(message)")
        }
        for (id, hotkey) in resolution.assigned.sorted(by: { $0.key < $1.key }) where reportedItemHotkeys[id] != requests[id] && hotkeys.hotkey(for: .item(id)) != hotkey {
            do {
                try hotkeys.apply(hotkey, for: .item(id))
                Log.write("\(itemTitle(id)) hotkey \(hotkey.description) registered")
            } catch {
                reportedItemHotkeys[id] = requests[id]
                itemHotkeyFailures[id] = "\(error)"
                report("\(itemTitle(id)) hotkey: \(error)")
            }
        }
        settingsWindow.hotkeyConflicts = resolution.conflicts.merging(itemHotkeyFailures) { conflict, _ in conflict }
    }

    private var commandHotkeys: [String: Hotkey] {
        Dictionary(config.commands.compactMap { command in command.hotkey.map { (command.itemID, $0) } }, uniquingKeysWith: { a, _ in a })
    }

    private func itemTitle(_ id: String) -> String {
        allItems.first { $0.id == id }?.title ?? id
    }

    private func pluginName(_ id: String) -> String {
        plugins.packages.first { $0.manifest.id == id }?.manifest.name ?? id
    }

    /// A plugin may hold the hotkey the launcher is about to take; the launcher wins and the plugin is told.
    private func applyLauncherHotkey(_ hotkey: Hotkey) throws {
        if let slot = hotkeys.slot(holding: hotkey), slot != .launcher {
            try? hotkeys.apply(nil, for: slot)
        }
        try hotkeys.apply(hotkey)
    }

    private func updatePluginsPane() {
        settingsWindow.update(pluginSettings: settings.plugins)
        settingsWindow.pluginsPane.update(packages: plugins.packages, settings: settings.plugins,
                                          failures: plugins.failures, errors: plugins.discoveryErrors,
                                          showPlugins: settings.launcher.showPlugins, savedSecrets: savedSecrets)
    }

    private func refreshSavedSecrets() {
        savedSecrets = Set(plugins.packages.flatMap { package in
            package.manifest.settings.filter { $0.type == .secret }.map { SecretReference(package: package, key: $0.key) }
        }.filter { plugins.secrets.contains($0) })
    }

    @objc private func storeDidChange() {
        Task {
            await calendarService.invalidate()
            await remindersService.invalidate()
            plugins.services.invalidate("calendar.changes@1")
            plugins.services.invalidate("reminders.changes@1")
        }
    }

    private func runPluginAction(_ result: PluginResult, argument: String?, action: PluginAction) {
        let package: PluginPackage
        do { package = try plugins.authorize(result, action: action) }
        catch { report(String(describing: error)); return }
        if action.kind == .callback || action.kind == .service {
            runCallback(result, action: action, argument: argument, text: nil, package: package, record: true)
        } else { executor.runHost(action, result: result, argument: argument) }
    }

    private func runSubmit(_ session: DocumentSession, text: String) {
        guard let submit = session.submit else { return }
        let package: PluginPackage
        do { package = try plugins.authorize(session.result, action: submit) }
        catch { report(String(describing: error)); return }
        runCallback(session.result, action: submit, argument: nil, text: text, package: package, record: false)
    }

    private func runCallback(_ result: PluginResult, action: PluginAction, argument: String?, text: String?, package: PluginPackage, record: Bool) {
        _ = plugins.activate(result, action: action, argument: argument, text: text) { [weak self] response in
            guard let self else { return }
            switch response {
            case .success(let effects):
                applyEffects(effects, result: result, package: package, record: record)
            case .failure(let error):
                if error is CancellationError { return }
                report(String(describing: error))
            }
        }
        status.onCancelAction = { [weak self] in self?.plugins.cancelActions() }
    }

    private func applyEffects(_ effects: PluginEffects, result: PluginResult, package: PluginPackage, record: Bool) {
        if let text = effects.notification { notifier.post(title: result.item.title, body: text, log: .nothing) }
        if effects.paste == true { executor.pasteCopied(name: result.item.title) }
        if record { executor.recordPlugin(result) }
        if let id = effects.closeView { documents.close(viewID: id, pluginID: result.pluginID) }
        guard let view = effects.view else { return }
        switch view.kind {
        case .editor:
            if let save = view.save {
                documents.present(view, save: save, result: result, pluginName: package.manifest.name)
            }
        case .chat:
            if let send = view.send {
                chats.present(view, send: send, result: result, pluginName: package.manifest.name)
            }
        case .month:
            months.present(view)
        }
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls {
            if let request = NotifyURL(url) {
                notifier.post(title: request.title ?? "Odd Frog", body: request.body)
            } else if let request = StatusURL(url) {
                switch request {
                case .show(let note): showNote(note)
                case .clear: showNote(nil)
                }
            } else {
                Log.write("ignored URL: \(url.absoluteString.prefix(200))")
            }
        }
    }

    private func showNote(_ note: StatusNote?) {
        noteExpiry?.cancel()
        noteExpiry = nil
        status.note = note?.text
        noteStore.save(note)
        guard let until = note?.until else { return }
        let expiry = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated { self?.showNote(nil) }
        }
        noteExpiry = expiry
        // Wall time keeps counting while the Mac sleeps.
        DispatchQueue.main.asyncAfter(wallDeadline: .now() + until.timeIntervalSinceNow, execute: expiry)
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if NSApp.currentEvent?.type == .keyDown, let window = NSApp.keyWindow {
            window.performClose(nil)
            return .terminateCancel
        }
        if documents.prepareToTerminate({ ok in NSApp.reply(toApplicationShouldTerminate: ok) }) {
            return .terminateLater
        }
        return .terminateNow
    }

    func applicationWillTerminate(_ notification: Notification) {
        inputSource.restore()
        plugins.stop()
        packageWatcher.stop()
        pluginTimer?.invalidate()
        if let calendarObserver { NotificationCenter.default.removeObserver(calendarObserver) }
    }

    private func wireStatusMenu() {
        status.hotkey = config.general.hotkey
        status.onShow = { [weak self] in self?.togglePanel() }
        status.onClearNote = { [weak self] in self?.showNote(nil) }
        status.onSettings = { [weak self] in self?.showSettings() }
        status.onReloadConfig = { [weak self] in
            guard let self, let data = try? Data(contentsOf: ConfigLoader.defaultPath) else { return }
            configWatcher.markApplied(data)
            reloadConfig(from: data, source: "manual reload")
        }
        status.onOpenConfig = {
            let template = Bundle.main.resourceURL?.appendingPathComponent("config.example.toml")
            _ = try? ConfigLoader.ensureExists(at: ConfigLoader.defaultPath, template: template)
            NSWorkspace.shared.open(ConfigLoader.defaultPath)
        }
        status.onOpenLog = { NSWorkspace.shared.open(Log.url) }
        status.onRescan = { [weak self] in self?.plugins.refreshCatalogs() }
        status.onToggleLogin = { [weak self] in
            do { try LoginItem.toggle() } catch { self?.report("Launch at Login: \(error.localizedDescription)") }
        }
    }

    private func wireHotkey() {
        hotkeys.onPress = { [weak self] slot in
            switch slot {
            case .launcher: self?.togglePanel()
            case .plugin(let id): self?.togglePlugin(id)
            case .item(let id): self?.runItem(id)
            }
        }
        do {
            try applyLauncherHotkey(config.general.hotkey)
            Log.write("hotkey \(config.general.hotkey.description) registered")
        } catch {
            report("Hotkey: \(error)")
            if config.general.hotkey != .default {
                try? applyLauncherHotkey(.default)
                status.hotkey = Hotkey.default
            }
        }
        syncPluginHotkeys()
    }

    private func wireSignals() {
        signal(SIGUSR1, SIG_IGN)
        let toggle = DispatchSource.makeSignalSource(signal: SIGUSR1, queue: .main)
        toggle.setEventHandler { [weak self] in MainActor.assumeIsolated { self?.togglePanel() } }
        toggle.resume()
        toggleSignal = toggle
        signal(SIGUSR2, SIG_IGN)
        let snapshot = DispatchSource.makeSignalSource(signal: SIGUSR2, queue: .main)
        snapshot.setEventHandler { [weak self] in MainActor.assumeIsolated { self?.snapshotPanel() } }
        snapshot.resume()
        snapshotSignal = snapshot
    }

    func reloadConfig(from data: Data, source: String) {
        let text = String(decoding: data, as: UTF8.self)
        let candidate: Config
        do {
            candidate = try ConfigParser.parse(text)
        } catch {
            report("Config not applied (\(source)): \(error)")
            return
        }
        if candidate.general.hotkey != hotkeys.current {
            do {
                try applyLauncherHotkey(candidate.general.hotkey)
            } catch {
                report("Config not applied (\(source)): hotkey \(error)")
                return
            }
        }
        config = candidate
        executor.config = candidate
        status.hotkey = candidate.general.hotkey
        controller.maxResults = candidate.general.maxResults
        settingsWindow.defaultHotkeys = commandHotkeys
        syncPluginHotkeys()
        plugins.refreshCatalogs()
        rebuildItems()
        Log.write("config applied (\(source)): \(candidate.commands.count) commands, hotkey \(candidate.general.hotkey.description)")
    }

    func reloadSettings(from data: Data) {
        do {
            let parsed = try Settings.parse(String(decoding: data, as: UTF8.self))
            applySettings(parsed, persist: false)
            Log.write("settings applied (file changed): \(parsed.plugins.count) packages, \(parsed.items.count) overrides")
        } catch {
            report("Settings not applied: \(error)")
        }
    }

    private func applySettings(_ candidate: Settings, persist requested: Bool) {
        var updated = candidate
        var persist = requested
        if let migrated = movePlainSecrets(in: updated.plugins) {
            updated.plugins = migrated
            persist = true
        }
        do { try plugins.validateSettings(updated.plugins) }
        catch { report("Settings not applied: \(error)"); return }
        let changed = plugins.packages.contains {
            $0.isEnabled(settings: updated.plugins) != $0.isEnabled(settings: settings.plugins)
                || (try? $0.trigger(in: updated.plugins)) != (try? $0.trigger(in: settings.plugins))
        }
        if persist {
            do { settingsWatcher.markApplied(try SettingsLoader.save(updated, to: SettingsLoader.defaultPath)) }
            catch { report("Could not save settings: \(error.localizedDescription)"); return }
        }
        settings = updated
        if changed { reloadPlugins() }
        else {
            do { try plugins.updateSettings(updated.plugins) } catch { report("Settings update failed: \(error)") }
            syncPluginHotkeys()
        }
        rebuildItems()
        updatePluginsPane()
    }

    private func applyAppearance() {
        switch settings.appearance.theme {
        case .system: NSApp.appearance = nil
        case .light: NSApp.appearance = NSAppearance(named: .aqua)
        case .dark: NSApp.appearance = NSAppearance(named: .darkAqua)
        }
        ContentFont.current = ContentFont(settings.appearance)
        controller.applyContentFont()
        chats.applyContentFont()
        documents.applyContentFont()
        settingsWindow.update(appearance: settings.appearance)
    }

    private func refreshWeights() async {
        controller.weights = await frecency.decayedWeights()
        lastWeightsRefresh = Date()
    }

    private func refreshQueryHistory() async {
        controller.history = await queryHistory.snapshot().queries
    }

    private func refreshWeightsIfStale() {
        if let lastWeightsRefresh, Date().timeIntervalSince(lastWeightsRefresh) < 600 { return }
        Task { await refreshWeights() }
    }

    private func rebuildItems() {
        controller.pluginEntries = plugins.pluginEntries
        allItems = plugins.catalogItems
        let items = settings.apply(to: allItems)
        if items != controller.items {
            controller.items = items
        }
        syncItemHotkeys()
        if settingsWindow.window?.isVisible == true {
            settingsWindow.update(items: allItems)
        }
    }

    private func showSettings() {
        settingsWindow.present(settings: settings, items: allItems, hotkey: hotkeys.current ?? config.general.hotkey)
    }

    private func applyLink(original: CommandItem?, draft: LinkDraft?) throws -> [CommandItem] {
        let saved = try LinkEditor.save(to: ConfigLoader.defaultPath, original: original, draft: draft)
        configWatcher.markApplied(saved.contents)
        reloadConfig(from: saved.contents, source: "links settings")
        if let original, draft == nil {
            var updated = settings
            updated.setOverride(ItemOverride(id: CommandItem.itemID(forStableID: original.stableID)))
            applySettings(updated, persist: true)
        }
        settingsWindow.links = saved.config.commands.filter { if case .url = $0.action { true } else { false } }
        return saved.config.commands.filter { if case .url = $0.action { true } else { false } }
    }

    private func setHotkey(_ hotkey: Hotkey) {
        do {
            try applyLauncherHotkey(hotkey)
        } catch {
            settingsWindow.showHotkey(hotkeys.current ?? config.general.hotkey, note: "\(error)")
            return
        }
        config.general.hotkey = hotkey
        status.hotkey = hotkey
        settingsWindow.showHotkey(hotkey)
        syncPluginHotkeys()
        do {
            let path = ConfigLoader.defaultPath
            let text = (try? String(contentsOf: path, encoding: .utf8)) ?? ""
            let data = Data(ConfigLoader.replacingHotkey(in: text, with: hotkey.serialized).utf8)
            try data.write(to: path, options: .atomic)
            configWatcher.markApplied(data)
            Log.write("hotkey \(hotkey.description) set from settings and written to config")
        } catch {
            report("Hotkey applied but config.toml could not be updated: \(error.localizedDescription)")
        }
    }

    private func togglePanel() {
        if panel.isVisible { hidePanel() } else { showPanel() }
    }

    private func runItem(_ id: String) {
        guard let item = controller.items.first(where: { $0.id == id }) else {
            Log.write("item hotkey skipped: \(itemTitle(id)) is not in the launcher")
            return
        }
        if let argument = item.result.item.argument, !argument.optional {
            report("\(item.title) needs an argument, so its hotkey cannot run it. Type it in the launcher instead.")
            return
        }
        if panel.isVisible { hidePanel() }
        executor.run(item)
    }

    private func togglePlugin(_ id: String) {
        guard let package = plugins.packages.first(where: { $0.manifest.id == id }),
              let trigger = try? package.trigger(in: settings.plugins) else { return }
        if panel.isVisible, controller.activeTrigger?.package.manifest.id == id {
            hidePanel()
            return
        }
        showPanel(query: trigger.launchQuery)
    }

    private func showPanel(query: String = "") {
        controller.prepareForShow()
        panel.present(height: controller.preferredHeight)
        // Plugins answer only while the panel is visible, so a prefilled trigger is set once it is.
        if !query.isEmpty { controller.setQuery(query) }
        let focused = controller.focusField()
        inputSource.select(settings.launcher.inputSource)
        Log.write("panel shown key=\(panel.isKeyWindow) focus=\(focused) results=\(controller.results.count)")
        refreshWeightsIfStale()
    }

    private func hidePanel() {
        plugins.cancel()
        controller.clearTransientResults()
        panel.dismiss()
        inputSource.restore()
    }

    private func snapshotPanel() {
        let logs = Log.url.deletingLastPathComponent()
        let command = (try? String(contentsOf: logs.appendingPathComponent("odd-frog-query.txt"), encoding: .utf8))?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if command.hasPrefix("@settings") {
            showSettings()
            let name = command.dropFirst(9).trimmingCharacters(in: .whitespaces)
            if let pane = SettingsPane.allCases.first(where: { $0.title.lowercased() == name }) { settingsWindow.select(pane) }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                MainActor.assumeIsolated {
                    delegate.recordWindowNumber(of: delegate.settingsWindow.window, to: logs.appendingPathComponent("odd-frog-settings.window"))
                }
            }
            return
        }
        guard panel.isVisible else {
            Log.write("snapshot skipped: panel not visible")
            return
        }
        if command.hasPrefix("@run ") {
            controller.searchField.stringValue = String(command.dropFirst(5))
            controller.refresh()
            if let first = controller.results.first {
                Log.write("debug run: \(first.item.title) argument=\(first.argument ?? "-")")
                hidePanel()
                executor.run(first.item, argument: first.argument)
            }
            return
        }
        if !command.isEmpty {
            // A chip left from the previous query would swallow this one.
            controller.leavePlugin()
            controller.searchField.stringValue = command
            // Same path as typing, so a trigger such as `clip ` becomes the plugin chip.
            controller.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification))
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
            MainActor.assumeIsolated {
                delegate.recordWindowNumber(of: delegate.panel, to: logs.appendingPathComponent("odd-frog-panel.window"))
            }
        }
    }

    func recordWindowNumber(of window: NSWindow?, to url: URL) {
        guard let window, window.isVisible else {
            Log.write("snapshot skipped: nothing to capture")
            return
        }
        window.displayIfNeeded()
        do {
            try String(window.windowNumber).write(to: url, atomically: true, encoding: .utf8)
            Log.write("snapshot window \(window.windowNumber) written to \(url.path)")
        } catch {
            Log.write("snapshot failed: \(error)")
        }
    }
}

extension AppDelegate {
    private func migrateIfNeeded() -> Bool {
        do {
            let bundled = Bundle.main.resourceURL?.appendingPathComponent("Plugins")
            let discovery = PluginDiscovery.scan(bundled: bundled, user: ConfigLoader.legacyDirectory.appendingPathComponent("plugins"))
            try V2Migration.migrate(packages: discovery.packages)
            migrationReady = true
            status.onRetryMigration = nil
            return true
        } catch {
            status.lastFailure = "Migration failed: \(error). Fix the original file and select Retry Migration."
            status.onRetryMigration = { [weak self] in self?.applicationDidFinishLaunching(Notification(name: NSApplication.didFinishLaunchingNotification)) }
            notifier.failure(status.lastFailure!)
            return false
        }
    }

    private func registerAppleNotesServices(_ registry: HostServiceRegistry) {
        let notes = AppleNotesService()
        registry.register("applenotes.read@1", activationRequired: true) { params, _ in
            let query = try params.decode(NotesQuery.self)
            guard query.isValid() else { throw RPCError("params", "Invalid notes query.") }
            return try .encode(try await notes.read(query))
        }
        registry.register("applenotes.create@1", activationRequired: true) { params, _ in
            guard let text = params["text"].string, NoteText.isValid(text) else {
                throw RPCError("params", "A note needs text, up to \(NoteText.maximumLength) characters.")
            }
            let title = try await notes.create(text: text)
            return try .encode(PluginEffects(notification: "Apple Note added: \(title)"))
        }
        registry.register("applenotes.append@1", activationRequired: true) { params, _ in
            let append = try params.decode(NoteAppend.self)
            guard NoteText.isValid(append.text) else { throw RPCError("params", "Nothing to add.") }
            let title = try await notes.append(append)
            return try .encode(PluginEffects(notification: "Apple Note updated: \(title)"))
        }
    }

    private func registerHostServices(_ registry: HostServiceRegistry) {
        let calendar = calendarService, reminders = remindersService
        registry.register("calendar.read@1") { [weak registry] params, context in
            registry?.subscribe(context, to: "calendar.changes@1")
            return try .encode(await calendar.snapshot(for: params.decode(CalendarRange.self)))
        }
        registry.register("calendar.access@1", activationRequired: true) { _, _ in
            _ = try await calendar.requestAccess()
            return try .encode(PluginEffects(refreshQuery: true))
        }
        registry.register("calendar.create@1", activationRequired: true) { params, _ in
            let draft = try params.decode(CalendarEventDraft.self)
            let name = try await calendar.create(draft)
            return try .encode(PluginEffects(notification: "Added to \(name): \(draft.title)", refreshQuery: true))
        }
        registry.register("reminders.read@1") { [weak registry] params, context in
            registry?.subscribe(context, to: "reminders.changes@1")
            return try .encode(await reminders.snapshot(for: params.decode(RemindersScope.self)))
        }
        registry.register("reminders.access@1", activationRequired: true) { _, _ in
            _ = try await reminders.requestAccess()
            return try .encode(PluginEffects(refreshQuery: true))
        }
        registry.register("reminders.complete@1", activationRequired: true) { params, _ in
            guard let id = params["id"].string, !id.isEmpty else { throw RPCError("params", "A reminder ID is required.") }
            let title = try await reminders.complete(id: id)
            return try .encode(PluginEffects(notification: "Completed: \(title)", refreshQuery: true))
        }
        registry.register("reminders.reschedule@1", activationRequired: true) { params, _ in
            let change = try params.decode(ReminderReschedule.self)
            guard !change.id.isEmpty else { throw RPCError("params", "A reminder ID is required.") }
            let title = try await reminders.reschedule(change)
            return try .encode(PluginEffects(notification: "Rescheduled: \(title)", refreshQuery: true))
        }
        registry.register("reminders.create@1", activationRequired: true) { params, _ in
            guard let draft = try? params.decode(ReminderDraft.self), draft.isValid() else {
                throw RPCError("params", "Reminder title must contain 1–500 characters.")
            }
            let list = try await reminders.create(draft)
            return try .encode(PluginEffects(notification: "Added to \(list): \(draft.trimmedTitle)", refreshQuery: true))
        }
        NotesService(directory: StoragePaths.support.appendingPathComponent("plugins/notes", isDirectory: true)).register(in: registry)
        registerAppleNotesServices(registry)
        registry.register("windows.perform@1", activationRequired: true) { [weak self] params, context in
            guard let self, let id = params["action"].string,
                  let action = WindowAction.serviceAction(id) else { throw RPCError("params", "Unknown window operation.") }
            let step = settings.plugins.first { $0.id == context.pluginID }?.values?["cascade_step"]?.number ?? 32
            switch executor.windows.perform(action, cascadeStep: CGFloat(step)) {
            case .done: return try .encode(PluginEffects())
            case .failed(let message): throw RPCError("window", message)
            case .needsAccessibility: throw RPCError("permission", "Allow Odd Frog in System Settings › Privacy & Security › Accessibility, then retry.")
            }
        }
        registry.register("links.manage@1", activationRequired: true) { [weak self] _, _ in
            guard let self else { throw CancellationError() }
            showSettings(); settingsWindow.manageLinks()
            return try .encode(PluginEffects())
        }
        registry.register("links.read@1") { _, _ in try LinkService.read(from: ConfigLoader.defaultPath) }
        registry.register("links.write@1", activationRequired: true) { [weak self] params, _ in
            let result = try LinkService.write(params, to: ConfigLoader.defaultPath)
            if let self { reloadConfig(from: try Data(contentsOf: ConfigLoader.defaultPath), source: "links service") }
            return result
        }
    }
}
