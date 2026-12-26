import AppKit
import MenuBarKit

@main
final class MenuBarApp: NSObject, NSApplicationDelegate {
  private let files = MenuBar()
  private let bundle: MenuBundle
  private var item: NSStatusItem!

  init(bundle: MenuBundle) { self.bundle = bundle }

  static func main() {
    guard MenuBar().enabled, let bundle = MenuBundle(helper: Bundle.main.bundleURL) else { return }
    let app = NSApplication.shared
    let delegate = MenuBarApp(bundle: bundle)
    app.delegate = delegate
    app.run()
    withExtendedLifetime(delegate) {}
  }

  func applicationDidFinishLaunching(_ notification: Notification) {
    DistributedNotificationCenter.default().addObserver(self, selector: #selector(syncState),
      name: MenuBar.changed, object: files.directory.path)
    item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    item.button?.image = StatusIcon.image(updates: false)
    item.button?.setAccessibilityLabel("BrewPeek")
    let menu = NSMenu()
    menu.autoenablesItems = false
    func action(_ title: String, _ selector: Selector) -> NSMenuItem {
      let entry = menu.addItem(withTitle: NSLocalizedString(title, comment: ""), action: selector, keyEquivalent: "")
      entry.target = self
      return entry
    }
    _ = action("Open BrewPeek", #selector(openApp))
    menu.addItem(.separator())
    action("Keep in Menu Bar", #selector(disable)).state = .on
    menu.addItem(.separator())
    _ = action("Quit BrewPeek", #selector(quit))
    item.menu = menu
    syncState()
  }

  @objc private func syncState() {
    if !files.enabled { NSApp.terminate(nil) }
  }

  @objc private func openApp() {
    bundle.open(bundle.app, activate: true) { error in
      if let error { NSAlert(error: error).runModal() }
    }
  }

  @objc private func disable() {
    do {
      try files.setEnabled(false)
      NSApp.terminate(nil)
    } catch { NSAlert(error: error).runModal() }
  }

  @objc private func quit() {
    // The main app owns queue confirmation and active-operation safeguards.
    if let app = bundle.runningApp { _ = app.terminate() }
    else { NSApp.terminate(nil) }
  }
}
