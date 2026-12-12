import Darwin
import Foundation

enum HomebrewEnvironment {
  static func base(brew: String) -> [String: String] {
    var env = ProcessInfo.processInfo.environment
    env["HOMEBREW_NO_AUTO_UPDATE"] = "1"
    env["HOMEBREW_NO_API_AUTO_UPDATE"] = "1"
    env["HOMEBREW_NO_ANALYTICS"] = "1"
    // Keep background inspection under the same explicit trust policy as package operations.
    env.removeValue(forKey: "HOMEBREW_NO_REQUIRE_TAP_TRUST")
    env["PATH"] =
      URL(fileURLWithPath: brew).deletingLastPathComponent().path + ":/usr/bin:/bin:/usr/sbin:/sbin"
    return env
  }
}

/// One identifier policy for installed metadata and confirmed package operations.
enum HomebrewPackageName {
  /// Only the official core prefix is an alias; external Tap names stay distinct.
  static func formulaIdentity(_ name: String) -> String {
    let prefix = "homebrew/core/"
    return name.hasPrefix(prefix) ? String(name.dropFirst(prefix.count)) : name
  }

  static func isValid(_ name: String) -> Bool {
    name.range(
      of: #"^[a-zA-Z0-9][a-zA-Z0-9@+_.-]*(/[a-zA-Z0-9][a-zA-Z0-9@+_.-]*){0,2}$"#,
      options: .regularExpression) != nil
  }
}

/// Inventory collection and package operations share one nonblocking file lock.
enum HomebrewOperationLock {
  enum Failure: LocalizedError {
    case busy(String)
    var errorDescription: String? {
      switch self { case .busy(let message): return message }
    }
  }
  static func withLock<T>(
    at inventory: URL, createDirectory: Bool = true, lockName: String = ".homebrew-report.lock",
    openError: String = "Could not open the operation lock.",
    busyError: String = "Another BrewPeek operation is running. Try again when it finishes.",
    _ action: () throws -> T
  ) throws -> T {
    let directory = inventory.deletingLastPathComponent()
    if createDirectory { try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true) }
    let fd = open(
      directory.appendingPathComponent(lockName).path, createDirectory ? O_CREAT | O_RDWR : O_RDWR, 0o600)
    guard fd >= 0 else { throw InventoryError(message: openError) }
    defer { close(fd) }
    guard flock(fd, LOCK_EX | LOCK_NB) == 0 else {
      if errno == EWOULDBLOCK || errno == EAGAIN { throw Failure.busy(busyError) }
      throw InventoryError(message: openError)
    }
    defer { flock(fd, LOCK_UN) }
    return try action()
  }
}
