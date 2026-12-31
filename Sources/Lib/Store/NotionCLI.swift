import Foundation

/// Runs Notion's `ntn` command, which holds the user's sign-in in the keychain.
enum NotionCLI {
    enum Failure: Error {
        case notInstalled, notSignedIn, timedOut, dataSourceNotFound, unreadable, failed

        /// Shown to the user. It never repeats what `ntn` printed, which could hold a token.
        var message: String {
            switch self {
            case .notInstalled: return "ntn is not installed. Install the Notion CLI."
            case .notSignedIn: return "Not signed in to Notion. Run `ntn login` in a terminal."
            case .timedOut: return "Notion took too long to answer. Check your connection."
            case .dataSourceNotFound: return "Notion can't find the data source. Check dataSourceId in notion.json."
            case .unreadable: return "ntn sent an answer in an unknown format. Run `ntn update` in a terminal."
            case .failed: return "Could not read tickets from Notion. Check your connection."
            }
        }
    }

    static let timeout: TimeInterval = 15
    private static let signedOutStatus: Int32 = 4

    static func run(_ arguments: [String]) throws -> Data {
        guard let ntn = ExecutablePathResolver.resolve("ntn") else { throw Failure.notInstalled }
        return try run(executable: URL(fileURLWithPath: ntn), arguments: arguments, timeout: timeout)
    }

    static func run(executable: URL, arguments: [String], timeout: TimeInterval) throws -> Data {
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = ExecutablePathResolver.enrichedPath(base: env["PATH"] ?? "/usr/bin:/bin")
        process.environment = env
        process.standardInput = FileHandle.nullDevice

        let finished = DispatchGroup()
        finished.enter()
        process.terminationHandler = { _ in finished.leave() }
        let stdout = Output(), stderr = Output()
        process.standardOutput = stdout.pipe
        process.standardError = stderr.pipe
        do {
            try process.run()
        } catch {
            finished.leave()
            throw Failure.failed
        }
        // Both pipes are read while the process runs: it blocks for good once either one fills up.
        stdout.drain(in: finished)
        stderr.drain(in: finished)

        guard finished.wait(timeout: .now() + timeout) == .success else {
            process.terminate()
            DispatchQueue.global().asyncAfter(deadline: .now() + 2) {
                if process.isRunning { kill(process.processIdentifier, SIGKILL) }
            }
            throw Failure.timedOut
        }
        guard process.terminationStatus == 0 else {
            if process.terminationStatus == signedOutStatus { throw Failure.notSignedIn }
            let isMissing = String(decoding: stderr.data, as: UTF8.self).contains("object_not_found")
            throw isMissing ? Failure.dataSourceNotFound : Failure.failed
        }
        return stdout.data
    }

    /// `data` is only safe to read after the group finishes.
    private final class Output {
        let pipe = Pipe()
        private(set) var data = Data()

        func drain(in group: DispatchGroup) {
            // Its own queue: the shared global pool can be full of blocked work, which would read as a timeout.
            DispatchQueue(label: "claudeblobs.ntn-output", qos: .userInitiated).async(group: group) {
                self.data = self.pipe.fileHandleForReading.readDataToEndOfFile()
            }
        }
    }
}
