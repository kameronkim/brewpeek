import AppKit

/// Both executables use the same opt-in and exchange files, never executable paths from preferences.
package struct MenuBar {
  package static let directory = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
    .appendingPathComponent("BrewPeek", isDirectory: true)
  package static let changed = Notification.Name("com.kameronkim.brewpeek.menu.changed")
  package static let openUpdates = Notification.Name("com.kameronkim.brewpeek.menu.openUpdates")
  package static let helperPath = "Contents/Library/LoginItems/BrewPeekHelper.app"

  package let directory: URL
  package init(directory: URL = Self.directory) { self.directory = directory }

  var enabledFile: URL { directory.appendingPathComponent("menu-bar-enabled") }
  package var enabled: Bool { FileManager.default.fileExists(atPath: enabledFile.path) }

  package func setEnabled(_ value: Bool) throws {
    if value {
      try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
      try Data().write(to: enabledFile, options: .atomic)
    } else if enabled {
      try FileManager.default.removeItem(at: enabledFile)
      try? FileManager.default.removeItem(at: requestURL)
      try? FileManager.default.removeItem(at: directory.appendingPathComponent("menu-updates.json"))
    }
    notify()
  }

  package func notify() {
    DistributedNotificationCenter.default().postNotificationName(
      Self.changed, object: directory.path, userInfo: nil, deliverImmediately: true)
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

  private func running(_ url: URL, id: String) -> NSRunningApplication? {
    NSRunningApplication.runningApplications(withBundleIdentifier: id).first {
      !$0.isTerminated && $0.bundleURL?.resolvingSymlinksInPath().path == url.resolvingSymlinksInPath().path
    }
  }

  package var runningHelper: NSRunningApplication? { running(helper, id: helperID) }
  package var runningApp: NSRunningApplication? { running(app, id: identifier) }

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
