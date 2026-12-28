import Foundation

/// Thin dlopen wrapper over the fff C library (https://github.com/dmtrKovalenko/fff.nvim).
/// The library is loaded at runtime so builds and tests work without it.
public final class FffLibrary: @unchecked Sendable {
    public typealias Handle = UnsafeMutableRawPointer

    public struct Hit: Sendable, Equatable {
        public var relativePath: String
        public var isDirectory: Bool
        public var score: Int
        public init(relativePath: String, isDirectory: Bool, score: Int) {
            self.relativePath = relativePath; self.isDirectory = isDirectory; self.score = score
        }
    }

    public struct LoadError: Error, CustomStringConvertible {
        public var description: String
    }

    private typealias Create = @convention(c) (UnsafePointer<CChar>?, UnsafePointer<CChar>?, UnsafePointer<CChar>?,
                                               Bool, Bool, Bool, Bool, Bool) -> UnsafeMutableRawPointer?
    private typealias Destroy = @convention(c) (UnsafeMutableRawPointer?) -> Void
    private typealias SearchMixed = @convention(c) (UnsafeMutableRawPointer?, UnsafePointer<CChar>?, UnsafePointer<CChar>?,
                                                    UInt32, UInt32, UInt32, Int32, UInt32) -> UnsafeMutableRawPointer?
    private typealias IsScanning = @convention(c) (UnsafeMutableRawPointer?) -> Bool
    private typealias LayerSave = @convention(c) (UnsafeMutableRawPointer?, UInt8, UnsafePointer<CChar>?) -> UnsafeMutableRawPointer?
    private typealias OpenMapped = @convention(c) (UnsafePointer<CChar>?, UnsafePointer<CChar>?) -> UnsafeMutableRawPointer?
    private typealias FreeResult = @convention(c) (UnsafeMutableRawPointer?) -> Void
    private typealias Success = @convention(c) (UnsafeRawPointer?) -> Bool
    private typealias ErrorText = @convention(c) (UnsafeRawPointer?) -> UnsafePointer<CChar>?
    private typealias PayloadHandle = @convention(c) (UnsafeRawPointer?) -> UnsafeMutableRawPointer?
    private typealias MixedItem = @convention(c) (UnsafeRawPointer?, UInt32) -> UnsafeRawPointer?

    /// Names the library build. A saved index may only be opened by the build that wrote it.
    public let identity: String

    private let create: Create
    private let destroyInstance: Destroy
    private let searchMixed: SearchMixed
    private let isScanningFn: IsScanning
    private let layerSave: LayerSave
    private let openMapped: OpenMapped
    private let freeResult: FreeResult
    private let freeMixed: FreeResult
    private let success: Success
    private let errorText: ErrorText
    private let payloadHandle: PayloadHandle
    private let mixedItem: MixedItem
    private let mixedScore: MixedItem

    /// Byte offsets inside the repr(C) `FffMixedItem` (`item_type`, `relative_path`). Stable fff has no
    /// accessors for them; the offsets come from the pinned header. `FffScore.total` is its first field.
    private static let typeOffset = 0
    private static let pathOffset = 8

    public static func candidatePaths(bundle: Bundle = .main) -> [String] {
        var paths: [String] = []
        if let override = ProcessInfo.processInfo.environment["ODDFROG_FFF_LIBRARY"] { paths.append(override) }
        if let frameworks = bundle.privateFrameworksPath { paths.append(frameworks + "/libfff_c.dylib") }
        // The provider executable sits in the app's Resources/Plugins, where it has no Frameworks of its own.
        if let contents = bundle.executableURL?.pathComponents.lastIndex(of: "Contents"), let executable = bundle.executableURL {
            paths.append(NSString.path(withComponents: Array(executable.pathComponents[...contents])) + "/Frameworks/libfff_c.dylib")
        }
        paths += ["/opt/homebrew/lib/libfff_c.dylib", "/usr/local/lib/libfff_c.dylib"]
        return paths
    }

