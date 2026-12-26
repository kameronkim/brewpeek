import Foundation

/// Session-only selections. A queued ID never authorizes a Homebrew operation.
struct UpdateQueue {
  private(set) var pending: [String] = []
  private(set) var needsRefresh = false
  private(set) var revision = 0
  private var available = Set<String>()
  private var running = Set<String>()

  var record: Record {
    ["revision": revision, "keys": pending, "needsRefresh": needsRefresh]
  }

  mutating func observe(_ snapshot: Record?) {
    revision += 1
    guard let snapshot, (snapshot["updateCheck"] as? Record)?["status"] as? String == "succeeded",
      let formulae = snapshot["formulae"] as? [Record], let casks = snapshot["casks"] as? [Record]
    else {
      available.removeAll()
      needsRefresh = true
      return
    }
    available = Set((formulae + casks).compactMap { item in
      guard let version = item["availableVersion"] as? String, !version.isEmpty else { return nil }
      return item["id"] as? String
    })
    pending.removeAll { !available.contains($0) }
    needsRefresh = false
  }

  mutating func started(_ packages: [Record]) {
    running = Set(packages.compactMap { $0["id"] as? String })
    pending.removeAll { running.contains($0) }
    revision += 1
  }

  mutating func finished(snapshot: Record?) {
    running.removeAll()
    observe(snapshot)
  }

  mutating func enqueue(_ id: String) {
    guard !running.isEmpty || !pending.isEmpty,
      available.contains(id), !running.contains(id), !pending.contains(id) else { return }
    pending.append(id)
    revision += 1
  }

  mutating func remove(_ id: String) {
    guard let index = pending.firstIndex(of: id) else { return }
    pending.remove(at: index)
    revision += 1
  }

  mutating func discardPending() {
    pending.removeAll()
    revision += 1
  }

  func allows(_ action: String, keys: [String]?) -> Bool {
    pending.isEmpty || (!needsRefresh && action == "prepare" && keys == pending)
  }
}

extension DesktopApp {
  func changeQueue(_ request: Record, adding: Bool) {
    guard let key = request["key"] as? String, !key.isEmpty else { return }
    let owner = request["owner"] as? String
    let updating = operation.phase == .running && operation.requestID == owner &&
      operation.updateQuit?.isReopening == false
    let reviewing = owner == nil && !operation.hasRequest && !updateQueue.pending.isEmpty
    if adding {
      let mayAdd = updating && operation.updateQuit?.reopenBeforeQuit == nil
        || reviewing && !busy && inventoryRefreshState == "idle"
      if mayAdd { updateQueue.enqueue(key) }
    } else if updating || reviewing {
      updateQueue.remove(key)
    }
    sendUpdate(["kind": "queueChanged", "queue": updateQueue.record])
  }
}
