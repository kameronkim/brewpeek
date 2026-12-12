import Darwin
import Foundation

extension Inventory {
  final class CommandState {
    fileprivate let lock = NSLock()
    fileprivate var cancelled = false
    fileprivate var currentProcess: Process?
  }

  func cancel(waitForExit: Bool = true) {
    commandState.lock.lock()
    commandState.cancelled = true
    let task = commandState.currentProcess
    if let task, task.isRunning { task.terminate() }
    commandState.lock.unlock()
    guard let task, task.isRunning else { return }
    if !waitForExit {
      DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 0.2) {
        if task.isRunning { kill(task.processIdentifier, SIGKILL) }
      }
    } else {
      let deadline = ProcessInfo.processInfo.systemUptime + 0.2
      while task.isRunning && ProcessInfo.processInfo.systemUptime < deadline {
        Thread.sleep(forTimeInterval: 0.01)
      }
      if task.isRunning { kill(task.processIdentifier, SIGKILL) }
    }
  }
  var isCancelled: Bool {
    commandState.lock.lock()
    defer { commandState.lock.unlock() }
    return commandState.cancelled
  }
  func checkCancellation() throws {
    if isCancelled {
      throw InventoryError(
        message: NSLocalizedString("Inventory collection was cancelled.", comment: ""))
    }
  }

  struct CommandResult {
    let output: String
    let error: String
    let status: Int32
    let exited: Bool
  }
  /// Keep stdout separate from exit status for commands whose documented results use exit 1.
  /// Ordinary callers still require success through run(_:_:timeout:).
  func runResult(_ executable: String, _ arguments: [String], timeout: Double = 180) throws -> CommandResult {
    try checkCancellation()
    let fm = FileManager.default
    let dir = fm.temporaryDirectory.appendingPathComponent("brew-report-" + UUID().uuidString)
    try fm.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: dir) }
    let out = dir.appendingPathComponent("stdout")
    let err = dir.appendingPathComponent("stderr")
    fm.createFile(atPath: out.path, contents: nil)
    fm.createFile(atPath: err.path, contents: nil)
    let stdout = try FileHandle(forWritingTo: out)
    let stderr = try FileHandle(forWritingTo: err)
    defer {
      try? stdout.close()
      try? stderr.close()
    }
    let task = Process()
    task.executableURL = URL(fileURLWithPath: executable)
    task.arguments = arguments
    var env = HomebrewEnvironment.base(brew: brew)
    env["HOMEBREW_NO_UPDATE_CLEANUP"] = "1"
    task.environment = env
    task.standardOutput = stdout
    task.standardError = stderr
    task.standardInput = FileHandle.nullDevice
    let finished = DispatchSemaphore(value: 0)
    task.terminationHandler = { _ in finished.signal() }
    commandState.lock.lock()
    if commandState.cancelled {
      commandState.lock.unlock()
      throw InventoryError(
        message: NSLocalizedString("Inventory collection was cancelled.", comment: ""))
    }
    do {
      try task.run()
      commandState.currentProcess = task
    } catch {
      commandState.lock.unlock()
      throw error
    }
    commandState.lock.unlock()
    defer {
      commandState.lock.lock()
      commandState.currentProcess = nil
      commandState.lock.unlock()
    }
    if finished.wait(timeout: .now() + timeout) == .timedOut {
      task.terminate()
      if finished.wait(timeout: .now() + 2) == .timedOut {
        kill(task.processIdentifier, SIGKILL)
        finished.wait()
      }
      throw InventoryError(
        message: NSLocalizedString("The command timed out: ", comment: "") + executable + " "
          + arguments.joined(separator: " "))
    }
    try checkCancellation()
    return CommandResult(
      output: try String(contentsOf: out, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines),
      error: (try? String(contentsOf: err, encoding: .utf8)) ?? "",
      status: task.terminationStatus, exited: task.terminationReason == .exit)
  }
  func run(_ executable: String, _ arguments: [String], timeout: Double = 180) throws -> String {
    let result = try runResult(executable, arguments, timeout: timeout)
    guard result.exited, result.status == 0 else {
      throw InventoryError(message: executable + " " + arguments.joined(separator: " ") + "\n" + result.error)
    }
    return result.output
  }
}
