import Foundation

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

  func verifiedResult(
    plan: UpgradePlan, before: [UpgradePackage], reportedItems: [UpgradePackage],
    touched: Set<String>, command result: (Int32, String), quitApps: Set<QuitCaskApp>
  ) -> Record {
    let beforeByID = Dictionary(uniqueKeysWithValues: before.map { ($0.id, $0) })
    var items = reportedItems
    let commandWarning = result.0 == 0 ? ""
      : "Homebrew exited with an error (code \(result.0)). Review activity for details."
    let after: [UpgradePackage]
    do { after = try homebrew.installed() } catch {
      var details = UpdateLogBuffer()
      details.append(result.1)
      details.append("\n" + error.localizedDescription)
      return [
        "kind": "result",
        "packages": items.map { p -> Record in
          var r = p.record
          r["outcome"] = "attention"
          r["message"] = "Could not verify installed version"
          r["actualVersion"] = "Unknown"
          return r
        }, "details": details.text, "verified": false, "exitCode": result.0,
        "commandWarning": commandWarning,
      ]
    }
    let afterByID = Dictionary(uniqueKeysWithValues: after.map { ($0.id, $0) })
    items = items.map { p in
      guard p.next.isEmpty, let actual = afterByID[p.id] else { return p }
      return UpgradePackage(
        name: actual.name, fullName: actual.fullName, type: actual.type, current: p.current,
        next: actual.current.last ?? "", receipt: p.receipt, apps: actual.apps, reason: p.reason,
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
            next: p.current.last ?? p.next, receipt: old?.receipt ?? "", apps: p.apps,
            reason: "Detected during execution", dependencies: p.dependencies,
            installationReceipts: old?.installationReceipts))
      }
    }
    items = Self.explainRelationships(items)
    let authenticationMessage: String?
    if result.0 == 0 {
      authenticationMessage = nil
    } else {
      let lines = result.1.split(whereSeparator: \.isNewline)
      if lines.contains(Substring(BrewProcess.authenticationCancelledLine)) {
        authenticationMessage = "Authentication cancelled. Retry when ready."
      } else if lines.contains(where: {
        $0 == "sudo: a password is required" || $0 == "sudo: no password was provided"
          || $0 == "sudo: 3 incorrect password attempts"
      }) {
        authenticationMessage = "Administrator authentication did not complete. Review activity and retry."
      } else {
        authenticationMessage = nil
      }
    }
    let records: [Record] = items.map { p in
      var r = p.record
      let actual = afterByID[p.id]
      let expected = p.next.isEmpty ? actual?.current.last ?? "" : p.next
      r["availableVersion"] = expected
      let verified =
        !cleanupOnlyIDs.contains(p.id) && actual?.current.contains(expected) == true
        && !p.hasSameInstallation(as: actual!)
      let outcome: String
      let message: String
      if verified {
        outcome = p.current.isEmpty ? "installed" : "updated"
        message = p.current.isEmpty ? "Installed" : "Updated"
      } else if result.0 == 0 {
        outcome = "attention"
        message = "Expected installed version could not be verified"
      } else if let authenticationMessage {
        outcome = "attention"
        message = authenticationMessage
      } else {
        outcome = touched.contains(p.id) ? "failed" : "skipped"
        message =
          touched.contains(p.id)
          ? "Update failed. Review activity."
          : "Not updated. Homebrew did not complete this package."
      }
      r["outcome"] = outcome
      r["message"] = message
      r["actualVersion"] = actual?.current.joined(separator: ", ") ?? "Not installed"
      return r
    }
    var completed: Record = [
      "kind": "result", "packages": records, "details": result.1, "verified": true,
      "exitCode": result.0, "commandWarning": commandWarning,
    ]
    if !quitApps.isEmpty {
      let updated = records.compactMap { $0["outcome"] as? String == "updated" ? $0["id"] as? String : nil }
      let targets = QuitCaskApp.targets(for: quitApps, updatedIDs: Set(updated), installed: afterByID)
      if !targets.isEmpty { completed["reopenApps"] = targets }
    }
    return completed
  }
}
