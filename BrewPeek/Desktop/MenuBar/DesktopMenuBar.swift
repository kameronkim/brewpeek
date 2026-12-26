import AppKit
import MenuBarKit

extension DesktopApp {
  var menuBar: MenuBar { MenuBar(directory: output.deletingLastPathComponent()) }

  func startMenuBarIfEnabled() {
    guard menuBar.enabled, !terminating, !installingAppUpdate,
      let bundle = MenuBundle(app: Bundle.main.bundleURL), bundle.runningHelper == nil else { return }
    bundle.open(bundle.helper, activate: false) { [weak self] error in
      guard let self else { return }
      if self.terminating || !self.menuBar.enabled || self.installingAppUpdate {
        _ = bundle.runningHelper?.terminate()
      } else if let error {
        self.showError(error.localizedDescription)
      }
    }
  }

  @objc func toggleMenuBar() {
    guard !installingAppUpdate, !auxiliaryBusy else { return }
    do {
      try menuBar.setEnabled(!menuBar.enabled)
      if menuBar.enabled { startMenuBarIfEnabled() }
      else { stopMenuBar() }
    } catch { showError(error.localizedDescription) }
  }

  func stopMenuBar() {
    _ = MenuBundle(app: Bundle.main.bundleURL)?.runningHelper?.terminate()
  }
}
