import Foundation

/// Runs this same executable in helper mode and hands its output lines, then
/// its exit status, to the main thread in order.
final class HelperProcess {
    private let process = Process()
    private(set) var wasTerminated = false

    /// - Parameter input: bytes for the helper's standard input, if it reads any.
    init?(arguments: [String], input: Data? = nil, gentle: Bool,
          onLine: @escaping (String) -> Void, onExit: @escaping (Int32) -> Void) {
        guard let executable = Bundle.main.executableURL else { return nil }
        process.executableURL = executable
        process.arguments = ["--helper"] + arguments
        process.qualityOfService = gentle ? .utility : .userInitiated
        let output = Pipe()
        let stdin = Pipe()
        process.standardOutput = output
        process.standardInput = input == nil ? FileHandle.nullDevice : stdin
        do { try process.run() } catch { return nil }

        if let input {
            // Small enough to fit the pipe buffer in practice; written off the main thread anyway.
            DispatchQueue.global(qos: .utility).async {
                try? stdin.fileHandleForWriting.write(contentsOf: input)
                try? stdin.fileHandleForWriting.close()
            }
        }

        let process = self.process
        DispatchQueue.global(qos: .utility).async {
            let handle = output.fileHandleForReading
            var pending = Data()
            while true {
                let chunk = handle.availableData
                if chunk.isEmpty { break }
                pending.append(chunk)
                var lines: [String] = []
                while let newline = pending.firstIndex(of: 0x0A) {
                    lines.append(String(decoding: pending[pending.startIndex..<newline], as: UTF8.self))
                    pending.removeSubrange(pending.startIndex...newline)
                }
                if !lines.isEmpty {
                    DispatchQueue.main.async { lines.forEach(onLine) }
                }
            }
            process.waitUntilExit()
            let status = process.terminationStatus
            DispatchQueue.main.async { onExit(status) }
        }
    }

    /// Stops the helper. Only used for scans, which change nothing on disk.
    func terminate() {
        wasTerminated = true
        if process.isRunning { process.terminate() }
    }
}
