import Foundation

/// Reads a folder and saves the list of its files. A scan needs several times the memory of a search,
/// so the provider runs it in a process of its own and gets all of that memory back.
public enum FolderScan {
    public typealias Run = @Sendable (_ root: String, _ output: String, _ urgent: Bool) async throws -> Void

    private static let command = "scan"

    public static let inProcess: Run = { root, output, _ in
        try await Task.detached { try FffLibrary.load().scan(root: root, output: output) }.value
    }

    /// Starts `executable`, which must pass its arguments to `runIfRequested`.
    public static func childProcess(of executable: URL) -> Run {
        { root, output, urgent in
            var attributes: posix_spawnattr_t?
            posix_spawnattr_init(&attributes)
            defer { posix_spawnattr_destroy(&attributes) }
            // A refresh nobody waits for should not compete with the app the user is opening.
            if !urgent { posix_spawnattr_set_qos_class_np(&attributes, QOS_CLASS_UTILITY) }
            posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_CLOEXEC_DEFAULT))
            let arguments = [executable.path, command, root, output].map { strdup($0) } + [nil]
            defer { arguments.forEach { free($0) } }
            var pid: pid_t = 0
            let code = posix_spawn(&pid, executable.path, nil, &attributes, arguments, environ)
            guard code == 0 else { throw FffLibrary.LoadError(description: String(cString: strerror(code))) }
            let child = pid
            let status = await withCheckedContinuation { continuation in
                DispatchQueue.global(qos: .utility).async {
                    var status: Int32 = 0
                    while waitpid(child, &status, 0) < 0 && errno == EINTR {}
                    continuation.resume(returning: status)
                }
            }
            guard status == 0 else { throw FffLibrary.LoadError(description: "Could not index \(root).") }
        }
    }

    public static func runIfRequested(_ arguments: [String]) {
        guard arguments.count == 4, arguments[1] == command else { return }
        do { try FffLibrary.load().scan(root: arguments[2], output: arguments[3]) } catch { _exit(1) }
        _exit(0)
    }
}
