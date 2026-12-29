import Foundation
import MenuBarKit

/// Main-queue owner of the collection worker and the current display request.
/// A page reload invalidates display callbacks without cancelling the collection.
final class InventoryRefreshCoordinator {
  enum State: String { case idle, refreshing, failed }

  private(set) var state: State = .idle
  private(set) var loadID: UUID?
  private var worker: Inventory?

  typealias Completion = (Result<Record, Error>) -> Void
  private var refreshID: UUID?

  func refresh(output: URL, security: SecurityScanCoordinator, reusingRecent: Bool = false, onStart: () -> Void,
    completion: @escaping Completion) {
    refresh(collect: { finish in
      security.pause()
      onStart()
      guard self.state == .refreshing else { return }
      let inventory = Inventory(brew: try Inventory.locateBrew())
      self.worker = inventory
      DispatchQueue.global(qos: .userInitiated).async {
        let result = Result {
          security.waitForCommands()
          return try inventory.generate(output: output, reusingRecent: reusingRecent)
        }
        DispatchQueue.main.async { finish(result) }
      }
    }, completion: completion)
  }

  // Lookup failures and asynchronous completion must release the same owner.
  func refresh(collect: (@escaping Completion) throws -> Void, completion: @escaping Completion) {
    guard state != .refreshing else { return }
    invalidateLoad()
    let id = UUID()
    refreshID = id
    state = .refreshing
    let finish: Completion = { [weak self] result in
      guard let self, self.refreshID == id else { return }
      self.refreshID = nil
      self.worker = nil
      switch result {
      case .success: self.state = .idle
      case .failure: self.state = .failed
      }
      completion(result)
    }
    do {
      try collect(finish)
    } catch {
      finish(.failure(error))
    }
  }

  func invalidateLoad() {
    loadID = nil
  }

  func cancel() {
    invalidateLoad()
    refreshID = nil
    worker?.cancel()
    worker = nil
    state = .idle
  }

  func beginLoad() -> UUID {
    let id = UUID()
    loadID = id
    return id
  }

  func load(output: URL, completion: @escaping (UUID, Result<Record?, Error>) -> Void) {
    let id = beginLoad()
    DispatchQueue.global(qos: .userInitiated).async { [weak self] in
      let result = Result<Record?, Error> {
        guard FileManager.default.fileExists(atPath: output.path) else { return nil }
        let menu = MenuBar(directory: output.deletingLastPathComponent())
        return InventorySnapshot.display(try InventoryStore.load(output), checkTime: menu.read().displayTime)
      }
      DispatchQueue.main.async { [weak self] in
        guard self?.loadID == id else { return }
        completion(id, result)
      }
    }
  }
}
