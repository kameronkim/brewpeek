import AppKit
import MenuBarKit

enum MenuWorker {
  static func run() -> Int32 {
    guard let bundle = MenuBundle(app: Bundle.main.bundleURL),
      let command = MenuCommand.request(in: bundle), MenuBar().canLaunch else { return 1 }
    switch command {
    case .check: return check(bundle)
    case .loginStatus: return LoginItem.system(bundle).status().rawValue
    case .loginOn, .loginOff, .disableMenu:
      let login = LoginItem.system(bundle)
      do {
        if command == .disableMenu {
          try login.disableMenu(MenuBar())
          return 0
        }
        try login.set(command == .loginOn)
        if command == .loginOff { ensureMenuAfterUnregister(bundle) }
        return login.status().rawValue
      } catch {
        if command == .loginOff { MenuBar().clearLoginRecovery() }
        return 1
      }
    }
  }

  // Unregistering a login item can also terminate its running helper, asynchronously.
  private static func ensureMenuAfterUnregister(_ bundle: MenuBundle) {
    let deadline = Date().addingTimeInterval(1)
    while !bundle.runningHelpers.isEmpty && Date() < deadline {
      RunLoop.current.run(until: Date().addingTimeInterval(0.05))
    }
    let menu = MenuBar()
    guard menu.clearLoginRecovery(), menu.canLaunch, !bundle.hasRunningHelper else { return }
    var finished = false
    bundle.open(bundle.helper, activate: false) { _ in finished = true }
    let timeout = Date().addingTimeInterval(5)
    while !finished && Date() < timeout { RunLoop.current.run(until: Date().addingTimeInterval(0.05)) }
  }

  private static func check(_ bundle: MenuBundle) -> Int32 {
    let menu = MenuBar()
    let parent = getppid()
    guard parent > 1, let brew = try? Inventory.locateBrew() else { return 1 }
    let inventory = Inventory(brew: brew)
    // A login item can disappear without getting a chance to send the worker SIGTERM.
    signal(SIGTERM, SIG_IGN)
    let stop = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .global())
    let exit = DispatchSource.makeProcessSource(identifier: parent, eventMask: .exit, queue: .global())
    stop.setEventHandler { inventory.cancel() }
    exit.setEventHandler { inventory.cancel() }
    stop.resume()
    exit.resume()
    defer { stop.cancel(); exit.cancel() }
    do {
      let result = try inventory.checkForMenu(at: menu.directory.appendingPathComponent("inventory.json"), canStart: {
        getppid() == parent && menu.canLaunch && bundle.runningApp == nil
      })
      return result == nil ? MenuCommand.deferred : 0
    } catch is HomebrewOperationLock.Failure {
      return MenuCommand.deferred
    } catch {
      return inventory.isCancelled ? MenuCommand.deferred : 1
    }
  }
}
