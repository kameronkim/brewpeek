import Foundation

struct PackageRemovalPlan {
  let token = UUID().uuidString
  let package: UpgradePackage
  var dependencies: [UpgradePackage] = []
  var packages: [UpgradePackage] { [package] + dependencies }
  var uninstallArguments: [String] {
    package.type == "cask"
      ? ["uninstall", "--cask", package.argument]
      : PackageRemoval.formulaUninstallArguments([package])
  }
  var fingerprint: [String] {
    packages.map { [$0.id, $0.current.joined(separator: ","), $0.receipt] + $0.apps.sorted() }
      .map { $0.joined(separator: "|") }.sorted()
  }
  var record: Record {
    [
      "operation": "uninstall", "token": token, "selectedCount": 1,
      "packages": packages.map { p -> Record in
        var item = p.record
        item["action"] = "uninstall"
        item["availableVersion"] = "Not installed"
        item["installedVersions"] = p.current
        return item
      },
    ]
  }
}

/// Homebrew decides eligibility; only Formula dependencies of the selected package are in scope.
struct PackageRemoval {
  let engine: HomebrewPackages
  init(brew: String) { engine = HomebrewPackages(brew: brew) }

  func eligibleDependencies(
    package: UpgradePackage, scope: [String]? = nil,
    control: UpgradePreparation? = nil
  ) throws -> [String] {
    var payload: Record = ["type": package.type, "name": package.fullName]
    if let scope { payload["scope"] = scope }
    let encoded = try JSONSerialization.data(withJSONObject: payload).base64EncodedString()
    let script = Self.dependencyScript.replacingOccurrences(
      of: "PAYLOAD", with: "\"" + encoded + "\"")
    let text = try engine.process.inspectMetadata(script, control: control ?? UpgradePreparation())
    guard let data = try JSONSerialization.jsonObject(with: Data(text.utf8)) as? Record else {
      throw InventoryError(message: "Homebrew could not verify removable dependencies.")
    }
    guard let blocked = data["blocked"] as? [String] else {
      throw InventoryError(message: "Homebrew could not verify package dependents.")
    }
    if !blocked.isEmpty {
      throw InventoryError(
        message: "This Formula cannot be uninstalled while it is pinned or required by: "
          + blocked.joined(separator: ", "))
    }
    guard let names = data["dependencies"] as? [String], names.allSatisfy(HomebrewPackageName.isValid),
      Set(names.map(HomebrewPackageName.formula)).count == names.count
    else {
      throw InventoryError(message: "Homebrew could not verify removable dependencies.")
    }
    return names
  }

  // Casks without dependencies normally skip the Ruby projection. If any keg has
  // incompatible data, let Homebrew identify the active keg rather than guessing from JSON order.
  private static func needsReceiptCheck(_ info: InstalledPackageInfo) -> Bool {
    info.formulae.contains { formula in
      formula.receipts.contains { receipt in
        guard let value = receipt["runtime_dependencies"], !(value is NSNull) else { return false }
        guard let dependencies = value as? [Record] else { return true }
        return dependencies.contains { dependency in
          guard let name = dependency["full_name"], !(name is NSNull) else { return false }
          return !(name is String)
        }
      }
    }
  }

  func prepare(key: String, control: UpgradePreparation = UpgradePreparation()) throws
    -> PackageRemovalPlan
  {
    guard let identity = HomebrewPackageName(id: key) else {
      throw InventoryError(message: "Select an installed package to uninstall.")
    }
    let info = try engine.installedMetadata(control: control)
    let installed = try engine.resolvedPackages(info, control: control).retainingIDs(of: [identity])
    guard
      var package = installed.first(where: {
        $0.id == key && !$0.current.isEmpty
      })
    else {
      throw InventoryError(message: "This package is no longer installed. Refresh and try again.")
    }
    if package.type == "formula" {
      let receipts = info.formulae.first { $0.identity == identity }?.receipts ?? []
      guard receipts.contains(where: { $0["installed_on_request"] as? Bool == true }) else {
        throw InventoryError(
          message:
            "This Formula was installed as a dependency. Remove it together with the package that requires it."
        )
      }
    }
    package.reason = "Selected"
    let names =
      package.type == "cask" && package.dependencies.isEmpty && !Self.needsReceiptCheck(info)
      ? [] : try eligibleDependencies(package: package, control: control)
    let dependencies = try names.map { name -> UpgradePackage in
      guard
        var p = installed.first(where: {
          $0.identity == .formula(name) && !$0.current.isEmpty
        })
      else {
        throw InventoryError(message: "Dependency information changed. Refresh and try again.")
      }
      p.reason = "Unused dependency"
      p.relationship = "No longer needed after removing " + package.name
      return p
    }
    return PackageRemovalPlan(package: package, dependencies: dependencies)
  }

