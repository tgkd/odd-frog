import Foundation

/// Reads a folder and saves the list of its files. A scan needs several times the memory of a search,
/// so the provider runs it in a process of its own and gets all of that memory back.
public enum FolderScan {
    public typealias Run = @Sendable (_ root: String, _ output: String, _ urgent: Bool) async throws -> Void

    private static let command = "scan"

    public static let inProcess: Run = { root, output, _ in
        try await Task.detached { try FffLibrary.load().scan(root: root, output: output) }.value
    }

    /// Starts `executable`, which must pass its arguments to `runIfRequested`. Cancelling the task kills it.
    public static func childProcess(of executable: URL) -> Run {
        { root, output, urgent in
            try Task.checkCancellation()
            let child = try Child(executable: executable, arguments: [command, root, output], urgent: urgent)
            let (status, errors) = await withTaskCancellationHandler {
                await withCheckedContinuation { continuation in
                    DispatchQueue.global(qos: .utility).async { continuation.resume(returning: child.wait()) }
                }
            } onCancel: { child.kill() }
            try Task.checkCancellation()
            guard status == 0 else {
                let reason = errors.split(whereSeparator: \.isNewline).last.map { ": " + $0.prefix(300) } ?? "."
                throw FffLibrary.LoadError(description: "Could not index \(root)\(reason)")
            }
        }
    }

    public static func runIfRequested(_ arguments: [String]) {
        guard arguments.count == 4, arguments[1] == command else { return }
        do { try FffLibrary.load().scan(root: arguments[2], output: arguments[3]) } catch {
            try? FileHandle.standardError.write(contentsOf: Data("\(error)\n".utf8))
            _exit(1)
        }
        _exit(0)
    }

    private final class Child: @unchecked Sendable {
        private let lock = NSLock()
        private let pid: pid_t
        private let errors = Pipe()
        private var reaped = false

        init(executable: URL, arguments: [String], urgent: Bool) throws {
            var attributes: posix_spawnattr_t?
            var actions: posix_spawn_file_actions_t?
            posix_spawnattr_init(&attributes); posix_spawn_file_actions_init(&actions)
            defer { posix_spawnattr_destroy(&attributes); posix_spawn_file_actions_destroy(&actions) }
            // A refresh nobody waits for should not compete with the app the user is opening.
            if !urgent { posix_spawnattr_set_qos_class_np(&attributes, QOS_CLASS_UTILITY) }
            posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_CLOEXEC_DEFAULT))
            // Left closed, descriptors 0–2 would go to the first files the scan opens, and a library
            // message to stderr would land in one of them.
            posix_spawn_file_actions_addopen(&actions, STDIN_FILENO, "/dev/null", O_RDONLY, 0)
            posix_spawn_file_actions_addopen(&actions, STDOUT_FILENO, "/dev/null", O_WRONLY, 0)
            posix_spawn_file_actions_adddup2(&actions, errors.fileHandleForWriting.fileDescriptor, STDERR_FILENO)
            let argv = ([executable.path] + arguments).map { strdup($0) } + [nil]
            defer { argv.forEach { free($0) } }
            var spawned: pid_t = 0
            let code = posix_spawn(&spawned, executable.path, &actions, &attributes, argv, environ)
            guard code == 0 else { throw FffLibrary.LoadError(description: String(cString: strerror(code))) }
            pid = spawned
            try? errors.fileHandleForWriting.close()
        }

        func kill() {
            lock.withLock { if !reaped { _ = Darwin.kill(pid, SIGKILL) } }
        }

        /// Blocks until the process exits. Reads its errors first, so a full pipe cannot hold it up.
        func wait() -> (status: Int32, errors: String) {
            let text = (try? errors.fileHandleForReading.readToEnd()) ?? Data()
            var info = siginfo_t(), status: Int32 = 0
            // WNOWAIT keeps the pid taken until the lock is held, so `kill` never hits a reused one.
            while waitid(P_PID, id_t(pid), &info, WEXITED | WNOWAIT) < 0 && errno == EINTR {}
            lock.withLock {
                while waitpid(pid, &status, 0) < 0 && errno == EINTR {}
                reaped = true
            }
            return (status, String(decoding: text, as: UTF8.self))
        }
    }
}
