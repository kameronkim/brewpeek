import Foundation
import MenuBarKit

/// Owns the foreground worker requested by the menu helper. Only its owner may finish it.
@MainActor
final class MenuCheckCoordinator {
  enum Outcome {
    case reload
    case unchanged(PackageCheckTime?)
    case needsInventory
    case deferred
  }

  private let output: URL
  let menu: MenuBar
  private var worker: Inventory?
  private(set) var needsInventory = false
  var isChecking: Bool { worker != nil }

  init(output: URL) {
    self.output = output
    menu = MenuBar(directory: output.deletingLastPathComponent())
  }

  func inventoryStarted() { needsInventory = false }

  func cancelIfDisabled() {
    guard !menu.enabled, let worker, !worker.isCancelled else { return }
    worker.cancel(waitForExit: false)
  }

  func stop() {
    guard let worker else { return }
    self.worker = nil
    worker.cancel()
    menu.notify()
  }

  func request(available: Bool, windowIsActive: @escaping @MainActor () -> Bool,
    started: () -> Void, completed: @escaping (Outcome) -> Void) {
    guard menu.consumeRequest() else { return }
    guard available, !isChecking else { menu.notify(); return }
    guard let brew = try? Inventory.locateBrew() else { menu.markFailed(); return }
    let inventory = Inventory(brew: brew)
    guard begin(inventory) else { return }
    started()
    let work = DispatchWorkItem { [menu, output] in
      let outcome: Outcome
      do {
        let result = try inventory.checkForMenu(at: output, windowIsActive: {
          DispatchQueue.main.sync { windowIsActive() }
        })
        if let result {
          if result.failedAt != nil { outcome = .deferred }
          else { outcome = result.snapshotID == nil ? .needsInventory : .reload }
        } else {
          outcome = .unchanged(menu.read().displayTime)
        }
      } catch {
        if !(error is HomebrewOperationLock.Failure), !inventory.isCancelled { menu.markFailed() }
        outcome = .deferred
      }
      DispatchQueue.main.async {
        if self.finish(inventory, outcome: outcome) { completed(outcome) }
      }
    }
    DispatchQueue.global(qos: .utility).async(execute: work)
  }

  func begin(_ inventory: Inventory) -> Bool {
    guard worker == nil else { return false }
    worker = inventory
    return true
  }

  func finish(_ inventory: Inventory, outcome: Outcome) -> Bool {
    guard worker === inventory else { return false }
    worker = nil
    switch outcome {
    case .needsInventory: needsInventory = true
    case .reload: needsInventory = false
    case .deferred, .unchanged: break
    }
    menu.notify()
    return true
  }
}
