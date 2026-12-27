import FilesPluginCore
import Foundation
import OddFrogPluginAPI

FolderScan.runIfRequested(CommandLine.arguments)
guard let executable = Bundle.main.executableURL else { exit(1) }
do {
    try await ProviderServer(provider: FilesHandler(scan: FolderScan.childProcess(of: executable))).run()
} catch {
    exit(1)
}
