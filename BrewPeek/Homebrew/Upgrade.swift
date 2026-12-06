import Foundation

struct InstallationReceipt: Hashable {
  let version: String
  let installedAt: String
}

struct UpgradePackage {
  let name: String
  let fullName: String
  let type: String
  let current: [String]
  let next: String
  let receipt: String
  let apps: [String]
  var reason: String
  var dependencies: [String] = []
  var relationship: String = ""
  var upgradePath: String? = nil
  var upgradeArgument: String { upgradePath ?? argument }
  // Native comparison data; the legacy receipt string remains compatible with saved removals.
  var installationReceipts: [InstallationReceipt]? = nil
  func hasSameInstallation(as other: UpgradePackage) -> Bool {
    if let receipts = installationReceipts, let otherReceipts = other.installationReceipts {
      return receipts.count == otherReceipts.count && Set(receipts) == Set(otherReceipts)
    }
    return current == other.current && receipt == other.receipt
  }
  var id: String { type + ":" + fullName }
  var argument: String {
    fullName.contains("/")
      ? fullName : "homebrew/" + (type == "cask" ? "cask/" : "core/") + fullName
  }
  var record: Record {
    [
      "id": id, "name": name, "type": type, "version": current.joined(separator: ", "),
      "availableVersion": next, "action": current.isEmpty ? "install" : "update", "reason": reason,
      "relationship": relationship,
    ]
  }
}
struct UpgradePlan {
  let token = UUID().uuidString
  let selected: [UpgradePackage]
  let packages: [UpgradePackage]
  let excluded: [String]
  var fingerprint: [String] {
    packages.map { $0.id + "|" + $0.current.joined(separator: ",") + "|" + $0.next }.sorted()
      + selected.map { $0.id + "|" + $0.upgradeArgument }.sorted()
  }
  var record: Record {
    [
      "token": token, "selectedCount": selected.count, "packages": packages.map(\.record),
      "excluded": excluded,
    ]
  }
}

/// All commands run off the main thread. Arguments come from Homebrew metadata, never shell text.
final class Upgrade {
  let homebrew: HomebrewPackages

  init(brew: String) { homebrew = HomebrewPackages(brew: brew) }