  /// Use the same receipt-matched scope after uninstall and when resuming a saved cleanup.
  func reviewDependencies(
    of root: UpgradePackage, confirmed: [UpgradePackage], installed: [UpgradePackage],
    control: UpgradePreparation? = nil
  ) throws -> (targets: [UpgradePackage], kept: [Record]) {
    let byID = Dictionary(uniqueKeysWithValues: installed.retainingIDs(of: confirmed).map { ($0.id, $0) })
    let present = confirmed.compactMap { saved -> (package: UpgradePackage, unchanged: Bool)? in
      guard let actual = byID[saved.id] else { return nil }
      return (actual, actual.current == saved.current && actual.receipt == saved.receipt)
    }
    // Changed packages stay installed and may still need other candidates.
    let scope = present.filter { $0.unchanged }.map { $0.package.fullName }
    let eligible: Set<HomebrewPackageName> = scope.isEmpty ? [] : Set(
      try eligibleDependencies(package: root, scope: scope, control: control).map(HomebrewPackageName.formula))
    var targets: [UpgradePackage] = []
    var kept: [Record] = []
    for (actual, unchanged) in present {
      if unchanged && eligible.contains(actual.identity) {
        var package = actual
        package.reason = "Unused dependency"
        package.relationship = "No longer needed after removing " + root.name
        targets.append(package)
      } else {
        var row = actual.record
        row["status"] = "Kept"
        row["outcome"] = "kept"
        row["message"] = unchanged
          ? "Still required, directly installed, pinned, or excluded by Homebrew."
          : "Installation changed since the original confirmation."
        row["actualVersion"] = actual.current.joined(separator: ", ")
        kept.append(row)
      }
    }
    return (targets, kept)
  }

  static func formulaUninstallArguments(_ packages: [UpgradePackage]) -> [String] {
    ["uninstall", "--formula"]
      + (packages.contains { $0.current.count > 1 } ? ["--force"] : [])
      + packages.map(\.argument)
  }

  func runUninstall(
    _ arguments: [String], log: inout UpdateLogBuffer, event: @escaping (Record) -> Void
  ) throws -> Int32 {
    var activity = PackageActivityBuffer()
    let result = try engine.command(arguments, environmentOverrides: ["HOMEBREW_NO_AUTOREMOVE": "1"]) { line in
      if let batch = activity.append(line + "\n") {
        event(["kind": "activity", "line": batch])
      }
    }
    if let batch = activity.flush() { event(["kind": "activity", "line": batch]) }
    log.append(result.1)
    return result.0
  }

  func execute(_ plan: PackageRemovalPlan, event: @escaping (Record) -> Void) throws -> Record {
    var details = UpdateLogBuffer()
    var states = Dictionary(
      uniqueKeysWithValues: plan.packages.map { ($0.id, "Waiting for Homebrew") })
    func progress(_ processed: Int) {
      event([
        "kind": "progress", "packages": plan.record["packages"]!, "states": states,
        "processed": processed,
      ])
    }
    let package = plan.package
    states[package.id] = "Uninstalling…"
    progress(0)
    let packageExit = try runUninstall(plan.uninstallArguments, log: &details, event: event)
    var dependencyExit: Int32 = 0
    var kept = Set<String>()
    var attempted = Set<String>()
    // Never remove dependencies unless the selected package is confirmed absent and its command succeeded.
    do {
      let remaining = try engine.installed().retainingIDs(of: plan.packages)
      if packageExit == 0 && !remaining.contains(where: { $0.id == package.id })
        && !plan.dependencies.isEmpty
      {
        states[package.id] = "Uninstalled"
        let review = try reviewDependencies(
          of: package, confirmed: plan.dependencies, installed: remaining)
        let targets = review.targets
        attempted = Set(targets.map(\.id))
        kept = Set(review.kept.compactMap { $0["id"] as? String })
        for p in plan.dependencies {
          if attempted.contains(p.id) { states[p.id] = "Removing unused dependency…" }
          else if kept.contains(p.id) { states[p.id] = "Kept — no longer eligible for removal" }
          else { states[p.id] = "Uninstalled" }
        }
        progress(1)
        if !targets.isEmpty {
          dependencyExit = try runUninstall(
            Self.formulaUninstallArguments(targets), log: &details, event: event)
        }
      }
    } catch {
      dependencyExit = 1
      details.append("\nDependency removal stopped: " + error.localizedDescription)
    }
    event(["kind": "verifying"])
    var verified = false
    var records: [Record] = []
    do {
      let remaining = try engine.installed().retainingIDs(of: plan.packages)
      verified = true
      records = plan.packages.map { p in
        var item = p.record
        item["action"] = "uninstall"
        let actual = remaining.first { $0.id == p.id }
        item["actualVersion"] = actual?.current.joined(separator: ", ") ?? "Not installed"
        let exit = p.id == package.id ? packageExit : dependencyExit
        if actual == nil {
          item["outcome"] = exit == 0 ? "uninstalled" : "attention"
          item["message"] =
            exit == 0 ? "Uninstalled" : "Removed, but Homebrew reported an error. Review activity."
        } else if kept.contains(p.id) {
          item["outcome"] = "kept"
          item["message"] = "Kept because it is no longer eligible for removal."
        } else {
          item["outcome"] = "attention"
          item["message"] =
            p.id != package.id && !attempted.contains(p.id)
            ? "Dependency removal did not start. Review activity."
            : "Still registered as installed. Review activity and retry."
          if exit != 0 { item["outcome"] = "failed" }
        }
        return item
      }
    } catch {
      details.append("\n" + error.localizedDescription)
      records = plan.packages.map { p in
        var item = p.record
        item["action"] = "uninstall"
        item["outcome"] = "attention"
        item["message"] = "Could not verify removal. Refresh before retrying."
        item["actualVersion"] = "Unknown"
        return item
      }
    }
    return [
      "kind": "result", "operation": "uninstall", "packages": records,
      "details": details.text, "verified": verified,
      "exitCode": packageExit != 0 ? packageExit : dependencyExit,
    ]
  }
}
