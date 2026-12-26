import AppKit
import MenuBarKit

enum MenuWorker {
  static func run() -> Int32 {
    guard let bundle = MenuBundle(app: Bundle.main.bundleURL),
      let command = MenuCommand.request(in: bundle), MenuBar().enabled else { return 1 }
    switch command {
    case .check: return check(bundle)
    }
  }

  private static func check(_ bundle: MenuBundle) -> Int32 {
    let menu = MenuBar()
    do {
      let inventory = Inventory(brew: try Inventory.locateBrew())
      signal(SIGTERM, SIG_IGN)
      let stop = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .global())
      stop.setEventHandler { inventory.cancel() }
      stop.resume()
      defer { stop.cancel() }
      let result = try inventory.checkForMenu(at: menu.directory.appendingPathComponent("inventory.json")) {
        bundle.runningApp == nil
      }
      return result == nil ? MenuCommand.deferred : 0
    } catch is HomebrewOperationLock.Failure {
      return MenuCommand.deferred
    } catch {
      menu.markFailed()
      return 1
    }
  }
}
