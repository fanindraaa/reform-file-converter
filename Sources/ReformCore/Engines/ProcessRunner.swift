import Foundation

public struct ProcessResult: Sendable {
    public let exitCode: Int32
    public let stdout: String
    public let stderr: String
}

public enum ProcessRunner {
    /// Upper bound on captured stdout/stderr per process. Prevents a malicious input from
    /// making a helper tool flood memory (zip bombs, endless ffmpeg logs, crafted JSON, etc.).
    public static let maxCapturedOutputBytes = 64 * 1024 * 1024

    private final class RunState: @unchecked Sendable {
        private let lock = NSLock()
        private var cancelled = false
        private var exceeded = false

        func markCancelled() {
            lock.lock()
            cancelled = true
            lock.unlock()
        }

        func markExceeded() {
            lock.lock()
            exceeded = true
            lock.unlock()
        }

        var wasCancelled: Bool {
            lock.lock()
            defer { lock.unlock() }
            return cancelled
        }

        var wasExceeded: Bool {
            lock.lock()
            defer { lock.unlock() }
            return exceeded
        }
    }

    private final class LockedBuffer: @unchecked Sendable {
        private let lock = NSLock()
        private let limit: Int
        private var data = Data()
        private var lineBuffer = ""
        private var exceeded = false

        init(limit: Int) {
            self.limit = limit
        }

        /// Returns false if appending this chunk would exceed the capture limit.
        func append(_ chunk: Data, onLine: (@Sendable (String) -> Void)?) -> Bool {
            lock.lock()
            defer { lock.unlock() }
            if exceeded { return false }
            guard data.count + chunk.count <= limit else {
                exceeded = true
                return false
            }
            data.append(chunk)
            if let onLine, let str = String(data: chunk, encoding: .utf8) {
                lineBuffer += str
                let parts = lineBuffer.components(separatedBy: CharacterSet.newlines)
                if parts.count > 1 {
                    for line in parts.dropLast() {
                        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
                        if !trimmed.isEmpty {
                            onLine(trimmed)
                        }
                    }
                    lineBuffer = parts.last ?? ""
                }
            }
            return true
        }

        func flushRemaining(onLine: (@Sendable (String) -> Void)?) -> String {
            lock.lock()
            defer { lock.unlock() }
            if let onLine {
                let trimmed = lineBuffer.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty {
                    onLine(trimmed)
                }
                lineBuffer = ""
            }
            return String(data: data, encoding: .utf8) ?? ""
        }
    }

    public static func run(
        executable: URL,
        arguments: [String],
        currentDirectory: URL? = nil,
        onStdoutLine: (@Sendable (String) -> Void)? = nil
    ) async throws -> ProcessResult {
        try Task.checkCancellation()

        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        if let dir = currentDirectory {
            process.currentDirectoryURL = dir
        }

        // Pass only a minimal, vetted environment. This avoids leaking secrets from the
        // user's shell and ignores loader-injection / tool-specific variables (DYLD_*, FFREPORT, …).
        let currentEnv = ProcessInfo.processInfo.environment
        var env: [String: String] = [:]
        for key in ["HOME", "TMPDIR", "USER", "LOGNAME", "LANG", "LC_CTYPE", "LC_ALL", "TZ", "XDG_CONFIG_HOME", "XDG_CACHE_HOME"] {
            if let value = currentEnv[key] {
                env[key] = value
            }
        }
        let extraPath = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
        env["PATH"] = currentEnv["PATH"].map { "\(extraPath):\($0)" } ?? extraPath
        process.environment = env

        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe

        let outBuf = LockedBuffer(limit: maxCapturedOutputBytes)
        let errBuf = LockedBuffer(limit: maxCapturedOutputBytes)
        let state = RunState()

        stdoutPipe.fileHandleForReading.readabilityHandler = { handle in
            let chunk = handle.availableData
            guard !chunk.isEmpty else { return }
            if !outBuf.append(chunk, onLine: onStdoutLine) {
                state.markExceeded()
                if process.isRunning {
                    process.terminate()
                }
            }
        }

        stderrPipe.fileHandleForReading.readabilityHandler = { handle in
            let chunk = handle.availableData
            guard !chunk.isEmpty else { return }
            if !errBuf.append(chunk, onLine: nil) {
                state.markExceeded()
                if process.isRunning {
                    process.terminate()
                }
            }
        }

        let toolName = executable.lastPathComponent

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                process.terminationHandler = { proc in
                    stdoutPipe.fileHandleForReading.readabilityHandler = nil
                    stderrPipe.fileHandleForReading.readabilityHandler = nil

                    let remainingOut = stdoutPipe.fileHandleForReading.readDataToEndOfFile()
                    let outAccepted = remainingOut.isEmpty || outBuf.append(remainingOut, onLine: onStdoutLine)
                    let remainingErr = stderrPipe.fileHandleForReading.readDataToEndOfFile()
                    let errAccepted = remainingErr.isEmpty || errBuf.append(remainingErr, onLine: nil)
                    if !outAccepted || !errAccepted {
                        state.markExceeded()
                    }

                    let outString = outBuf.flushRemaining(onLine: onStdoutLine)
                    let errString = errBuf.flushRemaining(onLine: nil)

                    if state.wasCancelled {
                        continuation.resume(throwing: ConversionError.cancelled)
                    } else if state.wasExceeded {
                        continuation.resume(throwing: ConversionError.processFailed(
                            "\(toolName) produced more output than Reform can safely process and was stopped."
                        ))
                    } else if proc.terminationReason == .uncaughtSignal {
                        continuation.resume(throwing: ConversionError.processFailed(
                            "\(toolName) was terminated unexpectedly."
                        ))
                    } else {
                        continuation.resume(returning: ProcessResult(
                            exitCode: proc.terminationStatus,
                            stdout: outString,
                            stderr: errString
                        ))
                    }
                }

                do {
                    try process.run()
                    // Cover the race where cancellation arrived before launch completed.
                    if state.wasCancelled, process.isRunning {
                        process.terminate()
                    }
                } catch {
                    stdoutPipe.fileHandleForReading.readabilityHandler = nil
                    stderrPipe.fileHandleForReading.readabilityHandler = nil
                    continuation.resume(throwing: error)
                }
            }
        } onCancel: {
            state.markCancelled()
            if process.isRunning {
                process.terminate()
            }
        }
    }
}
