import AppKit
import MenuBarKit

@main
final class MenuBarApp: NSObject, NSApplicationDelegate, NSMenuDelegate {
  private let files = MenuBar()
  private let bundle: MenuBundle
  private var item: NSStatusItem!
  private lazy var monitor = PackageMonitor(files: files, bundle: bundle)
  private lazy var login = LoginMenu(bundle: bundle)
  private let summary = NSMenuItem()
  private let detail = NSMenuItem()
  private var checkItem: NSMenuItem!
  private var hasUpdates = false
  private var menuOpen = false

  init(bundle: MenuBundle) { self.bundle = bundle }

  static func main() {
    guard let bundle = MenuBundle(helper: Bundle.main.bundleURL),
      let ownership = MenuBar().claimHelper() else { return }
    let app = NSApplication.shared
    let delegate = MenuBarApp(bundle: bundle)
    app.delegate = delegate
    app.run()
    withExtendedLifetime((delegate, ownership)) {}
  }

  func applicationDidFinishLaunching(_ notification: Notification) {
    guard files.canLaunch else { NSApp.terminate(nil); return }
    DistributedNotificationCenter.default().addObserver(self, selector: #selector(syncState),
      name: MenuBar.changed, object: files.directory.path)
    item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    item.button?.image = StatusIcon.image(updates: false)
    item.button?.setAccessibilityLabel("BrewPeek")
    let menu = NSMenu()
    menu.delegate = self
    menu.autoenablesItems = false
    func action(_ title: String, _ selector: Selector) -> NSMenuItem {
      let entry = menu.addItem(withTitle: NSLocalizedString(title, comment: ""), action: selector, keyEquivalent: "")
      entry.target = self
      return entry
    }
    summary.isEnabled = false
    detail.isEnabled = false
    menu.addItem(summary)
    menu.addItem(detail)
    menu.addItem(.separator())
    _ = action("Open BrewPeek", #selector(openApp))
    checkItem = action("Check for Package Updates", #selector(checkPackages))
    menu.addItem(.separator())
    login.install(in: menu)
    menu.addItem(.separator())
    _ = action("Quit BrewPeek", #selector(quit))
    item.menu = menu
    monitor.didChange = { [weak self] in self?.updateMenu() }
    syncState(nil)
  }

  func menuWillOpen(_ menu: NSMenu) {
    guard files.canLaunch else { NSApp.terminate(nil); return }
    menuOpen = true
    login.refresh()
    updateMenu()
  }

  func menuDidClose(_ menu: NSMenu) { menuOpen = false }

  private func updateMenu() {
    let result = monitor.result
    let count = result.count ?? 0
    if hasUpdates != (count > 0) {
      hasUpdates = count > 0
      item.button?.image = StatusIcon.image(updates: hasUpdates)
    }
    let title: String
    switch count {
    case 0: title = NSLocalizedString("No updates available", comment: "")
    case 1: title = NSLocalizedString("1 update available", comment: "")
    default: title = String(format: NSLocalizedString("%ld updates available", comment: ""), count)
    }
    if monitor.checking { summary.title = NSLocalizedString("Checking for updates…", comment: "") }
    else if monitor.postponed { summary.title = NSLocalizedString("Check postponed", comment: "") }
    else if result.failedAt != nil { summary.title = NSLocalizedString("Update check failed", comment: "") }
    else if result.count == nil { summary.title = NSLocalizedString("Not checked yet", comment: "") }
    else { summary.title = title }
    checkItem.isEnabled = !monitor.checking
    detail.isHidden = result.checkedAt == nil
    if menuOpen, let date = result.checkedAt {
      let now = Date()
      if abs(now.timeIntervalSince(date)) < 60 {
        detail.title = NSLocalizedString("Last checked just now", comment: "")
      } else {
        let relative = RelativeDateTimeFormatter().localizedString(for: date, relativeTo: now)
        detail.title = String(format: NSLocalizedString("Last checked %@", comment: ""), relative)
      }
      if result.failedAt != nil { detail.title += " · " + title }
    }
    item.button?.setAccessibilityLabel("BrewPeek · " + summary.title)
  }

  @objc private func checkPackages() { monitor.check() }

  func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
    monitor.stop()
  }

  @objc private func syncState(_ notification: Notification?) {
    guard files.enabled else { NSApp.terminate(nil); return }
    monitor.readResult(storageFailure: notification?.userInfo?["storageFailure"] as? Bool == true)
  }

  @objc private func openApp() {
    bundle.open(bundle.app, activate: true) { [weak self] error in
      if let error { NSAlert(error: error).runModal(); return }
      guard let self else { return }
      DistributedNotificationCenter.default().postNotificationName(
        MenuBar.opened, object: self.files.directory.path, userInfo: nil, deliverImmediately: true)
    }
  }

  @objc private func quit() {
    // The main app owns queue confirmation and active-operation safeguards.
    if let app = bundle.runningApp { _ = app.terminate() }
    else {
      files.clearLoginRecovery()
      NSApp.terminate(nil)
    }
  }
}