  /// Explain only known, direct edges between packages Homebrew already put in the plan.
  /// Keep origin (Selected / Detected during execution) separate from the display explanation.
  static func explainRelationships(_ packages: [UpgradePackage]) -> [UpgradePackage] {
    func id(_ package: UpgradePackage) -> String {
      HomebrewPackages.relationshipID(package.fullName, type: package.type)
    }
    func names(_ related: [UpgradePackage]) -> String {
      related.map { package in
        packages.contains { $0.fullName == package.fullName && $0.type != package.type }
          ? package.fullName + " (" + package.type + ")" : package.fullName
      }.sorted().joined(separator: ", ")
    }
    return packages.map { package in
      var package = package
      guard package.reason != "Selected" else { return package }
      let parents = packages.filter { $0.id != package.id && $0.dependencies.contains(id(package)) }
      let dependencies = packages.filter {
        $0.id != package.id && package.dependencies.contains(id($0))
      }
      let selectedParents = parents.filter { $0.reason == "Selected" }
      let selectedDependencies = dependencies.filter { $0.reason == "Selected" }
      if !selectedParents.isEmpty {
        package.relationship = "Required by " + names(selectedParents)
      } else if !selectedDependencies.isEmpty {
        package.relationship = "Uses " + names(selectedDependencies)
      } else if !parents.isEmpty {
        package.relationship = "Required by " + names(parents)
      } else if !dependencies.isEmpty {
        package.relationship = "Uses " + names(dependencies)
      }
      return package
    }
  }
  /// Read only recognized plan blocks, then resolve every name through Homebrew JSON.
  static func plannedNames(_ text: String) throws -> [String] {
    var names = Set<String>()
    var block = false
    var expected = 0
    var count = 0
    func validateBlock() throws {
      if block && count < expected {
        throw InventoryError(
          message: "Homebrew returned an incomplete update plan. Refresh and try again.\n" + text)
      }
    }
    for raw in text.components(separatedBy: .newlines) {
      let line = raw.trimmingCharacters(in: .whitespaces)
      if line.hasPrefix("==>") {
        try validateBlock()
        block =
          line.range(
            of:
              #"Would (upgrade|install|reinstall) \d+ (requested |outdated |dependent )*(package|formula|formulae|cask|dependen)"#,
            options: .regularExpression) != nil
        expected = block ? Int(line.split(separator: " ").dropFirst(3).first ?? "0") ?? 0 : 0
        count = 0
        if !block
          && line.range(
            of: #"^==> Would (upgrade|install|reinstall) "#, options: .regularExpression) != nil
        {
          throw InventoryError(
            message: "This Homebrew update plan format is not supported.\n" + text)
        }
        continue
      }
      if line.isEmpty {
        try validateBlock()
        block = false
        continue
      }
      guard block else { continue }
      if line.hasPrefix("Disable ") || line.hasPrefix("Hide ") { continue }
      if line.hasPrefix("Warning:") { continue }
      if line.hasPrefix("Error:") {
        throw InventoryError(message: "Homebrew reported an error in the update plan.\n" + text)
      }
      let parts = line.split(whereSeparator: \.isWhitespace).map(String.init)
      let candidates =
        parts.contains("->") || (parts.count > 1 && parts[1].first?.isNumber == true)
        ? Array(parts.prefix(1)) : parts
      for name in candidates {
        guard HomebrewPackageName.isValid(name) else {
          throw InventoryError(message: "Could not read Homebrew's update plan.\n" + text)
        }
        names.insert(name)
        count += 1
      }
    }
    try validateBlock()
    return names.sorted()
  }
  /// Bare names are usable only when they identify one package within this preview.
  static func previewMatch(
    _ name: String, in packages: [UpgradePackage], installed: [UpgradePackage] = []
  ) throws -> UpgradePackage? {
    func exact(_ p: UpgradePackage) -> Bool { p.fullName == name || p.argument == name }
    var matches = packages.filter(exact)
    if matches.isEmpty { matches = installed.filter(exact) }
    if matches.isEmpty { matches = packages.filter { $0.name == name } }
    guard matches.count <= 1 else {
      throw InventoryError(message: "Ambiguous package in Homebrew's update plan: " + name)
    }
    return matches.first
  }

  private func resolvePreview(
    _ names: [String], batch: [UpgradePackage], installed: [UpgradePackage], control: UpgradePreparation
  ) throws -> [UpgradePackage] {
    let targets = try names.map { try Self.previewMatch($0, in: batch, installed: installed) }
    // External taps can publish a Formula and a Cask at the same qualified name.
    var queries: [String: Set<String>] = [:]
    for (name, target) in zip(names, targets) {
      if let target, target.fullName.contains("/") {
        queries["--" + target.type, default: []].insert(target.argument)
      } else {
        queries["", default: []].insert(target?.argument ?? name)
      }
    }
    var candidates: [UpgradePackage] = []
    for flag in queries.keys.sorted() {
      let options = flag.isEmpty ? [] : [flag]
      let query = ["info", "--json=v2"] + options + queries[flag, default: []].sorted()
      let metadata = try homebrew.readJSON(query, control: control)
      candidates += try homebrew.resolvedPackages(metadata, control: control)
    }
    var resolved = Set<String>()
    var packages: [UpgradePackage] = []
    for (name, target) in zip(names, targets) {
      let package: UpgradePackage?
      if let target {
        package = candidates.first { $0.id == target.id }
      } else {
        package = try Self.previewMatch(name, in: candidates)
      }
      guard let package, HomebrewPackageName.isValid(package.fullName), !package.next.isEmpty else {
        throw InventoryError(message: "Could not resolve the versions in Homebrew's update plan.")
      }
      if resolved.insert(package.id).inserted { packages.append(package) }
    }
    guard resolved.count == candidates.count else {
      throw InventoryError(message: "Homebrew returned unexpected packages for its update plan.")
    }
    return packages
  }

  func prepare(keys: [String], control: UpgradePreparation = UpgradePreparation()) throws
    -> UpgradePlan
  {
    let trust = try UpgradeTrust.inspect(keys, process: homebrew.process, control: control)
    try UpgradeTrust.requireTrusted(trust, keys: keys, brew: homebrew.inventory.brew)
    let installed = try homebrew.installed(control: control)
    let selected = try keys.map { id -> UpgradePackage in
      guard var package = installed.first(where: { $0.id == id }), HomebrewPackageName.isValid(package.fullName)
      else {
        throw InventoryError(
          message: "The selected package is no longer installed. Refresh and try again.")
      }
      package.reason = "Selected"
      package.upgradePath = trust.first { $0.id == id }?.argument
      return package
    }
    guard !selected.isEmpty, Set(keys).count == keys.count else {
      throw InventoryError(message: "Select at least one package.")
    }
    var packages: [UpgradePackage] = []
    var included = Set<String>()
    var actionableIDs = Set<String>()
    var previews: [String] = []
    for args in try UpgradeTrust.commands(selected, preview: true) {
      let output = try homebrew.readOnly(args, control: control, combinedOutput: true)
      previews.append(output)
      let names = try Self.plannedNames(output)
      guard !names.isEmpty else { continue }
      let batch = selected.filter { args.contains($0.upgradeArgument) }
      let batchPackages = try resolvePreview(names, batch: batch, installed: installed, control: control)
      let batchIDs = Set(batch.map(\.id))
      for package in batchPackages {
        if batchIDs.contains(package.id) { actionableIDs.insert(package.id) }
        if included.insert(package.id).inserted { packages.append(package) }
      }
    }
    let output = previews.joined(separator: "\n\n")
    guard !packages.isEmpty else {
      throw InventoryError(message: "Homebrew found no changes to apply. The package may already be current or pinned. Refresh to check its status.\n" + output)
    }
    packages = packages.map { p in
      var p = p
      p.reason =
        actionableIDs.contains(p.id)
        ? "Selected" : p.current.isEmpty ? "New dependency" : "Related package"
      return p
    }
    let actionable = selected.filter { actionableIDs.contains($0.id) }
    guard !actionable.isEmpty else {
      throw InventoryError(
        message:
          "Homebrew excluded the selected packages from the update plan. They may already be current or pinned.\n"
          + output)
    }
    let selectedByName = Dictionary(grouping: selected, by: \.name)
    let excluded = selected.filter { !actionableIDs.contains($0.id) }.map { package in
      selectedByName[package.name]?.count == 1 ? package.name : "\(package.argument) (\(package.type))"
    }
    return UpgradePlan(selected: actionable, packages: Self.explainRelationships(packages), excluded: excluded)
  }

  func execute(_ plan: UpgradePlan, quitApps: Set<QuitCaskApp> = [], event: @escaping (Record) -> Void) throws -> Record {
    let before = try homebrew.installed()
    let progress = UpgradeProgress(items: plan.packages, before: before, event: event)
    var commandLog = UpdateLogBuffer()
    var exitCode: Int32 = 0
    for arguments in try UpgradeTrust.commands(plan.selected, preview: false) {
      do {
        let batch = try homebrew.command(arguments, streaming: progress.consume)
        commandLog.append(batch.1)
        if batch.0 != 0 { exitCode = batch.0 }
      } catch {
        // Earlier batches may have changed packages; always verify installed metadata.
        commandLog.append("Homebrew could not finish execution: " + error.localizedDescription)
        exitCode = -1
        break
      }
    }
    progress.finish()
    event(["kind": "verifying"])
    return verifiedResult(plan: plan, before: before, reportedItems: progress.items,
      touched: progress.touched, command: (exitCode, commandLog.text), quitApps: quitApps)
  }
}
