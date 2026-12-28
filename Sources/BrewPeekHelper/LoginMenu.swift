import AppKit
import MenuBarKit

/// Keep Service Management in the enclosing app. Query its current state only when the menu opens.
final class LoginMenu: NSObject {
  private let bundle: MenuBundle
  private var command: MenuCommand?
  private var login: LoginStatus = .unavailable
  private let keep = NSMenuItem()
  private let launch = NSMenuItem()

  init(bundle: MenuBundle) { self.bundle = bundle }

  func install(in menu: NSMenu) {
    keep.title = NSLocalizedString("Keep in Menu Bar", comment: "")
    keep.target = self
    keep.action = #selector(disable)
    keep.state = .on
    menu.addItem(keep)
    launch.target = self
    launch.action = #selector(toggle)
    login.display(in: launch)
    launch.isEnabled = false
    menu.addItem(launch)
  }

  func refresh() { send(.loginStatus) }

  @objc private func toggle() { send(login == .enabled ? .loginOff : .loginOn) }

  @objc private func disable() { send(.disableMenu) }

  private func send(_ request: MenuCommand) {
    guard command == nil else { return }
    command = request
    launch.isEnabled = false
    keep.isEnabled = false
    let worker = request.process(in: bundle)
    worker.terminationHandler = { [weak self] task in
      DispatchQueue.main.async { self?.finish(task.terminationReason == .exit ? task.terminationStatus : 1) }
    }
    do {
      if request == .loginOff { try MenuBar().requestLoginRecovery() }
      try worker.run()
    } catch {
      if request == .loginOff { MenuBar().clearLoginRecovery() }
      finish(1)
    }
  }

  private func finish(_ result: Int32) {
    let request = command
    command = nil
    if request == .disableMenu && result == 0 {
      NSApp.terminate(nil)
      return
    }
    if let status = LoginStatus(rawValue: result) {
      login = status
    } else if request == .loginStatus {
      login = .unavailable
    } else {
      let alert = NSAlert()
      alert.messageText = NSLocalizedString("Could not change the menu bar settings.", comment: "")
      alert.runModal()
    }
    login.display(in: launch)
    launch.isEnabled = login != .unavailable
    keep.isEnabled = true
  }
}
