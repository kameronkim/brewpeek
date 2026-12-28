import Darwin
import Foundation

/// File-backed output belongs to one read-only command. Streaming mutations use a pipe.
final class CommandOutputFiles {
  private let directory: URL
  let output: URL
  let diagnostics: URL
  private var handles: [FileHandle] = []

  init(for task: Process, combined: Bool = false) throws {
    let fm = FileManager.default
    directory = fm.temporaryDirectory.appendingPathComponent("brewpeek-command-" + UUID().uuidString)
    output = directory.appendingPathComponent("stdout")
    diagnostics = combined ? output : directory.appendingPathComponent("stderr")
    try fm.createDirectory(at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])

    func writer(_ url: URL) throws -> FileHandle {
      guard fm.createFile(atPath: url.path, contents: nil, attributes: [.posixPermissions: 0o600])
      else { throw CocoaError(.fileWriteUnknown) }
      let handle = try FileHandle(forWritingTo: url)
      handles.append(handle)
      return handle
    }

    do {
      let stdout = try writer(output)
      task.standardInput = FileHandle.nullDevice
      task.standardOutput = stdout
      task.standardError = combined ? stdout : try writer(diagnostics)
    } catch {
      close()
      throw error
    }
  }

  func close() {
    for handle in handles { try? handle.close() }
    handles.removeAll()
    try? FileManager.default.removeItem(at: directory)
  }
}

/// Shared only between the UI cancellation action and the read-only preparation worker.
final class UpgradePreparation {
  private let lock = NSLock()
  private var cancelled = false
  private let stopLock = NSLock()
  private var currentProcess: Process?
  private var files: CommandOutputFiles?
  private let deadline: TimeInterval
  init(timeout: TimeInterval = 180) {
    deadline = ProcessInfo.processInfo.systemUptime + timeout
  }
  func cancel() {
    lock.lock()
    cancelled = true
    if let task = currentProcess, task.isRunning { task.terminate() }
    lock.unlock()
  }

  /// Launch and register atomically so cancellation cannot miss a just-started query.
  func start(_ task: Process, combinedOutput: Bool) throws -> CommandOutputFiles {
    lock.lock()
    defer { lock.unlock() }
    try checkLocked()
    let files = try CommandOutputFiles(for: task, combined: combinedOutput)
    do {
      try task.run()
    } catch {
      files.close()
      throw error
    }
    currentProcess = task
    self.files = files
    return files
  }

  func finish(_ task: Process) {
    lock.lock()
    defer { lock.unlock() }
    guard currentProcess === task else { return }
    files?.close()
    currentProcess = nil
    files = nil
  }

  /// Used only for read-only preparation. Package mutations must never be interrupted here.
  func stop(_ task: Process) {
    stopLock.lock()
    defer { stopLock.unlock() }
    if task.isRunning {
      task.terminate()
      let deadline = ProcessInfo.processInfo.systemUptime + 0.5
      while task.isRunning && ProcessInfo.processInfo.systemUptime < deadline {
        Thread.sleep(forTimeInterval: 0.02)
      }
      if task.isRunning { kill(task.processIdentifier, SIGKILL) }
    }
    task.waitUntilExit()
  }

  /// App termination waits for the owned query and removes its temporary output.
  func cancelAndWait() {
    lock.lock()
    cancelled = true
    let task = currentProcess
    lock.unlock()
    if let task {
      stop(task)
      finish(task)
    }
  }

  private func checkLocked() throws {
    if cancelled { throw InventoryError(message: "Package check cancelled.") }
    if ProcessInfo.processInfo.systemUptime >= deadline {
      throw InventoryError(message: "The package check timed out. Please try again.")
    }
  }

  func check() throws {
    lock.lock()
    defer { lock.unlock() }
    try checkLocked()
  }
}

/// Keep recent activity in a byte-bounded buffer without splitting a UTF-8 scalar.
struct UpdateLogBuffer {
  private static let byteLimit = 1_000_000
  private var bytes = Data()
  var isEmpty: Bool { bytes.isEmpty }
  var text: String { String(decoding: bytes, as: UTF8.self) }

