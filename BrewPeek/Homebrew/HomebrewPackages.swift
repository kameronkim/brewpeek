import Foundation

struct InstallationReceipt: Hashable {
  let version: String
  let installedAt: String
}

struct UpgradePackage {
  let name: String
  fileprivate(set) var fullName: String
  let type: String
  let current: [String]
  var next: String
  // Keep the preview separate from versions inferred after the command.
  var headPreview: Upgrade.Preview.HeadTarget? = nil
  let receipt: String
  let apps: [String]
  var reason: String
  var dependencies: [HomebrewPackageName] = []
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
  var identity: HomebrewPackageName { HomebrewPackageName(type: type, fullName: fullName) }
  var id: String { identity.id }
  var argument: String { identity.qualifiedName }
  var record: Record {
    [
      "id": id, "name": name, "type": type, "version": current.joined(separator: ", "),
      "availableVersion": next, "action": current.isEmpty ? "install" : "update", "reason": reason,
      "relationship": relationship,
    ]
  }
}
extension Array where Element == UpgradePackage {
  /// Match snapshots by canonical identity while keeping the original operation's
  /// keys for progress, recovery and results. Never substitute an alias or another tap.
  func retainingIDs(of targets: [UpgradePackage]) -> Self {
    retainingIDs(of: targets.map(\.identity))
  }

  func retainingIDs(of targets: [HomebrewPackageName]) -> Self {
    let names = Dictionary(targets.map { ($0, $0.fullName) },
      uniquingKeysWith: { first, _ in first })
    return map { item in
      guard let name = names[item.identity], name != item.fullName else { return item }
      var aligned = item
      aligned.fullName = name
      return aligned
    }
  }
}

final class HomebrewPackages {
  let inventory: Inventory
  private var caskroom: String?
  let process: BrewProcess
  private(set) var latestInstalledInfo: Record?
  init(brew: String) {
    inventory = Inventory(brew: brew)
    process = BrewProcess(brew: brew)
  }
  func readOnly(
    _ arguments: [String], control: UpgradePreparation, combinedOutput: Bool = false,
    environmentOverrides: [String: String] = [:]
  ) throws -> String {
    try process.readOnly(arguments, control: control, combinedOutput: combinedOutput,
      environmentOverrides: environmentOverrides)
  }
  func dependencyProjection(_ script: String, control: UpgradePreparation) throws -> String {
    try process.dependencyProjection(script, control: control)
  }
  func command(
    _ arguments: [String], environmentOverrides: [String: String] = [:],
    streaming: ((String) -> Void)? = nil
  ) throws -> (Int32, String) {
    latestInstalledInfo = nil
    return try process.command(
      arguments, environmentOverrides: environmentOverrides, streaming: streaming)
  }
  func readJSON(_ arguments: [String], control: UpgradePreparation?) throws -> Record {
    let text =
      try control.map { try readOnly(arguments, control: $0) }
      ?? inventory.run(inventory.brew, arguments)
    guard let object = try JSONSerialization.jsonObject(with: Data(text.utf8)) as? Record else {
      throw InventoryError(message: "Homebrew returned invalid package information.")
    }
    return object
  }
  /// Validate once, retaining the raw snapshot for inventory and typed fields for operations.
  func installedMetadata(control: UpgradePreparation? = nil) throws
    -> InstalledPackageInfo
  {
    latestInstalledInfo = nil
    let raw = try readJSON(["info", "--json=v2", "--installed"], control: control)
    let installed = try Inventory.validateInstalledInfo(raw)
    latestInstalledInfo = raw
    return installed
  }
  static func packages(_ info: InstalledPackageInfo, caskroom: String? = nil) -> [UpgradePackage] {
    var result: [UpgradePackage] = []
    for item in info.formulae {
      let f = item.raw
      let installed = item.receipts
      let revision = f["revision"] as? Int ?? 0
      let stable = (f["versions"] as? Record)?["stable"] as? String ?? ""
      let dependencies =
        f["dependencies"] as? [String]
        ?? installed.flatMap {
          ($0["runtime_dependencies"] as? [Record] ?? []).filter {
            $0["declared_directly"] as? Bool == true
          }.compactMap { $0["full_name"] as? String }
        }
      result.append(
        UpgradePackage(
          name: item.name, fullName: item.fullName, type: "formula",
          current: item.versions,
          next: stable + (revision > 0 ? "_\(revision)" : ""),
          receipt: installed.map { String(describing: $0["time"] ?? "") }.joined(separator: ","),
          apps: [], reason: "Dependency",
          dependencies: dependencies.map(HomebrewPackageName.formula),
          installationReceipts: zip(item.versions, installed).map { version, receipt in
            // JSON booleans also bridge to NSNumber, but true is not a timestamp.
            let time = (receipt["time"] as? NSNumber).flatMap {
              CFGetTypeID($0) == CFBooleanGetTypeID() ? nil : $0.stringValue
            }
            return InstallationReceipt(version: version, installedAt: time ?? "")
          }))
    }
    for item in info.casks {
      let c = item.raw
      let apps = CaskApps.paths(c, caskroom: caskroom)
      let dependencies = c["depends_on"] as? Record ?? [:]
      let dependencyIDs = ["formula", "cask"].flatMap { type in
        (dependencies[type] as? [String] ?? []).map { HomebrewPackageName(type: type, fullName: $0) }
      }
      result.append(
        UpgradePackage(
          name: item.name, fullName: item.fullName, type: "cask", current: item.versions,
          next: c["version"] as? String ?? "",
          receipt: String(describing: c["installed_time"] ?? ""), apps: apps, reason: "Dependency",
          dependencies: dependencyIDs,
          installationReceipts: item.versions.map {
            InstallationReceipt(version: $0, installedAt: String(describing: c["installed_time"] ?? ""))
          }))
    }
    return result
  }
  /// Share app path resolution without reparsing validated installed fields.
  private func resolveCaskroom(_ casks: [Record], control: UpgradePreparation?) throws {
    if caskroom == nil, casks.contains(where: CaskApps.needsAppDirectory) {
      let path = try control.map { try readOnly(["--caskroom"], control: $0) }
        ?? inventory.run(inventory.brew, ["--caskroom"])
      let directory = path.trimmingCharacters(in: .whitespacesAndNewlines)
      guard directory.hasPrefix("/") else {
        throw InventoryError(message: "Could not resolve Homebrew's Caskroom path.")
      }
      caskroom = directory
    }
  }
  func resolvedPackages(_ info: Record, control: UpgradePreparation? = nil) throws
    -> [UpgradePackage]
  {
    guard let casks = info["casks"] as? [Record] else {
      throw InventoryError(message: "Homebrew returned incomplete update plan metadata.")
    }
    var metadata = info
    // Homebrew represents an uninstalled Cask with null rather than an installed version.
    metadata["casks"] = casks.map { raw -> Record in
      var cask = raw
      if cask["installed"] == nil || cask["installed"] is NSNull { cask["installed"] = [String]() }
      return cask
    }
    let validated = try Inventory.validateInstalledInfo(metadata)
    return try resolvedPackages(validated, control: control)
  }
  func resolvedPackages(_ info: InstalledPackageInfo, control: UpgradePreparation? = nil) throws
    -> [UpgradePackage]
  {
    try resolveCaskroom(info.casks.map(\.raw), control: control)
    return Self.packages(info, caskroom: caskroom)
  }
  func installed(control: UpgradePreparation? = nil) throws -> [UpgradePackage] {
    try resolvedPackages(installedMetadata(control: control), control: control)
  }
}
