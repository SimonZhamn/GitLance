import Dispatch
import Foundation

nonisolated struct GitRepository: Sendable {
    let directory: URL

    enum ReadError: Error {
        case gitUnavailable
        case commandFailed
    }

    func read(_ arguments: [String], upToCount limit: Int? = nil,
              acceptingExitCodes exitCodes: Set<Int32> = [0]) async throws -> Data {
        try Task.checkCancellation()
        let data: Data = try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(with: Result {
                    guard let git = Self.gitExecutable else { throw ReadError.gitUnavailable }
                    return try Self.commandOutput(
                        git,
                        arguments: ["--no-pager", "--no-optional-locks", "-C", directory.path] + arguments,
                        environment: Self.gitEnvironment,
                        upToCount: limit,
                        acceptingExitCodes: exitCodes
                    )
                })
            }
        }
        try Task.checkCancellation()
        return data
    }

    private static let gitEnvironment: [String: String] = {
        var environment = ProcessInfo.processInfo.environment.filter { !$0.key.hasPrefix("GIT_") }
        environment["GIT_CONFIG_NOSYSTEM"] = "1"
        environment["GIT_CONFIG_GLOBAL"] = "/dev/null"
        environment["GIT_NO_LAZY_FETCH"] = "1"
        return environment
    }()

    private static let gitExecutable: URL? = {
        let xcodeSelect = URL(fileURLWithPath: "/usr/bin/xcode-select")
        let selectedDirectory = (try? commandOutput(xcodeSelect, arguments: ["--print-path"]))
            .map { String(decoding: $0, as: UTF8.self).trimmingCharacters(in: .newlines) }
        let developerDirectories = [
            selectedDirectory,
            "/Library/Developer/CommandLineTools",
            "/Applications/Xcode.app/Contents/Developer"
        ]

        // The /usr/bin/git shim uses xcrun, which cannot run in App Sandbox.
        return developerDirectories.compactMap { path in
            path.map { URL(fileURLWithPath: $0).appending(path: "usr/bin/git") }
        }.first { FileManager.default.isExecutableFile(atPath: $0.path) }
    }()

    private static func commandOutput(
        _ executable: URL,
        arguments: [String],
        environment: [String: String]? = nil,
        upToCount limit: Int? = nil,
        acceptingExitCodes exitCodes: Set<Int32> = [0]
    ) throws -> Data {
        let process = Process()
        let output = Pipe()
        let reader = output.fileHandleForReading
        process.executableURL = executable
        process.arguments = arguments
        process.environment = environment
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        try process.run()

        let result = Result {
            defer { try? reader.close() }
            guard let limit else { return try reader.readToEnd() ?? Data() }
            var data = Data()
            while data.count < limit,
                  let chunk = try reader.read(upToCount: limit - data.count), !chunk.isEmpty {
                data.append(chunk)
            }
            return data
        }
        process.waitUntilExit()
        let data = try result.get()
        // Closing the pipe at the requested limit can end Git with SIGPIPE.
        guard exitCodes.contains(process.terminationStatus) || limit == data.count else { throw ReadError.commandFailed }
        return data
    }
}
