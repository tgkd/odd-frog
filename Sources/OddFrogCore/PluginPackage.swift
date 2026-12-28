import Foundation
import Synchronization
import TOMLKit
import OddFrogPluginAPI

public struct PluginSettingDefinition: Codable, Sendable, Equatable {
    public enum Kind: String, Codable, Sendable { case boolean, string, number, choice, folders, secret }
    public var key: String
    public var title: String
    public var type: Kind
    public var defaultValue: JSONValue
    public var choices: [String]?
    public var minimum: Double?
    public var maximum: Double?
    public var subtitle: String?
    public var visibleWhen: [String: [String]]?
    enum CodingKeys: String, CodingKey {
        case key, title, type, choices, minimum, maximum, subtitle
        case defaultValue = "default"
        case visibleWhen = "visible_when"
    }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        key = try c.decode(String.self, forKey: .key); title = try c.decode(String.self, forKey: .title)
        type = try c.decode(Kind.self, forKey: .type); defaultValue = try c.decode(JSONValue.self, forKey: .defaultValue)
        choices = try c.decodeIfPresent([String].self, forKey: .choices)
        minimum = try (try? c.decode(Int.self, forKey: .minimum)).map(Double.init) ?? (try c.decodeIfPresent(Double.self, forKey: .minimum))
        maximum = try (try? c.decode(Int.self, forKey: .maximum)).map(Double.init) ?? (try c.decodeIfPresent(Double.self, forKey: .maximum))
        subtitle = try c.decodeIfPresent(String.self, forKey: .subtitle)
        visibleWhen = try c.decodeIfPresent([String: [String]].self, forKey: .visibleWhen)
    }
    public func isVisible(with values: (String) -> JSONValue?) -> Bool {
        (visibleWhen ?? [:]).allSatisfy { key, accepted in
            values(key)?.string.map(accepted.contains) ?? false
        }
    }
    public func validate(_ value: JSONValue) throws {
        let valid: Bool
        switch type {
        case .boolean: valid = value.bool != nil
        case .string, .secret: valid = value.string != nil
        case .number:
            valid = value.number.map { $0.isFinite && $0 >= (minimum ?? -Double.greatestFiniteMagnitude) && $0 <= (maximum ?? Double.greatestFiniteMagnitude) } ?? false
        case .choice: valid = value.string.map { choices?.contains($0) == true } ?? false
        case .folders: valid = value.array.map { $0.allSatisfy { $0.string?.isEmpty == false } } ?? false
        }
        guard valid else { throw PluginError.message("Invalid setting '\(key)' (expected \(type.rawValue)).") }
    }
}
public struct PluginManifest: Decodable, Sendable, Equatable {
    public enum Mode: String, Decodable, Sendable { case declarative, oneShot = "one-shot", persistent }
    public enum Activation: String, Decodable, Sendable { case exclusive, live, fallback }
    public let id: String
    public let name: String
    public let version: String
    public let apiVersion: Int
    public let mode: Mode
    public let executable: String?
    public let activation: Activation?
    public let keyword: String?
    public let prefix: String?
    public let hotkey: Hotkey?
    public let order: Int
    public let catalog: Bool
    public let background: Bool
    public static let rootResultsRange = 0...10
    /// How many rows an exclusive plugin adds to the root search. Zero keeps it behind its trigger.
    public let rootResults: Int
    public static let maxResultsRange = 1...250
    /// Rows an exclusive plugin may show in its own view when the launcher's `max_results` is lower.
    public let maxResults: Int?
    public let enabledByDefault: Bool
    public let capabilities: [String]
    public let settings: [PluginSettingDefinition]
    public let commands: [PluginItem]
    enum CodingKeys: String, CodingKey {
        case id, name, version, mode, executable, activation, keyword, prefix, hotkey, order, catalog, background, capabilities, settings, commands
        case apiVersion = "api_version", enabledByDefault = "enabled_by_default", rootResults = "root_results", maxResults = "max_results"
    }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id); name = try c.decode(String.self, forKey: .name)
        version = try c.decode(String.self, forKey: .version); apiVersion = try c.decode(Int.self, forKey: .apiVersion)
        mode = try c.decodeIfPresent(Mode.self, forKey: .mode) ?? .oneShot
        executable = try c.decodeIfPresent(String.self, forKey: .executable)
        activation = try c.decodeIfPresent(Activation.self, forKey: .activation)
        keyword = try c.decodeIfPresent(String.self, forKey: .keyword); prefix = try c.decodeIfPresent(String.self, forKey: .prefix)
        hotkey = try c.decodeIfPresent(String.self, forKey: .hotkey).map { text in
            do { return try Hotkey.parse(text) } catch { throw PluginError.message("Invalid hotkey '\(text)': \(error).") }
        }
        order = try c.decodeIfPresent(Int.self, forKey: .order) ?? 0
        catalog = try c.decodeIfPresent(Bool.self, forKey: .catalog) ?? false
        background = try c.decodeIfPresent(Bool.self, forKey: .background) ?? false
        rootResults = try c.decodeIfPresent(Int.self, forKey: .rootResults) ?? 0
        maxResults = try c.decodeIfPresent(Int.self, forKey: .maxResults)
        enabledByDefault = try c.decodeIfPresent(Bool.self, forKey: .enabledByDefault) ?? true
        capabilities = try c.decodeIfPresent([String].self, forKey: .capabilities) ?? []
        settings = try c.decodeIfPresent([PluginSettingDefinition].self, forKey: .settings) ?? []
        commands = try c.decodeIfPresent([PluginItem].self, forKey: .commands) ?? []
    }
    public static func parse(_ text: String) throws -> Self {
        let value = try TOMLDecoder().decode(Self.self, from: text)
        guard value.id.range(of: "^[a-z0-9][a-z0-9.-]{0,63}$", options: .regularExpression) != nil,
              !value.name.isEmpty, !value.version.isEmpty else { throw PluginError.message("Invalid plugin metadata.") }
        if value.apiVersion != PluginProtocol.version { return value } // Keep incompatible packages visible.
        if value.mode != .declarative {
            if let executable = value.executable {
                guard !executable.isEmpty, !executable.hasPrefix("/"),
                      !executable.split(separator: "/").contains("..") else { throw PluginError.message("Invalid executable path.") }
            }
        } else if value.activation != nil || value.catalog || value.background {
            throw PluginError.message("Declarative plugins can only declare static commands.")
        }
        if value.activation == .exclusive {
            guard (value.keyword != nil) != (value.prefix != nil),
                  value.keyword.map({ $0.range(of: "^[a-z][a-z0-9_-]*$", options: .regularExpression) != nil }) ?? true,
                  value.prefix.map({ !$0.isEmpty && !$0.contains(where: \.isWhitespace) }) ?? true else {
                throw PluginError.message("Exclusive activation requires one valid keyword or prefix.")
            }
        } else if value.keyword != nil || value.prefix != nil { throw PluginError.message("Triggers require exclusive activation.") }
        guard rootResultsRange.contains(value.rootResults), value.rootResults == 0 || value.activation == .exclusive else {
            throw PluginError.message("root_results needs exclusive activation and a value up to \(rootResultsRange.upperBound).")
        }
        if let count = value.maxResults {
            guard value.activation == .exclusive, maxResultsRange.contains(count) else {
                throw PluginError.message("max_results needs exclusive activation and a value from \(maxResultsRange.lowerBound) to \(maxResultsRange.upperBound).")
            }
        }
        if value.hotkey != nil && value.activation != .exclusive { throw PluginError.message("Hotkeys require exclusive activation.") }
        guard Set(value.settings.map(\.key)).count == value.settings.count else { throw PluginError.message("Duplicate settings keys.") }
        for setting in value.settings {
            guard !setting.key.isEmpty, !setting.title.isEmpty else { throw PluginError.message("Empty setting key or title.") }
            try setting.validate(setting.defaultValue)
            if setting.type == .secret && setting.defaultValue.string?.isEmpty != true {
                throw PluginError.message("Secret setting '\(setting.key)' must have an empty default.")
            }
            for (key, accepted) in setting.visibleWhen ?? [:] {
                guard let controller = value.settings.first(where: { $0.key == key }), controller.key != setting.key,
                      controller.type == .choice, !accepted.isEmpty,
                      accepted.allSatisfy({ controller.choices?.contains($0) == true }) else {
                    throw PluginError.message("Setting '\(setting.key)' has visible_when on '\(key)', which must be another choice setting with those choices.")
                }
            }
        }
        return value
    }
    public var trigger: PluginTrigger? {
        guard activation == .exclusive else {
            return nil
        }
        if let keyword {
            return .keyword(keyword)
        }
        if let prefix {
            return .prefix(prefix)
        }
        return nil
    }
    /// Leaves out stored keys the manifest does not know: a plugin may drop a setting in an update, and the
    /// value left in the file must not break it.
    public func validatedSettings(_ values: [String: JSONValue]) throws -> [String: JSONValue] {
        var result: [String: JSONValue] = [:]
        for definition in settings {
            let value = values[definition.key] ?? definition.defaultValue
            try definition.validate(value)
            result[definition.key] = definition.type == .secret ? definition.defaultValue : value
        }
        return result
    }
}
public struct PluginSetting: Codable, Sendable, Equatable {
    public var id: String
    public var enabled: Bool
    public var source: String?
    public var values: [String: JSONValue]?
    public var trigger: String?
    /// Replaces the manifest hotkey; an empty string turns it off.
    public var hotkey: String?
    /// Replaces the manifest `root_results`; zero keeps the plugin out of the root search.
    public var rootResults: Int?
    public init(id: String, enabled: Bool, source: String? = nil, values: [String: JSONValue]? = nil, trigger: String? = nil,
                hotkey: String? = nil, rootResults: Int? = nil) {
        self.id = id; self.enabled = enabled; self.source = source; self.values = values
        self.trigger = trigger; self.hotkey = hotkey; self.rootResults = rootResults
    }
    enum CodingKeys: String, CodingKey {
        case id, enabled, source, values, trigger, hotkey
        case rootResults = "root_results"
    }
}
public struct PluginPackage: Sendable, Equatable {
    public let manifest: PluginManifest
    public let directory: URL
    public let bundled: Bool
    public var executable: URL { directory.appendingPathComponent(manifest.executable ?? "") }
    public var source: String { bundled ? "bundled" : "user:" + directory.resolvingSymlinksInPath().path }
    public init(manifest: PluginManifest, directory: URL, bundled: Bool) {
        self.manifest = manifest; self.directory = directory; self.bundled = bundled
    }
    public func setting(in settings: [PluginSetting]) -> PluginSetting? {
        settings.first { $0.id == manifest.id && ($0.source == source || (bundled && $0.source?.hasPrefix("bundled:") == true)) }
    }
    public func isEnabled(settings: [PluginSetting]) -> Bool {
        if let setting = setting(in: settings) { return setting.enabled }
        return bundled && manifest.enabledByDefault
    }
    public func trigger(in settings: [PluginSetting]) throws -> PluginTrigger? {
        guard let manifestTrigger = manifest.trigger else {
            return nil
        }
        guard let override = setting(in: settings)?.trigger else {
            return manifestTrigger
        }
        return try manifestTrigger.replacing(override)
    }
    public func hotkey(in settings: [PluginSetting]) throws -> Hotkey? {
        guard manifest.activation == .exclusive else {
            return nil
        }
        guard let override = setting(in: settings)?.hotkey else {
            return manifest.hotkey
        }
        let text = override.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty else {
            return nil
        }
        do { return try Hotkey.parse(text) } catch { throw PluginError.message("Invalid hotkey '\(override)': \(error).") }
    }
    /// Rows this plugin adds to the root search. Only plugins that declare `root_results` handle root queries,
    /// so a user override can lower or raise the count but never switch the feature on for other plugins.
    public func rootResults(in settings: [PluginSetting]) throws -> Int {
        guard manifest.rootResults > 0 else { return 0 }
        guard let override = setting(in: settings)?.rootResults else { return manifest.rootResults }
        guard PluginManifest.rootResultsRange.contains(override) else {
            throw PluginError.message("Root results must be between 0 and \(PluginManifest.rootResultsRange.upperBound).")
        }
        return override
    }
    public func query(from fullQuery: String, settings: [PluginSetting]) -> String? {
        let text = fullQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let activation = manifest.activation, !text.isEmpty else {
            return nil
        }
        if activation != .exclusive {
            return text
        }
        guard let resolved = try? trigger(in: settings) else {
            return nil
        }
        switch resolved {
        case .prefix(let prefix):
            guard text.hasPrefix(prefix) else {
                return nil
            }
            return String(text.dropFirst(prefix.count)).trimmingCharacters(in: .whitespaces)
        case .keyword(let keyword):
            let parts = text.split(maxSplits: 1, whereSeparator: \.isWhitespace)
            guard parts.first?.lowercased() == keyword else {
                return nil
            }
            return parts.count == 2 ? String(parts[1]).trimmingCharacters(in: .whitespacesAndNewlines) : ""
        }
    }
    public func triggerConflict(_ candidate: PluginTrigger, among packages: [PluginPackage], settings: [PluginSetting]) -> PluginPackage? {
        packages.first { package in
            guard package.manifest.id != manifest.id, package.isEnabled(settings: settings) else {
                return false
            }
            guard let other = try? package.trigger(in: settings) else {
                return false
            }
            return candidate.conflicts(with: other)
        }
    }
}
public enum PluginError: Error, CustomStringConvertible {
    case message(String)
    case superseded
    public var description: String {
        switch self {
        case .message(let text): return text
        case .superseded: return "This result belongs to a disabled or superseded plugin. Search again."
        }
    }
}
public struct PluginDiscovery: Sendable {
    public var packages: [PluginPackage]
    public var errors: [String]
    /// Manifests of the last scan by file text. TOMLKit never frees what it parses, so parsing every
    /// unchanged manifest again on each reload would leak.
    private static let parsed = Mutex<[String: PluginManifest]>([:])
    public init(packages: [PluginPackage], errors: [String] = []) { self.packages = packages; self.errors = errors }
    public static func scan(bundled: URL?, user: URL) -> Self {
        var errors: [String] = []
        let known = parsed.withLock { $0 }
        var current: [String: PluginManifest] = [:]
        func read(_ root: URL?, bundled: Bool) -> [String: PluginPackage] {
            guard let root, FileManager.default.fileExists(atPath: root.path) else { return [:] }
            var packages: [String: PluginPackage] = [:]
            var duplicates = Set<String>()
            do {
                for folder in try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil, options: .skipsHiddenFiles).sorted(by: { $0.path < $1.path }) {
                    let file = folder.appendingPathComponent("plugin.toml")
                    guard FileManager.default.fileExists(atPath: file.path) else { continue }
                    do {
                        let text = try String(contentsOf: file, encoding: .utf8)
                        let manifest = try known[text] ?? PluginManifest.parse(text)
                        current[text] = manifest
                        if packages[manifest.id] != nil { duplicates.insert(manifest.id) }
                        packages[manifest.id] = PluginPackage(manifest: manifest, directory: folder, bundled: bundled)
                    } catch { errors.append("\(folder.path): \(error)") }
                }
            } catch { errors.append("\(root.path): \(error)") }
            for id in duplicates { packages.removeValue(forKey: id); errors.append("Ambiguous plugin ID '\(id)' in \(root.path).") }
            return packages
        }
        let merged = read(bundled, bundled: true).merging(read(user, bundled: false)) { _, user in user }
        parsed.withLock { [current] in $0 = current }
        return Self(packages: merged.values.sorted {
            if $0.manifest.order != $1.manifest.order { return $0.manifest.order < $1.manifest.order }
            return $0.manifest.id < $1.manifest.id
        }, errors: errors)
    }
}
