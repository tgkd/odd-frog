import Foundation
import OddFrogPluginAPI

@MainActor public final class PluginCoordinator {
    public typealias BuiltinProviderFactory = @Sendable () -> any ProviderHandler
    public var builtins: [String: BuiltinProviderFactory] = [:]
    public private(set) var packages: [PluginPackage] = []
    public private(set) var discoveryErrors: [String] = []
    public private(set) var failures: [String: String] = [:]
    public private(set) var settings: [PluginSetting] = []
    public private(set) var catalogs: [String: [PluginResult]] = [:]
    public var onChange: (() -> Void)?
    public var onMessageDelta: ((String, PluginMessageDelta) -> Void)?
    public let services: HostServiceRegistry
    public var secrets: any SecretStore = MemorySecretStore() { didSet { secretReads = [:] } }
    public var onSecretFailure: ((String, String) -> Void)?
    private var generation = UUID()
    private var queryGeneration = UUID()
    private var processes: [String: any ProviderTransport] = [:]
    private var initialization: [String: Task<Void, any Error>] = [:]
    private var requests: [String: Int] = [:]
    /// Names the running provider of a package, so a late report about a replaced one is ignored.
    private var runs: [String: UUID] = [:]
    private var crashes: [String: Int] = [:]
    private static let maxCrashes = 3
    private static let restartedCode = "restarted"
    private var catalogDirty = Set<String>()
    private var settingsTasks: [String: Task<Void, Never>] = [:]
    private var catalogTasks: [String: Task<Void, Never>] = [:]
    private var actionTasks: [UUID: Task<Void, Never>] = [:]
    private var queryTask: Task<Void, Never>?
    private var currentQuery: String?
    private var currentLimit = 8
    private var live: [String: [PluginResult]] = [:]
    private var queryErrors: [String: String] = [:]
    private var completed = Set<String>()
    private var answerDeadline = ContinuousClock.now
    private var queryStartedAt = ContinuousClock.now
    private static let loadingDelay: Duration = .milliseconds(300)
    private static let answerWait: Duration = .milliseconds(150)
    private var contexts: [String: PluginContext] = [:]
    private var secretReads: [String: (id: UUID, task: Task<[String: String], Never>)] = [:]
    public init(services: HostServiceRegistry) {
        self.services = services
        services.onInvalidation = { [weak self] context in
            guard let self, context.generation == generation else { return }
            invalidate()
        }
    }
    public var catalogItems: [LauncherItem] {
        pluginEntries.map { LauncherItem.plugin(entryRow($0.package, trigger: $0.trigger)) }
            + packages.flatMap { catalogs[$0.manifest.id] ?? [] }.map(LauncherItem.plugin)
    }
    /// Lists the enabled exclusive plugins when nothing is typed, so the user can see what the launcher can do.
    public var showsEntriesWhenEmpty = true
    private var enabled: [PluginPackage] { packages.filter { $0.isEnabled(settings: settings) && failures[$0.manifest.id] == nil } }
    /// Item ID of the synthesized row that opens an exclusive plugin from the root search.
    public static let entryItemID = "host-plugin"
    /// Enabled exclusive plugins the launcher can enter, with their resolved triggers.
    public var pluginEntries: [(package: PluginPackage, trigger: PluginTrigger)] {
        enabled.compactMap { package in
            guard package.manifest.activation == .exclusive, let trigger = try? package.trigger(in: settings) else { return nil }
            return (package, trigger)
        }
    }
    /// The plugin a root search row enters, or nil for a regular result.
    public func pluginEntry(for item: LauncherItem) -> (package: PluginPackage, trigger: PluginTrigger)? {
        guard item.result.item.id == Self.entryItemID else { return nil }
        return pluginEntries.first { $0.package.manifest.id == item.result.pluginID }
    }
    private func entryRow(_ package: PluginPackage, trigger: PluginTrigger) -> PluginResult {
        let hotkey = (try? package.hotkey(in: settings))?.description
        let subtitle = ([trigger.text] + [hotkey].compactMap { $0 }).joined(separator: " · ")
        let item = PluginItem(id: Self.entryItemID, title: package.manifest.name, subtitle: subtitle, kind: "Plugin",
                              symbol: "puzzlepiece.extension", aliases: [trigger.text], history: true)
        return PluginResult(pluginID: package.manifest.id, item: item, generation: generation, catalog: true, directory: package.directory)
    }
    public func reload(discovery: PluginDiscovery, settings: [PluginSetting], storage: URL? = nil, config: URL? = nil) {
        stop()
        packages = discovery.packages.sorted { a, b in a.manifest.order == b.manifest.order ? a.manifest.id < b.manifest.id : a.manifest.order < b.manifest.order }; discoveryErrors = discovery.errors; self.settings = settings; failures = [:]
        let selected = packages.filter { $0.isEnabled(settings: settings) }
        let exclusives = selected.filter { $0.manifest.activation == .exclusive }
        for (index, a) in exclusives.enumerated() {
            guard let trigger = try? a.trigger(in: settings) else {
                continue
            }
            for b in exclusives.dropFirst(index + 1) {
                guard let other = try? b.trigger(in: settings), trigger.conflicts(with: other) else {
                    continue
                }
                failures[a.manifest.id] = "Exclusive trigger conflicts with \(b.manifest.name)."
                failures[b.manifest.id] = "Exclusive trigger conflicts with \(a.manifest.name)."
            }
        }
        for package in packages {
            let m = package.manifest, id = m.id
            if m.apiVersion != PluginProtocol.version { failures[id] = "Unsupported plugin API \(m.apiVersion). Upgrade this package to API 2."; continue }
            let missing = Set(m.capabilities).subtracting(services.capabilities)
            if !missing.isEmpty { failures[id] = "Unsupported capabilities: \(missing.sorted().joined(separator: ", "))."; continue }
            if m.mode != .declarative && !(package.bundled && builtins[id] != nil) {
                if package.bundled && m.executable == nil {
                    failures[id] = "No built-in provider for \(id)."
                    continue
                }
                if m.executable == nil || !FileManager.default.isExecutableFile(atPath: package.executable.path) {
                    failures[id] = "Missing or non-executable provider: \(m.executable ?? "")."
                    continue
                }
            }
            do {
                _ = try package.trigger(in: settings)
                _ = try package.hotkey(in: settings)
                let values = package.setting(in: settings)?.values ?? [:]
                contexts[id] = PluginContext(settings: try m.validatedSettings(values),
                                             storagePath: (storage ?? StoragePaths.support).appendingPathComponent("plugins/\(id)").path,
                                             configPath: (config ?? ConfigLoader.defaultPath).path)
                try validateItems(m.commands, package: package)
            } catch { failures[id] = String(describing: error) }
        }
        for package in enabled {
            catalogs[package.manifest.id] = wrap(package.manifest.commands, package: package, catalog: true)
            if package.manifest.catalog { refreshCatalog(package) }
            else if package.manifest.background { let _ = initialize(package) }
        }
        onChange?()
    }
    public func cancel() {
        queryGeneration = UUID(); queryTask?.cancel(); queryTask = nil
        currentQuery = nil; live = [:]; completed = []; queryErrors = [:]
    }
    public func stop() {
        services.cancelSubscriptions(generation: generation)
        cancel(); generation = UUID()
        for task in initialization.values { task.cancel() }; initialization = [:]
        for task in settingsTasks.values { task.cancel() }; settingsTasks = [:]
        catalogDirty = []
        for task in catalogTasks.values { task.cancel() }; catalogTasks = [:]
        for task in actionTasks.values { task.cancel() }; actionTasks = [:]
        for process in processes.values { Task { await process.stop() } }; processes = [:]; runs = [:]; crashes = [:]
        catalogs = [:]; contexts = [:]; secretReads = [:]
    }
    public func invalidate() {
        queryGeneration = UUID(); queryTask?.cancel(); queryTask = nil; currentQuery = nil
        // Retain visible rows until the refreshed query completes.
        completed = []; queryErrors = [:]
        onChange?()
    }
    public func refreshCatalogs() { for package in enabled where package.manifest.catalog { refreshCatalog(package) } }
    private func process(_ package: PluginPackage) -> any ProviderTransport {
        let id = package.manifest.id
        if let process = processes[id] { return process }
        let token = generation, run = UUID()
        let event: PluginProcess.Event = { [weak self] method, params in
            await self?.event(method, params: params, package: package, generation: token, run: run)
        }
        let transport: any ProviderTransport
        if package.bundled, !runsSeparately(package), let factory = builtins[id] {
            transport = LocalProvider(handler: factory(), event: event)
        } else {
            transport = PluginProcess(executable: package.executable, persistent: package.manifest.mode == .persistent, event: event)
        }
        processes[id] = transport; runs[id] = run
        return transport
    }
    /// A bundled package that ships its own executable runs in it, so its memory can be given back.
    private func runsSeparately(_ package: PluginPackage) -> Bool {
        package.bundled && package.manifest.executable != nil && FileManager.default.isExecutableFile(atPath: package.executable.path)
    }
    private func event(_ method: String, params: JSONValue, package: PluginPackage, generation token: UUID, run: UUID) {
        guard token == generation, runs[package.manifest.id] == run, package.isEnabled(settings: settings) else { return }
        switch method {
        case "catalogChanged": if package.manifest.catalog { refreshCatalog(package) }
        case "queryInvalidated": invalidate()
        case "idle": retire(package)
        case "messageDelta":
            do {
                let delta = try params.decode(PluginMessageDelta.self)
                onMessageDelta?(package.manifest.id, delta)
            } catch {
                fail(package, error: RPCError("protocol", "Invalid messageDelta event."))
            }
        case "failure":
            guard !restart(package, after: run) else { return }
            fail(package, error: RPCError("protocol", params.string ?? "Provider failed."))
        default: break
        }
    }
    /// Stops a provider that has nothing to do. The next request starts and initializes a new one.
    private func retire(_ package: PluginPackage) {
        let id = package.manifest.id
        guard requests[id, default: 0] == 0 else { return }
        discard(id)
    }
    /// Lets the next request start a new process after a crash or a timeout of a bundled provider: nobody
    /// should have to reload plugins because of one slow disk. Returns false when it keeps failing.
    private func restart(_ package: PluginPackage, after run: UUID?) -> Bool {
        let id = package.manifest.id
        guard runsSeparately(package), failures[id] == nil else { return false }
        // Every request in flight reports the same crash, and so does the event.
        guard runs[id] == run else { return true }
        crashes[id, default: 0] += 1
        guard crashes[id, default: 0] < Self.maxCrashes else { return false }
        discard(id)
        return true
    }
    private func discard(_ id: String) {
        guard let process = processes.removeValue(forKey: id) else { return }
        runs[id] = nil; initialization[id] = nil
        Task { await process.stop() }
    }
    private func initialize(_ package: PluginPackage) -> Task<Void, any Error> {
        let id = package.manifest.id
        if let task = initialization[id] { return task }
        let token = generation
        let task = Task { [weak self] in
            guard let self else { throw CancellationError() }
            do {
                let result = try await perform("initialize", package: package, params: .object([:]), timeout: .seconds(30))
                guard result["apiVersion"].number == 2 else { throw RPCError("protocol", "Initialization must acknowledge API 2.") }
            } catch {
                if token == generation, !(error is CancellationError) { fail(package, error: error) }
                throw error
            }
        }
        initialization[id] = task; return task
    }
    private func refreshCatalog(_ package: PluginPackage) {
        let id = package.manifest.id, token = generation
        guard catalogTasks[id] == nil else { catalogDirty.insert(id); return }
        catalogTasks[id] = Task { [weak self] in
            guard let self else { return }
            defer {
                if token == generation {
                    catalogTasks[id] = nil
                    if catalogDirty.remove(id) != nil && failures[id] == nil { refreshCatalog(package) }
                }
            }
            do {
                try await initialize(package).value
                let result = try await perform("catalog", package: package, params: .object([:]), timeout: .seconds(30))
                let items = try result.decode([PluginItem].self)
                try validateItems(package.manifest.commands + items, package: package)
                guard token == generation, !Task.isCancelled else { return }
                catalogs[id] = wrap(package.manifest.commands + items, package: package, catalog: true)
                onChange?()
            } catch {
                guard token == generation, !(error is CancellationError) else { return }
                fail(package, error: error)
            }
        }
    }
    private func perform(_ method: String, package: PluginPackage, params: JSONValue, timeout: Duration?, activated: Bool = false) async throws -> JSONValue {
        let token = generation, id = package.manifest.id
        requests[id, default: 0] += 1
        defer { requests[id, default: 1] -= 1 }
        // The provider may have been retired after the caller saw it initialized.
        if method != "initialize" {
            repeat {
                try await initialize(package).value
                guard isCurrent(package, token: token) else { throw CancellationError() }
            } while processes[id] == nil
        }
        let secretValues = await resolveSecrets(package)
        guard token == generation else { throw CancellationError() }
        var requestContext = contexts[package.manifest.id] ?? PluginContext()
        for (key, value) in secretValues where requestContext.settings[key] != nil { requestContext.settings[key] = .string(value) }
        var fields: [String: JSONValue] = ["context": try .encode(requestContext), "input": params]
        fields["apiVersion"] = .number(2)
        let registry = services
        let context = HostServiceRegistry.Context(pluginID: package.manifest.id, generation: token, activated: activated)
        let transport = process(package), run = runs[id], result: JSONValue
        do {
            result = try await transport.request(method, params: .object(fields), timeout: timeout) { [weak self] capability, params in
                guard await self?.isCurrent(package, token: token) == true else { throw CancellationError() }
                return try await registry.invoke(capability, params: params, context: context, declared: package.manifest.capabilities)
            }
        } catch let error as RPCError where error.code == "protocol" && token == generation && restart(package, after: run) {
            throw RPCError(Self.restartedCode, "\(package.manifest.name) stopped responding and will start again. Try again.")
        }
        guard isCurrent(package, token: token) else { throw CancellationError() }
        if method != "initialize" { crashes[id] = nil }
        return result
    }
    private func visibleSecrets(_ package: PluginPackage) -> [PluginSettingDefinition] {
        guard let settings = contexts[package.manifest.id]?.settings else { return [] }
        return package.manifest.settings.filter { $0.type == .secret && $0.isVisible { settings[$0] } }
    }
    private func resolveSecrets(_ package: PluginPackage) async -> [String: String] {
        let definitions = visibleSecrets(package)
        guard !definitions.isEmpty else { return [:] }
        let id = package.manifest.id
        let task = secretReads[id]?.task ?? startSecretRead(package, definitions: definitions)
        let values = await task.value
        let visible = Set(visibleSecrets(package).map(\.key))
        return values.filter { visible.contains($0.key) }
    }
    private func startSecretRead(_ package: PluginPackage, definitions: [PluginSettingDefinition]) -> Task<[String: String], Never> {
        let id = package.manifest.id, readID = UUID(), token = generation, store = secrets
        let requests = definitions.map { (key: $0.key, title: $0.title, reference: SecretReference(package: package, key: $0.key)) }
        let task = Task { [weak self] in
            let outcomes = await Task.detached {
                requests.map { request in (request.key, request.title, Result { try store.read(request.reference) }) }
            }.value
            var values: [String: String] = [:]
            for (key, title, outcome) in outcomes {
                switch outcome {
                case .success(let value):
                    if let value, !value.isEmpty { values[key] = value }
                case .failure(let error):
                    guard let self, token == generation, secretReads[id]?.id == readID else { continue }
                    onSecretFailure?(id, "\(package.manifest.name) could not read \"\(title)\" from the Keychain: \(error). Enter it again in Settings › Plugins.")
                }
            }
            return values
        }
        secretReads[id] = (readID, task)
        return task
    }
    private func isCurrent(_ package: PluginPackage, token: UUID) -> Bool {
        token == generation && package.isEnabled(settings: settings) && failures[package.manifest.id] == nil
    }
    /// Cached catalog ranking is synchronous. Live answers preserve provider and row ordering.
    public func search(_ query: String, items: [LauncherItem], weights: [String: Double], maxResults: Int) -> [RankedItem] {
        let applicable = packages.filter { $0.isEnabled(settings: settings) && $0.query(from: query, settings: settings) != nil }
        let exclusive = applicable.filter { $0.manifest.activation == .exclusive }
        let providers = exclusive.isEmpty ? applicable : exclusive
        let maxResults = exclusive.compactMap(\.manifest.maxResults).reduce(maxResults, max)
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let rooted: [(package: PluginPackage, limit: Int)] = exclusive.isEmpty && !trimmed.isEmpty ? enabled.compactMap {
            guard $0.manifest.activation == .exclusive, $0.query(from: query, settings: settings) == nil,
                  let limit = try? $0.rootResults(in: settings), limit > 0 else { return nil }
            return ($0, limit)
        } : []
        if currentQuery != query || currentLimit != maxResults {
            let same = currentQuery == nil
            queryTask?.cancel(); queryGeneration = UUID(); currentQuery = query; currentLimit = maxResults
            if !same { live = [:] }; completed = []; queryErrors = [:]
            queryStartedAt = .now
            let token = queryGeneration, packageToken = generation
            queryTask = Task { [weak self] in
                // The first query after opening the launcher runs at once; later keystrokes are debounced.
                do { if !same { try await Task.sleep(for: .milliseconds(75)) }; try Task.checkCancellation() } catch { return }
                guard let self else { return }
                answerDeadline = .now + Self.answerWait
                Task { [weak self] in
                    // Redraw when held root rows stop waiting, and again when a slow plugin earns its loading row.
                    for delay in [Self.answerWait, Self.loadingDelay - Self.answerWait] {
                        try? await Task.sleep(for: delay)
                        guard let self, token == queryGeneration else { return }
                        onChange?()
                    }
                }
                await withTaskGroup(of: Void.self) { group in
                    for package in providers where failures[package.manifest.id] == nil { group.addTask { await self.runQuery(package, query: query, limit: maxResults, token: token, packageToken: packageToken) } }
                    for (package, limit) in rooted { group.addTask { await self.runQuery(package, query: query, limit: limit, root: true, token: token, packageToken: packageToken) } }
                }
            }
        }
        let ranked = exclusive.isEmpty ? SearchEngine.search(query: query, items: items, weights: weights, maxResults: maxResults) : []
        let normal = providers.filter { $0.manifest.activation != .fallback }
        var answer = normal.flatMap { live[$0.manifest.id] ?? [] }.map { RankedItem(item: .plugin($0), lexical: 0, weight: 0, exactAlias: false) }
        answer += ranked
        if answer.isEmpty && normal.allSatisfy({ completed.contains($0.manifest.id) || failures[$0.manifest.id] != nil }) && providers.allSatisfy({ completed.contains($0.manifest.id) || failures[$0.manifest.id] != nil }) {
            answer = providers.filter { $0.manifest.activation == .fallback }.flatMap { live[$0.manifest.id] ?? [] }
                .map { RankedItem(item: .plugin($0), lexical: 0, weight: 0, exactAlias: false) }
        }
        if trimmed.isEmpty && showsEntriesWhenEmpty {
            answer = Self.fitEntries(into: answer, entries: items.filter { pluginEntry(for: $0) != nil }, limit: maxResults)
        }
        // Root rows own their slots: catalog matches would otherwise fill the whole list and push them out.
        let shownRoots = rootRowsAllowed(providers: providers) ? rooted : []
        let rootRows = shownRoots.flatMap { Array((live[$0.package.manifest.id] ?? []).prefix($0.limit)) }
            .map { RankedItem(item: .plugin($0), lexical: 0, weight: 0, exactAlias: false) }
        if !rootRows.isEmpty { answer = Array(answer.prefix(max(1, maxResults - rootRows.count))) + rootRows }
        if answer.isEmpty, let package = exclusive.first {
            let error = failures[package.manifest.id] ?? queryErrors[package.manifest.id]
            if let error { answer = status(package, title: "\(package.manifest.name): \(error)") }
            else if !completed.contains(package.manifest.id), ContinuousClock.now - queryStartedAt >= Self.loadingDelay { answer = status(package, title: "Loading \(package.manifest.name)…") }
        }
        return Array(answer.prefix(maxResults))
    }
    /// Root rows suit a name or an address, not a query a live plugin answered outright. They wait a moment
    /// for live answers, so a calculation does not push them in and then out.
    private func rootRowsAllowed(providers: [PluginPackage]) -> Bool {
        let answering = providers.filter { $0.manifest.activation == .live }
        if answering.contains(where: { (live[$0.manifest.id] ?? []).contains { $0.item.answer == true } }) { return false }
        // Rows kept through an invalidation stand in until the refreshed answer arrives, so only a new query waits.
        let pending = answering.contains { live[$0.manifest.id] == nil && failures[$0.manifest.id] == nil }
        return !pending || ContinuousClock.now >= answerDeadline
    }
    /// Keeps every plugin entry visible in the empty launcher: recents fill only the slots the entries leave free.
    private static func fitEntries(into recents: [RankedItem], entries: [LauncherItem], limit: Int) -> [RankedItem] {
        var kept: [RankedItem] = []
        for recent in recents {
            let candidate = kept + [recent], shown = Set(candidate.map(\.item.id))
            if candidate.count + entries.filter({ !shown.contains($0.id) }).count <= limit { kept = candidate }
        }
        let shown = Set(kept.map(\.item.id))
        return Array((kept + entries.filter { !shown.contains($0.id) }
            .map { RankedItem(item: $0, lexical: 0, weight: 0, exactAlias: false) }).prefix(limit))
    }
    private func runQuery(_ package: PluginPackage, query: String, limit: Int, root: Bool = false, token: UUID, packageToken: UUID) async {
        let id = package.manifest.id
        do {
            try await initialize(package).value; try Task.checkCancellation()
            let input = PluginQuery(query: package.query(from: query, settings: settings) ?? query, fullQuery: query, maxResults: limit, root: root)
            let output = try await perform("query", package: package, params: .encode(input), timeout: .seconds(2))
            let items = try output.decode([PluginItem].self)
            let rowLimit = max(50, package.manifest.maxResults ?? 0)
            guard items.count <= rowLimit else { throw RPCError("protocol", "Query returned more than \(rowLimit) rows.") }
            try validateItems(items, package: package)
            guard token == queryGeneration, packageToken == generation, !Task.isCancelled else { return }
            live[id] = wrap(Array(items.prefix(limit)), package: package, catalog: false)
        } catch {
            guard token == queryGeneration, packageToken == generation, !(error is CancellationError) else { return }
            live[id] = []; queryErrors[id] = String(describing: error)
            if (error as? RPCError)?.code == "protocol" || error is DecodingError { fail(package, error: error) }
        }
        guard token == queryGeneration, packageToken == generation else { return }
        completed.insert(id); onChange?()
    }
    private func fail(_ package: PluginPackage, error: any Error) {
        guard (error as? RPCError)?.code != Self.restartedCode else { return }
        let id = package.manifest.id
        failures[id] = String(describing: error); catalogs[id] = nil; live[id] = nil
        if let process = processes.removeValue(forKey: id) { runs[id] = nil; Task { await process.stop() } }
        onChange?()
    }
    private func wrap(_ items: [PluginItem], package: PluginPackage, catalog: Bool) -> [PluginResult] {
        items.map { PluginResult(pluginID: package.manifest.id, item: $0, generation: generation, catalog: catalog, directory: package.directory) }
    }
    private func status(_ package: PluginPackage, title: String) -> [RankedItem] {
        wrap([PluginItem(id: "host-status", title: title, symbol: "puzzlepiece.extension")], package: package, catalog: false)
            .map { RankedItem(item: .plugin($0), lexical: 0, weight: 0, exactAlias: false) }
    }
    public func authorize(_ result: PluginResult, action: PluginAction) throws -> PluginPackage {
        guard result.generation == generation, let package = enabled.first(where: { $0.manifest.id == result.pluginID }) else {
            throw PluginError.superseded
        }
        try validate(action, package: package); return package
    }
    public func activate(_ result: PluginResult, action: PluginAction, argument: String?, text: String? = nil, completion: @escaping (Result<PluginEffects, any Error>) -> Void) -> UUID {
        let id = UUID(), token = generation
        actionTasks[id] = Task { [weak self] in
            guard let self else { return }
            defer { actionTasks[id] = nil }
            do {
                let package = try authorize(result, action: action)
                let output: JSONValue
                if action.kind == .callback {
                    try await initialize(package).value
                    let input = PluginActivation(actionID: action.value, payload: action.payload ?? .null, item: result.item, argument: argument, text: text)
                    output = try await perform("activate", package: package, params: .encode(input), timeout: nil, activated: true)
                } else {
                    output = try await services.invoke(action.value, params: action.payload ?? .object([:]),
                        context: .init(pluginID: result.pluginID, generation: token, activated: true), declared: package.manifest.capabilities)
                }
                try Task.checkCancellation()
                guard token == generation else { completion(.failure(PluginError.superseded)); return }
                let effects = try output.decode(PluginEffects.self)
                if let view = effects.view {
                    try validate(view, package: package)
                }
                if effects.refreshCatalog { refreshCatalog(package) }
                if effects.refreshQuery { invalidate() }
                completion(.success(effects))
            } catch {
                if token != generation { completion(.failure(PluginError.superseded)) }
                else { completion(.failure(error)) }
            }
        }
        return id
    }
    /// Delivers an action's `after` callback. Best effort: stale or failing plugins are ignored.
    public func notifyStarted(_ result: PluginResult, after: PluginAfter) {
        let token = generation
        Task { [weak self] in
            guard let self, token == generation,
                  let package = enabled.first(where: { $0.manifest.id == result.pluginID }),
                  package.manifest.mode != .declarative else { return }
            guard (try? await initialize(package).value) != nil else { return }
            let input = PluginActivation(actionID: after.callback, payload: after.payload ?? .null, item: result.item, argument: nil)
            _ = try? await perform("activate", package: package, params: .encode(input), timeout: .seconds(10), activated: true)
        }
    }
    public func cancelAction(_ id: UUID) { actionTasks[id]?.cancel() }
    public func cancelActions() { for task in actionTasks.values { task.cancel() } }
    public func updateSettings(_ updated: [PluginSetting]) throws {
        try validateSettings(updated)
        let previous = settings; settings = updated
        for package in packages where package.setting(in: updated)?.values != package.setting(in: previous)?.values {
            secretReads[package.manifest.id] = nil
        }
        for package in enabled {
            let id = package.manifest.id
            let values = package.setting(in: updated)?.values ?? [:]
            guard values != (package.setting(in: previous)?.values ?? [:]) else { continue }
            contexts[id]?.settings = try package.manifest.validatedSettings(values)
            guard package.manifest.mode != .declarative else { continue }
            if initialization[id] != nil { sendSettings(package) }
            // A provider that left when idle starts again, so its background work does not wait for a query.
            else if package.manifest.background { let _ = initialize(package) }
        }
        onChange?()
    }
    public func secretDidChange(pluginID: String) {
        secretReads[pluginID] = nil
        guard let package = enabled.first(where: { $0.manifest.id == pluginID }),
              package.manifest.mode != .declarative, initialization[pluginID] != nil else { return }
        sendSettings(package)
    }
    private func sendSettings(_ package: PluginPackage) {
        let id = package.manifest.id, token = generation
        settingsTasks[id]?.cancel()
        settingsTasks[id] = Task { [weak self] in
            guard let self else { return }
            do {
                try await initialize(package).value
                _ = try await perform("settings", package: package, params: .object([:]), timeout: .seconds(30))
                guard token == generation, !Task.isCancelled else { return }
                if package.manifest.catalog { refreshCatalog(package) }; invalidate()
            } catch {
                if token == generation, !(error is CancellationError) { fail(package, error: error) }
            }
        }
    }
    /// Checks only what the update changes, so one plugin with a bad stored value neither blocks the settings
    /// of the others nor its own switch-off.
    public func validateSettings(_ updated: [PluginSetting]) throws {
        let packages = packages.filter {
            $0.isEnabled(settings: updated) && $0.setting(in: updated) != $0.setting(in: settings)
        }
        for package in packages { _ = try package.manifest.validatedSettings(package.setting(in: updated)?.values ?? [:]) }
        for package in packages {
            _ = try package.trigger(in: updated)
            _ = try package.hotkey(in: updated)
            _ = try package.rootResults(in: updated)
        }
    }
    private func validateItems(_ items: [PluginItem], package: PluginPackage) throws {
        guard Set(items.map(\.id)).count == items.count, items.allSatisfy({ !$0.id.isEmpty && !$0.title.isEmpty }) else {
            throw RPCError("protocol", "Provider returned empty or duplicate item IDs/titles.")
        }
        for item in items {
            for action in [item.primary, item.secondary].compactMap({ $0 }) + (item.actions ?? []) { try validate(action, package: package) }
            try validateShortcuts(item.actions ?? [])
        }
    }
    private func validateShortcuts(_ actions: [PluginAction]) throws {
        var used: Set<[UInt32]> = []
        for action in actions {
            let hotkey: Hotkey
            do { hotkey = try Hotkey.rowShortcut(action.shortcut ?? "") }
            catch { throw RPCError("protocol", "Invalid row action shortcut '\(action.shortcut ?? "")': \(error).") }
            guard used.insert([hotkey.keyCode, hotkey.modifiers]).inserted else {
                throw RPCError("protocol", "Duplicate row action shortcut '\(action.shortcut ?? "")'.")
            }
        }
    }
    private func validate(_ view: PluginView, package: PluginPackage) throws {
        guard !view.id.isEmpty, !view.title.isEmpty else {
            throw RPCError("protocol", "Invalid view.")
        }
        switch view.kind {
        case .editor:
            guard let save = view.save, save.kind == .callback else {
                throw RPCError("protocol", "Invalid document view.")
            }
            try validate(save, package: package)
            if let submit = view.submit {
                guard submit.kind == .callback else {
                    throw RPCError("protocol", "Invalid document view.")
                }
                try validate(submit, package: package)
            }
        case .chat:
            guard let send = view.send, send.kind == .callback, let messages = view.messages,
                  messages.allSatisfy({ !$0.id.isEmpty }), Set(messages.map(\.id)).count == messages.count else {
                throw RPCError("protocol", "Invalid chat view.")
            }
            try validate(send, package: package)
        case .month:
            break
        }
    }
    private func validate(_ action: PluginAction, package: PluginPackage) throws {
        if action.kind == .service && !package.manifest.capabilities.contains(action.value) { throw RPCError("protocol", "Action uses an undeclared capability.") }
        if let after = action.after, package.manifest.mode == .declarative || after.callback.isEmpty { throw RPCError("protocol", "Invalid after callback.") }
        if action.kind == .callback && (package.manifest.mode == .declarative || action.value.isEmpty) { throw RPCError("protocol", "Invalid callback action.") }
        if [.openURL, .openPath, .openApplication, .quitApplication, .reveal, .execute, .service].contains(action.kind) && action.value.isEmpty { throw RPCError("protocol", "Empty action target.") }
        if action.kind == .paste && action.value.isEmpty && action.payload?["png"].string == nil { throw RPCError("protocol", "Paste needs text or a PNG path.") }
        if action.kind == .execute && !action.value.hasPrefix("/") { throw RPCError("protocol", "Execute requires an absolute executable path.") }
        if action.kind == .openURL {
            guard let url = URL(string: action.value), let scheme = url.scheme, !["javascript", "data"].contains(scheme.lowercased()) else {
                throw RPCError("protocol", "Invalid URL action.")
            }
        }
    }
}
