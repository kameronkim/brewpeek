import Cocoa

/// Lives with one running update. Only the reopen preference survives completion.
final class UpdateQuit {
  struct Prompt {
    let token = UUID().uuidString
    let apps: Set<NSRunningApplication>
  }

  /// A new prompt invalidates approval, but retries retain successful quit requests.
  final class Preparation {
    private(set) var prompt: Prompt?
    private(set) var requests: [NSRunningApplication: QuitCaskApp] = [:]

    func reset() {
      prompt = nil
      requests.removeAll()
    }

    func clearPrompt() { prompt = nil }

    func offer(_ apps: Set<NSRunningApplication>) -> Prompt {
      let next = Prompt(apps: apps)
      prompt = next
      return next
    }

    func take(_ token: String?) -> Prompt? {
      guard let prompt, prompt.token == token else { return nil }
      self.prompt = nil
      return prompt
    }

    func record(_ app: NSRunningApplication, target: QuitCaskApp) {
      requests[app] = target
    }

    func closedApps(for packages: [UpgradePackage]) -> Set<QuitCaskApp> {
      let ids = Set(packages.map(\.id))
      return Set(requests.compactMap { app, target in
        app.isTerminated && ids.contains(target.packageID) ? target : nil
      })
    }
  }

  static let preferenceKey = "reopenUpdatedAppsBeforeQuitting"
  let closedApps: Set<QuitCaskApp>
  fileprivate(set) var reopenBeforeQuit: Bool?
  fileprivate(set) var isReopening = false

  init(closedApps: Set<QuitCaskApp>) {
    self.closedApps = closedApps
  }

  func prompt(requestID: String, preferences: UserDefaults) -> Record {
    [
      "kind": "offerUpdateQuit", "requestID": requestID,
      "apps": closedApps.map { URL(fileURLWithPath: $0.path).deletingPathExtension().lastPathComponent }.sorted(),
      "reopen": preferences.object(forKey: Self.preferenceKey) as? Bool ?? true,
    ]
  }

  static func canQuit(after result: Record) -> Bool {
    guard result["kind"] as? String == "result", result["verified"] as? Bool == true,
      result["exitCode"] as? Int32 == 0, (result["commandWarning"] as? String ?? "").isEmpty,
      result["refreshError"] == nil, result["snapshot"] is Record,
      let packages = result["packages"] as? [Record], !packages.isEmpty else { return false }
    return packages.allSatisfy {
      let outcome = $0["outcome"] as? String
      return outcome == "updated" || outcome == "installed"
    }
  }
}

extension PackageOperationCoordinator {
  func setUpdateQuit(action: String, request: Record, preferences: UserDefaults) {
    guard let id = request["requestID"] as? String, id == requestID, let update = updateQuit else { return }
    if action == "cancelScheduledQuit" {
      update.reopenBeforeQuit = nil
    } else {
      guard !hasQueuedUpdates, !update.isReopening, let reopen = request["reopen"] as? Bool else { return }
      update.reopenBeforeQuit = !update.closedApps.isEmpty && reopen
      if !update.closedApps.isEmpty { preferences.set(reopen, forKey: UpdateQuit.preferenceKey) }
    }
    sendUpdate(["kind": "quitScheduled", "requestID": id, "scheduled": updateQuit?.reopenBeforeQuit != nil])
  }

  func finishUpdate(
    _ result: Record, requestID id: String,
    open: (Record, @escaping (String?) -> Void) -> Void,
    complete: @escaping (_ result: Record, _ shouldQuit: Bool) -> Void
  ) {
    guard requestID == id, updateQuit?.isReopening != true else { return }
    guard let update = updateQuit, let reopen = update.reopenBeforeQuit,
      UpdateQuit.canQuit(after: result) else {
      complete(result, false)
      return
    }
    guard reopen else {
      complete(result, true)
      return
    }

    // The updater emits one native token per verified app. An absent target must keep BrewPeek open.
    let targets = result["reopenApps"] as? [String: Record] ?? [:]
    var messages = targets.count == update.closedApps.count ? [] : ["Some updated apps could not be located."]
    var remaining = Set(targets.keys)
    var retryTargets = targets
    update.isReopening = true

    func finishReopening() {
      var completed = result
      completed["reopenApps"] = retryTargets
      if !messages.isEmpty { completed["reopenWarning"] = messages.sorted().joined(separator: " ") }
      complete(completed, messages.isEmpty && updateQuit?.reopenBeforeQuit == true)
    }

    guard !targets.isEmpty else { finishReopening(); return }
    sendUpdate(["kind": "reopeningForQuit", "requestID": id])
    for (token, target) in targets {
      open(target) { error in
        guard self.requestID == id, self.updateQuit === update, remaining.remove(token) != nil else { return }
        if let error {
          let name = target["name"] as? String ?? "App"
          messages.append("\(name) could not be reopened. \(error)")
        } else {
          retryTargets.removeValue(forKey: token)
        }
        if remaining.isEmpty { finishReopening() }
      }
    }
  }
}
