import Foundation

struct UpgradeCommandResult {
  private(set) var exitCode: Int32 = 0
  private(set) var log = UpdateLogBuffer()
  private(set) var statusByID: [String: Int32] = [:]
  private(set) var authenticationByID: [String: String] = [:]
  private var successfulActivity = Set<String>()
  private var failedActivity = Set<String>()
  func wasTouched(_ id: String) -> Bool { successfulActivity.contains(id) || failedActivity.contains(id) }

  func commandFailed(for id: String) -> Bool? {
    if let status = statusByID[id] { return status != 0 }
    let success = successfulActivity.contains(id), failure = failedActivity.contains(id)
    return success == failure ? nil : failure
  }

  private var unattributedMessages: [String] = []

  var warning: String {
    guard exitCode != 0 else { return "" }
    return (["Homebrew exited with an error (code \(exitCode)). Review activity for details."]
      + unattributedMessages).joined(separator: " ")
  }

  mutating func record(status: Int32, output: String, targets: [UpgradePackage], activity: Set<String> = []) {
    if !log.isEmpty { log.append("\n") }
    log.append(output)
    for package in targets { statusByID[package.id] = status }
    if status == 0 { successfulActivity.formUnion(activity); return }
    failedActivity.formUnion(activity)
    exitCode = status
    let lines = output.split(whereSeparator: \.isNewline)
    let message: String
    if lines.contains(Substring(BrewProcess.authenticationCancelledLine)) {
      message = "Authentication cancelled. Retry when ready."
    } else if lines.contains(where: {
      $0 == "sudo: a password is required" || $0 == "sudo: no password was provided"
        || $0 == "sudo: 3 incorrect password attempts"
    }) {
      message = "Administrator authentication did not complete. Review activity and retry."
    } else { return }
    if targets.count == 1 {
      authenticationByID[targets[0].id] = message
    } else if !unattributedMessages.contains(message) {
      unattributedMessages.append(message)
    }
  }
}

extension Upgrade {
  /// Removing old kegs changes the aggregate receipt, but does not install anything new.
  private static func onlyRemovedVersions(
    before: UpgradePackage, after: UpgradePackage
  ) -> Bool {
    guard before.type == "formula", after.type == "formula",
      before.current.count > after.current.count, !after.current.isEmpty
    else { return false }
    guard let oldReceipts = before.installationReceipts,
      let newReceipts = after.installationReceipts,
      oldReceipts.count == before.current.count, newReceipts.count == after.current.count
    else { return false }
    return Set(newReceipts).isSubset(of: Set(oldReceipts))
  }

  /// Several racks can contain the same version. A new receipt must be newer
  /// than every valid receipt for that version, regardless of listing order.
  private static func freshFormulaReceipts(
    planned: UpgradePackage? = nil, before: UpgradePackage?, after: UpgradePackage
  ) -> [InstallationReceipt] {
    var latest: [String: Int] = [:]
    // A rack may disappear from one listing. Neither snapshot alone is sufficient.
    let baseline = (planned?.installationReceipts ?? []) + (before?.installationReceipts ?? [])
    for receipt in baseline {
      guard let time = Int(receipt.installedAt), time > 0 else { continue }
      latest[receipt.version] = max(latest[receipt.version, default: 0], time)
    }
    return (after.installationReceipts ?? []).filter { receipt in
      guard let time = Int(receipt.installedAt), time > 0 else { return false }
      return time > latest[receipt.version, default: 0]
    }
  }

  /// Unplanned dependencies use the same evidence as planned upgrades. Prefer
  /// a newly installed version over a reinstall of an existing one.
  private static func detectedVersion(before: UpgradePackage?, after: UpgradePackage) -> String {
    if after.type == "formula" {
      let fresh = freshFormulaReceipts(before: before, after: after)
      if let added = fresh.last(where: { before?.current.contains($0.version) != true }) {
        return added.version
      }
      if let changed = fresh.last { return changed.version }
    }
    return after.current.last ?? ""
  }

  private static func headBuild(_ version: String) -> (commit: Substring?, revision: Int)? {
    guard isHeadVersion(version) else { return nil }
    let parts = version.split(separator: "_", maxSplits: 1)
    guard let revision = Int(parts.count == 2 ? parts[1] : "0") else { return nil }
    return (parts[0] == "HEAD" ? nil : parts[0].dropFirst("HEAD-".count), revision)
  }

  /// Before fetching HEAD, Homebrew can print the installed commit with the target revision.
  /// Without an opt link the preview omits the source. An explicit source always takes priority.
  private static func pendingHeadRevision(_ planned: UpgradePackage, before: UpgradePackage?) -> Int? {
    guard let preview = planned.headPreview else { return nil }
    // Homebrew displays "latest HEAD" only when the revision is unchanged.
    if preview.to == "latest HEAD" {
      guard let from = preview.from, before?.current.contains(from) == true else { return nil }
      return headBuild(from)?.revision
    }
    guard let target = headBuild(preview.to) else { return nil }
    // A compact HEAD or HEAD_N can acquire a commit when fetched.
    if target.commit == nil { return target.revision }
    guard let before else { return nil }
    let sources = preview.from.map { [$0] } ?? planned.current
    for source in sources where before.current.contains(source) {
      guard let from = headBuild(source), from.commit == target.commit else { continue }
      if preview.from == nil || from.revision != target.revision { return target.revision }
    }
    return nil
  }

