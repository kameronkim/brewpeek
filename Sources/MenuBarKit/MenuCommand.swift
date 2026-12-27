import AppKit

/// Only the embedded helper can ask the containing executable to run without a window.
package enum MenuCommand: String {
  case check
  case loginStatus, loginOn, loginOff, disableMenu
  package static let flag = "--brewpeek-menu"
  package static let deferred: Int32 = 75

  package func process(in bundle: MenuBundle) -> Process {
    let process = Process()
    process.executableURL = bundle.app.appendingPathComponent("Contents/MacOS/BrewPeek")
    process.arguments = [Self.flag, rawValue]
    process.standardInput = FileHandle.nullDevice
    process.standardOutput = FileHandle.nullDevice
    process.standardError = FileHandle.nullDevice
    process.qualityOfService = .utility
    return process
  }

  package static func request(in bundle: MenuBundle) -> MenuCommand? {
    let arguments = CommandLine.arguments
    guard arguments.count == 3, arguments[1] == flag,
      let parent = NSRunningApplication(processIdentifier: getppid()),
      parent.bundleIdentifier == bundle.helperID,
      parent.executableURL?.resolvingSymlinksInPath().path ==
        bundle.helper.appendingPathComponent("Contents/MacOS/BrewPeekHelper").resolvingSymlinksInPath().path
    else { return nil }
    return Self(rawValue: arguments[2])
  }
}

extension MenuBar {
  /// The notification is only a wake-up. A foreground check also requires a fresh local request.
  package static let requested = Notification.Name("com.kameronkim.brewpeek.menu.check")
  var requestURL: URL { directory.appendingPathComponent("menu-check-request") }

  private var recoveryURL: URL { directory.appendingPathComponent("menu-login-recovery") }

  // Only the helper initiating login-off can grant a single restart. Explicit Quit revokes it.
  package func requestLoginRecovery() throws {
    try Data().write(to: recoveryURL, options: .atomic)
  }

  @discardableResult
  package func clearLoginRecovery() -> Bool { unlink(recoveryURL.path) == 0 }

  package func requestCheck() throws {
    guard enabled else { return }
    try Data().write(to: requestURL, options: .atomic)
    DistributedNotificationCenter.default().postNotificationName(
      Self.requested, object: directory.path, userInfo: nil, deliverImmediately: true)
  }

  package func consumeRequest(now: Date = Date()) -> Bool {
    guard let timestamp = try? requestURL.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
      unlink(requestURL.path) == 0 else { return false }
    return enabled && (0..<15).contains(now.timeIntervalSince(timestamp))
  }
}
