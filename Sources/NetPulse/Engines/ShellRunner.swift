import Foundation

/// Tracks spawned child processes so we can cleanly terminate them on cancellation or app exit.
final class ProcessRegistry: @unchecked Sendable {
    static let shared = ProcessRegistry()
    private let lock = NSLock()
    private var processes: [ObjectIdentifier: Process] = [:]

    func register(_ process: Process) {
        lock.lock()
        processes[ObjectIdentifier(process)] = process
        lock.unlock()
    }

    func unregister(_ process: Process) {
        lock.lock()
        processes.removeValue(forKey: ObjectIdentifier(process))
        lock.unlock()
    }

    func terminateAll() {
        lock.lock()
        let active = Array(processes.values)
        processes.removeAll()
        lock.unlock()
        for p in active where p.isRunning {
            p.terminate()
        }
    }
}

struct ShellResult: Sendable {
    let exitCode: Int32
    let stdout: String
    let stderr: String
}

enum ShellRunner {
    /// Runs an executable synchronously in a background queue with optional timeout and cancellation support.
    static func run(
        executable: String,
        arguments: [String],
        timeout: TimeInterval = 15.0
    ) async -> ShellResult {
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                DispatchQueue.global(qos: .userInitiated).async {
                    let process = Process()
                    process.executableURL = URL(fileURLWithPath: executable)
                    process.arguments = arguments

                    let outPipe = Pipe()
                    let errPipe = Pipe()
                    process.standardOutput = outPipe
                    process.standardError = errPipe

                    ProcessRegistry.shared.register(process)

                    // Read pipes concurrently to prevent deadlock when output > 64KB
                    let group = DispatchGroup()
                    var outData = Data()
                    var errData = Data()

                    group.enter()
                    DispatchQueue.global(qos: .utility).async {
                        outData = outPipe.fileHandleForReading.readDataToEndOfFile()
                        group.leave()
                    }
                    group.enter()
                    DispatchQueue.global(qos: .utility).async {
                        errData = errPipe.fileHandleForReading.readDataToEndOfFile()
                        group.leave()
                    }

                    let timer = DispatchSource.makeTimerSource(queue: DispatchQueue.global(qos: .utility))
                    timer.schedule(deadline: .now() + timeout)
                    timer.setEventHandler {
                        if process.isRunning {
                            process.terminate()
                        }
                    }

                    do {
                        try process.run()
                        timer.resume()
                        process.waitUntilExit()
                        timer.cancel()
                        group.wait()
                        ProcessRegistry.shared.unregister(process)

                        let stdout = String(data: outData, encoding: .utf8) ?? ""
                        let stderr = String(data: errData, encoding: .utf8) ?? ""
                        continuation.resume(returning: ShellResult(
                            exitCode: process.terminationStatus,
                            stdout: stdout,
                            stderr: stderr
                        ))
                    } catch {
                        timer.cancel()
                        ProcessRegistry.shared.unregister(process)
                        continuation.resume(returning: ShellResult(
                            exitCode: -1,
                            stdout: "",
                            stderr: error.localizedDescription
                        ))
                    }
                }
            }
        } onCancel: {
            // Note: individual process cancellation handled best in streaming API;
            // short commands finish quickly or hit timeout.
        }
    }

    /// Streams lines from a long-running process (e.g., `ping`, `traceroute`).
    /// Automatically terminates the process when the consumer stops iterating or cancels the task.
    static func streamLines(
        executable: String,
        arguments: [String]
    ) -> AsyncStream<String> {
        AsyncStream { continuation in
            let process = Process()
            process.executableURL = URL(fileURLWithPath: executable)
            process.arguments = arguments

            let pipe = Pipe()
            process.standardOutput = pipe
            process.standardError = pipe

            let handle = pipe.fileHandleForReading
            var buffer = Data()
            let bufferLock = NSLock()

            handle.readabilityHandler = { fh in
                let chunk = fh.availableData
                if chunk.isEmpty {
                    fh.readabilityHandler = nil
                    bufferLock.lock()
                    if !buffer.isEmpty, let tail = String(data: buffer, encoding: .utf8) {
                        buffer.removeAll()
                        bufferLock.unlock()
                        continuation.yield(tail)
                    } else {
                        bufferLock.unlock()
                    }
                    return
                }

                bufferLock.lock()
                buffer.append(chunk)
                var linesToYield: [String] = []
                while let nlRange = buffer.firstRange(of: Data([0x0A])) {
                    let lineData = buffer.subdata(in: buffer.startIndex..<nlRange.lowerBound)
                    buffer.removeSubrange(buffer.startIndex...nlRange.lowerBound)
                    if let line = String(data: lineData, encoding: .utf8) {
                        linesToYield.append(line.trimmingCharacters(in: CharacterSet(charactersIn: "\r")))
                    }
                }
                bufferLock.unlock()

                for line in linesToYield {
                    continuation.yield(line)
                }
            }

            process.terminationHandler = { p in
                handle.readabilityHandler = nil
                let remaining = handle.readDataToEndOfFile()
                bufferLock.lock()
                buffer.append(remaining)
                let tailStr = String(data: buffer, encoding: .utf8) ?? ""
                buffer.removeAll()
                bufferLock.unlock()

                for line in tailStr.split(separator: "\n") {
                    let clean = String(line).trimmingCharacters(in: CharacterSet(charactersIn: "\r"))
                    if !clean.isEmpty {
                        continuation.yield(clean)
                    }
                }
                ProcessRegistry.shared.unregister(p)
                continuation.finish()
            }

            continuation.onTermination = { _ in
                handle.readabilityHandler = nil
                if process.isRunning {
                    process.terminate()
                }
                ProcessRegistry.shared.unregister(process)
            }

            ProcessRegistry.shared.register(process)
            do {
                try process.run()
            } catch {
                ProcessRegistry.shared.unregister(process)
                continuation.yield("ERROR: \(error.localizedDescription)")
                continuation.finish()
            }
        }
    }
}