  /// A stable keg can change alongside an untouched HEAD keg of the same Formula.
  private static func installedTarget(
    _ expected: String, planned: UpgradePackage, before: UpgradePackage?, after: UpgradePackage
  ) -> Bool {
    guard planned.type == "formula" else {
      return after.current.contains(expected) && !planned.hasSameInstallation(as: after)
        && before?.hasSameInstallation(as: after) != true
    }
    let pendingRevision = pendingHeadRevision(planned, before: before ?? planned)
    return freshFormulaReceipts(planned: planned, before: before, after: after).contains { receipt in
      if expected != "latest HEAD", receipt.version == expected { return true }
      guard let pendingRevision, let build = headBuild(receipt.version) else { return false }
      return build.revision == pendingRevision && (expected == "latest HEAD" || build.commit != nil)
    }
  }

  func verifiedResult(
    plan: UpgradePlan, before: [UpgradePackage], reportedItems: [UpgradePackage],
    command: UpgradeCommandResult, quitApps: Set<QuitCaskApp>
  ) -> Record {
    let baseline = before.retainingIDs(of: reportedItems)
    let beforeByID = Dictionary(uniqueKeysWithValues: baseline.map { ($0.id, $0) })
    var items = reportedItems
    let after: [UpgradePackage]
    do { after = try homebrew.installed().retainingIDs(of: reportedItems + baseline) } catch {
      var details = UpdateLogBuffer()
      details.append(command.log.text)
      details.append("\n" + error.localizedDescription)
      return [
        "kind": "result",
        "packages": items.map { p -> Record in
          var r = p.record
          r["outcome"] = "attention"
          r["message"] = "Could not verify installed version"
          r["actualVersion"] = "Unknown"
          return r
        }, "details": details.text, "verified": false, "exitCode": command.exitCode,
        "commandWarning": command.warning,
      ]
    }
    let afterByID = Dictionary(uniqueKeysWithValues: after.map { ($0.id, $0) })
    items = items.map { p in
      guard p.next.isEmpty, let actual = afterByID[p.id] else { return p }
      return UpgradePackage(
        name: actual.name, fullName: actual.fullName, type: actual.type, current: p.current,
        next: Self.detectedVersion(before: beforeByID[p.id], after: actual),
        receipt: p.receipt, apps: actual.apps, reason: p.reason,
        dependencies: actual.dependencies, relationship: p.relationship,
        installationReceipts: p.installationReceipts)
    }
    let cleanupOnlyIDs = Set(after.compactMap { actual -> String? in
      guard let old = beforeByID[actual.id],
        Self.onlyRemovedVersions(before: old, after: actual)
      else { return nil }
      return actual.id
    })
    // Keep planned targets visible for verification, but omit incidental cleanup from results.
    let plannedIDs = Set(plan.packages.map(\.id))
    items.removeAll { cleanupOnlyIDs.contains($0.id) && !plannedIDs.contains($0.id) }
    var identities = Set<String>()
    items = items.filter { identities.insert($0.id).inserted }
    for p in after where !identities.contains(p.id) {
      let old = beforeByID[p.id]
      if cleanupOnlyIDs.contains(p.id) { continue }
      if old == nil || !old!.hasSameInstallation(as: p) {
        items.append(
          UpgradePackage(
            name: p.name, fullName: p.fullName, type: p.type, current: old?.current ?? [],
            next: Self.detectedVersion(before: old, after: p), receipt: old?.receipt ?? "", apps: p.apps,
            reason: "Detected during execution", dependencies: p.dependencies,
            installationReceipts: old?.installationReceipts))
      }
    }
    items = Self.explainRelationships(items)
    let records: [Record] = items.map { p in
      var r = p.record
      let actual = afterByID[p.id]
      let expected = p.next
      r["availableVersion"] = expected
      let verified = !cleanupOnlyIDs.contains(p.id) && actual.map {
        Self.installedTarget(expected, planned: p, before: beforeByID[p.id], after: $0)
      } == true
      let commandFailed = command.commandFailed(for: p.id)
      let unstarted = commandFailed == nil && plan.selected.contains { $0.id == p.id } && command.exitCode != 0
      let outcome: String
      let message: String
      if verified {
        outcome = p.current.isEmpty ? "installed" : "updated"
        message = p.current.isEmpty ? "Installed" : "Updated"
      } else if commandFailed == false || (commandFailed == nil && !unstarted) {
        outcome = "attention"
        message = "Expected installed version could not be verified"
      } else if let authenticationMessage = command.authenticationByID[p.id] {
        outcome = "attention"
        message = authenticationMessage
      } else {
        outcome = command.wasTouched(p.id) ? "failed" : "skipped"
        message =
          command.wasTouched(p.id)
          ? "Update failed. Review activity."
          : "Not updated. Homebrew did not complete this package."
      }
      r["outcome"] = outcome
      r["message"] = message
      r["actualVersion"] = actual?.current.joined(separator: ", ") ?? "Not installed"
      return r
    }
    var completed: Record = [
      "kind": "result", "packages": records, "details": command.log.text, "verified": true,
      "exitCode": command.exitCode, "commandWarning": command.warning,
    ]
    if !quitApps.isEmpty {
      let updated = records.compactMap { $0["outcome"] as? String == "updated" ? $0["id"] as? String : nil }
      let targets = QuitCaskApp.targets(for: quitApps, updatedIDs: Set(updated), installed: afterByID)
      if !targets.isEmpty { completed["reopenApps"] = targets }
    }
    return completed
  }
}