    public static func load(candidates: [String] = candidatePaths()) throws -> FffLibrary {
        for path in candidates where FileManager.default.fileExists(atPath: path) {
            if let image = dlopen(path, RTLD_NOW | RTLD_LOCAL) { return try FffLibrary(image: image, path: path) }
        }
        throw LoadError(description: "libfff_c.dylib was not found. Run scripts/fetch-fff.sh and rebuild the app.")
    }

    private init(image: UnsafeMutableRawPointer, path: String) throws {
        let attributes = try FileManager.default.attributesOfItem(atPath: (path as NSString).resolvingSymlinksInPath)
        let modified = (attributes[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        identity = "\(attributes[.size] as? Int ?? 0)-\(Int(modified))"
        func symbol<T>(_ name: String, as _: T.Type) throws -> T {
            guard let pointer = dlsym(image, name) else { throw LoadError(description: "fff library lacks \(name).") }
            return unsafeBitCast(pointer, to: T.self)
        }
        create = try symbol("fff_create_instance", as: Create.self)
        destroyInstance = try symbol("fff_destroy", as: Destroy.self)
        searchMixed = try symbol("fff_search_mixed", as: SearchMixed.self)
        isScanningFn = try symbol("fff_is_scanning", as: IsScanning.self)
        layerSave = try symbol("fff_layer_save", as: LayerSave.self)
        openMapped = try symbol("fff_open_mapped_index", as: OpenMapped.self)
        freeResult = try symbol("fff_free_result", as: FreeResult.self)
        freeMixed = try symbol("fff_free_mixed_search_result", as: FreeResult.self)
        success = try symbol("fff_result_get_success", as: Success.self)
        errorText = try symbol("fff_result_get_error", as: ErrorText.self)
        payloadHandle = try symbol("fff_result_get_handle", as: PayloadHandle.self)
        mixedItem = try symbol("fff_mixed_search_result_get_item", as: MixedItem.self)
        mixedScore = try symbol("fff_mixed_search_result_get_score", as: MixedItem.self)
    }

    /// Walks `root` and writes the list of its files to `output`, replacing the old list in one step.
    public func scan(root: String, output: String) throws {
        let result = create(root, nil, nil, false, false, false, false, false)
        defer { freeResult(result) }
        guard success(result) else { throw LoadError(description: message(result)) }
        guard let handle = payloadHandle(result) else { throw LoadError(description: "fff returned no index handle.") }
        defer { destroyInstance(handle) }
        while isScanningFn(handle) { usleep(10_000) }
        let saved = layerSave(handle, 0, output)
        defer { freeResult(saved) }
        guard success(saved) else { throw LoadError(description: message(saved)) }
    }

    /// Opens a list written by `scan` without reading the folder again.
    public func open(root: String, index: String) throws -> Handle {
        let result = openMapped(root, index)
        defer { freeResult(result) }
        guard success(result) else { throw LoadError(description: message(result)) }
        guard let handle = payloadHandle(result) else { throw LoadError(description: "fff returned no index handle.") }
        return handle
    }

    public func close(_ handle: Handle) { destroyInstance(handle) }

    public func search(_ handle: Handle, query: String, limit: Int) throws -> [Hit] {
        let result = searchMixed(handle, query, nil, 0, 0, UInt32(clamping: limit), 0, 0)
        defer { freeResult(result) }
        guard success(result) else { throw LoadError(description: message(result)) }
        guard let payload = payloadHandle(result) else { return [] }
        defer { freeMixed(payload) }
        var hits: [Hit] = []
        for index in 0..<UInt32(clamping: limit) {
            guard let item = mixedItem(payload, index) else { break }
            guard let path = item.load(fromByteOffset: Self.pathOffset, as: UnsafePointer<CChar>?.self) else { continue }
            let isDirectory = item.load(fromByteOffset: Self.typeOffset, as: UInt8.self) == 1
            let score = mixedScore(payload, index).map { Int($0.load(as: Int32.self)) } ?? 0
            hits.append(Hit(relativePath: String(cString: path), isDirectory: isDirectory, score: score))
        }
        return hits
    }

    private func message(_ result: UnsafeMutableRawPointer?) -> String {
        errorText(result).map { String(cString: $0) } ?? "Unknown fff error."
    }
}
