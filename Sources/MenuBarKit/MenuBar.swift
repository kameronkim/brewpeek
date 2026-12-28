import AppKit

/// Both executables use the same opt-in and exchange files, never executable paths from preferences.
package struct MenuBar {
  package static let directory = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
    .appendingPathComponent("BrewPeek", isDirectory: true)
  package static let changed = Notification.Name("com.kameronkim.brewpeek.menu.changed")
  package static let opened = Notification.Name("com.kameronkim.brewpeek.menu.opened")
  package static let helperPath = "Contents/Library/LoginItems/BrewPeekHelper.app"

  package let directory: URL
  package init(directory: URL = Self.directory) { self.directory = directory }

  var enabledFile: URL { directory.appendingPathComponent("menu-bar-enabled") }
  package var enabled: Bool {
    var info = stat()
    return lstat(enabledFile.path, &info) == 0 && info.st_mode & S_IFMT == S_IFREG
  }

  package func setEnabled(_ value: Bool) throws {
    guard value != enabled else { return }
    if value {
      try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    } else if unlink(enabledFile.path) != 0 && errno != ENOENT {
      throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
    }
    // A late write from the last session must not seed a new opt-in.
    unlink(requestURL.path)
    clearLoginRecovery()
    unlink(directory.appendingPathComponent("menu-updates.json").path)
    if value { try Data().write(to: enabledFile, options: .atomic) }
    notify()
  }

  package func notify(storageFailure: Bool = false) {
    DistributedNotificationCenter.default().postNotificationName(
      Self.changed, object: directory.path, userInfo: storageFailure ? ["storageFailure": true] : nil,
      deliverImmediately: true)
  }
}

package struct MenuBundle {
  package let app: URL
  package let identifier: String
  package var helper: URL { app.appendingPathComponent(MenuBar.helperPath) }
  package var helperID: String { identifier + ".helper" }

  package init?(app: URL) {
    guard let bundle = Bundle(url: app), let id = bundle.bundleIdentifier,
      bundle.executableURL?.lastPathComponent == "BrewPeek",
      Bundle(url: app.appendingPathComponent(MenuBar.helperPath))?.bundleIdentifier == id + ".helper"
    else { return nil }
    self.app = app
    identifier = id
  }

  package init?(helper: URL) {
    var app = helper
    for _ in MenuBar.helperPath.split(separator: "/") { app.deleteLastPathComponent() }
    self.init(app: app)
    guard self.helper.standardizedFileURL.path == helper.standardizedFileURL.path else { return nil }
  }

  private func running(_ url: URL, id: String) -> [NSRunningApplication] {
    NSRunningApplication.runningApplications(withBundleIdentifier: id).filter {
      !$0.isTerminated && $0.bundleURL?.resolvingSymlinksInPath().path == url.resolvingSymlinksInPath().path
    }
  }

  // Copies share one menu item, but only the owning copy can stop its helper.
  package var hasRunningHelper: Bool {
    NSRunningApplication.runningApplications(withBundleIdentifier: helperID).contains { process in
      guard !process.isTerminated, let url = process.bundleURL else { return false }
      return recognizesHelper(at: url)
    }
  }

  package func recognizesHelper(at url: URL) -> Bool {
    MenuBundle(helper: url.resolvingSymlinksInPath())?.identifier == identifier
  }

  package var runningHelpers: [NSRunningApplication] { running(helper, id: helperID) }
  package var runningApp: NSRunningApplication? { running(app, id: identifier).first }

  package func open(_ url: URL, activate: Bool, completion: @escaping (Error?) -> Void) {
    let configuration = NSWorkspace.OpenConfiguration()
    configuration.activates = activate
    configuration.addsToRecentItems = false
    configuration.promptsUserIfNeeded = false
    NSWorkspace.shared.openApplication(at: url, configuration: configuration) { app, error in
      DispatchQueue.main.async {
        if let error { completion(error) }
        else if app?.bundleURL?.resolvingSymlinksInPath().path != url.resolvingSymlinksInPath().path {
          completion(CocoaError(.executableLoad))
        } else { completion(nil) }
      }
    }
  }
}