  mutating func append(_ text: String) {
    bytes.append(contentsOf: text.utf8)
    if bytes.count > Self.byteLimit {
      // Trim in batches to avoid copying the entire buffer for every new line.
      bytes = Data(bytes.suffix(Self.byteLimit / 2).drop(while: { $0 & 0xc0 == 0x80 }))
    }
  }
  mutating func removeAll() { bytes.removeAll(keepingCapacity: true) }
}

/// Batch streamed output while allowing each operation to attach its own progress fields.
struct PackageActivityBuffer {
  private var pending = UpdateLogBuffer()
  private var lastDelivery: TimeInterval?

  mutating func append(_ text: String, separator: String = "") -> String? {
    if !pending.isEmpty { pending.append(separator) }
    pending.append(text)
    let now = ProcessInfo.processInfo.systemUptime
    if let lastDelivery, now - lastDelivery < 0.1 { return nil }
    return flush()
  }

  mutating func flush() -> String? {
    guard !pending.isEmpty else { return nil }
    let text = pending.text
    pending.removeAll()
    lastDelivery = ProcessInfo.processInfo.systemUptime
    return text
  }
}

/// Compile each package-name boundary pattern once per operation, including newly discovered names.
struct PackageActivityMatcher {
  private var patterns: [String: NSRegularExpression] = [:]

  mutating func matches(_ package: HomebrewPackageName, in line: String, allowBare: Bool) -> Bool {
    matchesName(package.qualifiedName, in: line) || (allowBare && matchesName(package.token, in: line))
  }

  private mutating func matchesName(_ name: String, in line: String) -> Bool {
    let pattern: NSRegularExpression
    if let cached = patterns[name] {
      pattern = cached
    } else {
      let expression = "(?<![A-Za-z0-9@+_./-])" + NSRegularExpression.escapedPattern(for: name)
        + "(?![A-Za-z0-9@+_./-])"
      guard let compiled = try? NSRegularExpression(pattern: expression) else { return false }
      patterns[name] = compiled
      pattern = compiled
    }
    return pattern.firstMatch(in: line, range: NSRange(line.startIndex..<line.endIndex, in: line)) != nil
  }
}

/// Progress hints only: dependency identities come from headings, never their version annotations.
struct HomebrewDependencyHeading {
  let parent: String
  let names: [String]

  private static let heading = try! NSRegularExpression(
    pattern: #"^(?:==>\s*)?(?:Installing|Upgrading) (?:dependencies for ([^:]+)|([^:]+) dependency):\s*(.+)$"#)
  private static let entry = try! NSRegularExpression(
    pattern: #"^([A-Za-z0-9][A-Za-z0-9@+_./-]*)(?:\s+(?:\([^()\r\n]*\)|[↑✔✓]))*$"#)

  static func parse(_ line: String) -> HomebrewDependencyHeading? {
    let text = line.replacingOccurrences(
      of: #"\x1B\[[0-?]*[ -/]*[@-~]"#, with: "", options: .regularExpression
    ).trimmingCharacters(in: .whitespacesAndNewlines)
    let whole = NSRange(text.startIndex..<text.endIndex, in: text)
    guard let match = heading.firstMatch(in: text, range: whole) else { return nil }
    func capture(_ index: Int) -> String? {
      Range(match.range(at: index), in: text).map { String(text[$0]) }
    }
    guard let parent = capture(1) ?? capture(2), HomebrewPackageName.isValid(parent),
      let body = capture(3) else { return nil }
    let summary = capture(1) != nil
    let entries = summary
      ? body.replacingOccurrences(of: #",\s*(?:and\s+)?|\s+and\s+"#, with: "\n", options: .regularExpression)
        .components(separatedBy: "\n")
      : [body]
    var seen = Set<HomebrewPackageName>()
    let names = entries.compactMap { value -> String? in
      let value = value.trimmingCharacters(in: .whitespacesAndNewlines)
      guard let found = entry.firstMatch(in: value, range: NSRange(value.startIndex..<value.endIndex, in: value)),
        let range = Range(found.range(at: 1), in: value) else { return nil }
      let name = String(value[range])
      guard HomebrewPackageName.isValid(name),
        seen.insert(.formula(name)).inserted else { return nil }
      return name
    }
    return names.isEmpty ? nil : HomebrewDependencyHeading(parent: parent, names: names)
  }
}
