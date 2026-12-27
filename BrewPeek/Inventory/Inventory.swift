import Foundation
import MenuBarKit

typealias Record = [String: Any]
struct InventoryError: LocalizedError {
  let message: String
  var errorDescription: String? { message }
}
final class Inventory {
  let brew: String
  let null = NSNull()
  let commandState = CommandState()

  init(brew: String) { self.brew = brew }
  static func locateBrew() throws -> String {
    let candidates =
      ["/opt/homebrew/bin/brew", "/usr/local/bin/brew"]
      + (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":").map {
        String($0) + "/brew"
      }
    guard let result = candidates.first(where: { FileManager.default.isExecutableFile(atPath: $0) })
    else {
      throw InventoryError(
        message: NSLocalizedString("Could not find the Homebrew executable.", comment: ""))
    }
    return result
  }

  private func lines(_ text: String) -> [String] {
    text.split(whereSeparator: \.isNewline).map(String.init)
  }

  func nullable<T>(_ value: T?) -> Any { value.map { $0 as Any } ?? null }

  typealias Updates = (
    formulae: [HomebrewPackageName: String], casks: [String: String], state: Record,
    fingerprint: String?
  )

  /// Use Homebrew's outdated result, including its default cask and revision rules.
  func checkUpdates(refreshMetadata: Bool = true) -> Updates {
    do {
      if refreshMetadata { _ = try run(brew, ["update", "--quiet"], timeout: 90) }
      let fingerprint = refreshMetadata ? InventoryFreshness.fingerprint(brew: brew) : nil
      let text = try run(brew, ["outdated", "--json=v2"], timeout: 90)
      guard let result = try JSONSerialization.jsonObject(with: Data(text.utf8)) as? Record else {
        throw InventoryError(
          message: NSLocalizedString("Could not read Homebrew update information.", comment: ""))
      }
      func versions<Key: Hashable>(_ value: Any?, key: (String) -> Key) throws -> [Key: String] {
        guard let records = value as? [Record] else {
          throw InventoryError(
            message: NSLocalizedString(
              "The Homebrew update list has an invalid format.", comment: ""))
        }
        var versions: [Key: String] = [:]
        for record in records {
          guard let name = record["name"] as? String, HomebrewPackageName.isValid(name),
            let version = record["current_version"] as? String, !version.isEmpty
          else {
            throw InventoryError(
              message: NSLocalizedString(
                "Homebrew update version information is missing.", comment: ""))
          }
          guard versions.updateValue(version, forKey: key(name)) == nil else {
            throw InventoryError(message: "Homebrew returned duplicate update information.")
          }
        }
        return versions
      }
      var state = ["status": "succeeded"]
      if refreshMetadata { state["lastSuccessAt"] = ISO8601DateFormatter().string(from: Date()) }
      return (
        try versions(result["formulae"], key: HomebrewPackageName.formula),
        try versions(result["casks"], key: { $0 }), state, fingerprint
      )
    } catch {
      return ([:], [:], ["status": "failed", "error": error.localizedDescription], nil)
    }
  }

  private typealias MacEnvironment = (architecture: String, version: String, build: String)
  private static var cachedMacEnvironment: MacEnvironment?
  private static let macEnvironmentLock = NSLock()

  private func macEnvironment() throws -> MacEnvironment {
    Self.macEnvironmentLock.lock()
    defer { Self.macEnvironmentLock.unlock() }
    try checkCancellation()
    if let cached = Self.cachedMacEnvironment { return cached }
    let value: MacEnvironment = (
      try run("/usr/bin/uname", ["-m"]),
      try run("/usr/bin/sw_vers", ["-productVersion"]),
      try run("/usr/bin/sw_vers", ["-buildVersion"])
    )
    Self.cachedMacEnvironment = value
    return value
  }

  private func environment(prefix: String, cellarSize: Int?, caskSize: Int?) throws -> Record {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.dateFormat = "yyyy.MM.dd HH:mm z"
    let mac = try macEnvironment()
    return [
      "updated": formatter.string(from: Date()), "prefix": prefix,
      "brewVersion": try run(brew, ["--version"]),
      "architecture": mac.architecture,
      "macOS": mac.version,
      "build": mac.build,
      "cellarSize": nullable(cellarSize),
      "caskSize": nullable(caskSize),
    ]
  }

  private func installedPackages(_ installedInfo: Record?) throws -> InstalledPackageInfo {
    if let installedInfo { return try Self.validateInstalledInfo(installedInfo) }
    let text = try run(brew, ["info", "--json=v2", "--installed"])
    guard let raw = try JSONSerialization.jsonObject(with: Data(text.utf8)) as? Record else {
      throw InventoryError(
        message: NSLocalizedString("The Homebrew data has an invalid format.", comment: ""))
    }
    return try Self.validateInstalledInfo(raw)
  }

  private func measureSizes(_ paths: [String]) throws -> [String: Int] {
    do {
      return try InventorySizes.measure(paths, checkCancellation: checkCancellation)
    } catch InventorySizes.ScanError.directoryHardLinks {
      // Rare directory hard links need du's filesystem-specific accounting.
      var values: [String: Int] = [:]
      for path in paths where FileManager.default.fileExists(atPath: path) {
        guard let result = try? run("/usr/bin/du", ["-sk", path]),
          let first = result.split(whereSeparator: \.isWhitespace).first, let kib = Int(first)
        else { continue }
        values[path] = kib * 1024
      }
      return values
    }
  }

  private func applySizes(_ sizes: [String: Int], to packages: inout [Record], under root: String) {
    for index in packages.indices {
      guard let name = packages[index]["name"] as? String else { continue }
      packages[index]["size"] = nullable(sizes[root + "/" + name])

      guard let apps = packages[index]["apps"] as? [Record], !apps.isEmpty else { continue }
      packages[index]["apps"] = apps.map { app in
        guard let path = app["path"] as? String else { return app }
        var value = app
        value["kib"] = nullable(sizes[path].map { $0 / 1024 })
        return value
      }
    }
  }

  private typealias InstallationPaths = (prefix: String, cellar: String, caskroom: String, standard: Bool)

  private func installationPaths() throws -> InstallationPaths {
    let prefix = try run(brew, ["--prefix"])
    let cellar = try run(brew, ["--cellar"])
    let caskroom = try run(brew, ["--caskroom"])
    return (prefix, cellar, caskroom, brew == prefix + "/bin/brew" &&
      cellar == prefix + "/Cellar" && caskroom == prefix + "/Caskroom")
  }

  // Live results belong to this locked collection only. Saved results require validated paths.
  enum MenuUpdates {
    case live(Updates)
    case cached(Updates)
  }

  func collect(
    refreshMetadata: Bool = true, previous: Record? = nil, invalidatingSizes: Set<String> = [],
    installedInfo: Record? = nil, notesFile: URL? = nil, menuUpdates: MenuUpdates? = nil
  ) throws -> Record {
    let updates: Updates
    let validated: InstallationPaths?
    switch menuUpdates {
    case .cached(let cached):
      let paths = try installationPaths()
      validated = paths
      updates = paths.standard ? cached : checkUpdates(refreshMetadata: refreshMetadata)
    case .live(let current):
      validated = nil
      updates = current
    case nil:
      validated = nil
      updates = checkUpdates(refreshMetadata: refreshMetadata)
    }
    let reused = validated?.standard == true
    try checkCancellation()
    let installed = try installedPackages(installedInfo)
    let formerNotes = formerNoteIDs(in: installed, notesFile: notesFile)
    let leaves = Set(lines(try run(brew, ["leaves"])).map(HomebrewPackageName.formula))
    let taps = lines(try run(brew, ["tap"]))
    let (prefix, cellar, caskroom, standardPaths) = try validated ?? installationPaths()

    let invalidated = Set(invalidatingSizes.compactMap { HomebrewPackageName(id: $0) })
    var sizeRequests: [InventorySizeRequest] = []
    var formulas = installed.formulae.map { item in
      let identity = item.identity
      return formulaRecord(
        item, cellar: cellar, availableVersion: updates.formulae[identity],
        leaf: leaves.contains(identity), noteIDs: formerNotes[identity.id],
        invalidateSize: invalidated.contains(identity), sizeRequests: &sizeRequests)
    }

    // Homebrew reports bare tokens for outdated Casks. Never assign one to two taps.
    let caskNames = Dictionary(grouping: installed.casks, by: \.name)
    var applications = installed.casks.map { item in
      let identity = item.identity
      let version = Self.caskVersion(in: updates.casks, for: identity, unique: caskNames[item.name]?.count == 1)
      return caskRecord(item, caskroom: caskroom, availableVersion: version,
        noteIDs: formerNotes[identity.id], invalidateSize: invalidated.contains(identity), sizeRequests: &sizeRequests)
    }

    sizeRequests += [
      InventorySizeRequest(path: cellar, metadata: [:]),
      InventorySizeRequest(path: caskroom, metadata: [:]),
    ]
    try checkCancellation()
    let sizes = try InventorySizes.collect(
      sizeRequests, previous: previous?["sizeCache"] as? Record, measure: measureSizes)
    try checkCancellation()
    applySizes(sizes.values, to: &formulas, under: cellar)
    applySizes(sizes.values, to: &applications, under: caskroom)

    let environment = try environment(
      prefix: prefix, cellarSize: sizes.values[cellar], caskSize: sizes.values[caskroom])
    let snapshotID = UUID().uuidString
    try checkCancellation()

    var state = updates.state
    if reused { state["collectedAt"] = ISO8601DateFormatter().string(from: Date()) }
    if state["lastSuccessAt"] == nil {
      state["lastSuccessAt"] = (previous?["updateCheck"] as? Record)?["lastSuccessAt"] as? String
    }
    var snapshot: Record = [
      "snapshotID": snapshotID, "securityRevision": snapshotID,
      "categoryRevision": PackageCategory.revision,
      "securityCheck": ["scope": "formulae", "status": "checking"],
      "formulae": formulas, "casks": applications, "taps": taps, "environment": environment,
      "updateCheck": state, "sizeCache": sizes.cache,
    ]
    // A change between outdated and info makes this snapshot unsuitable for reuse.
    if standardPaths, let fingerprint = updates.fingerprint, fingerprint == InventoryFreshness.fingerprint(brew: brew) {
      snapshot["installationFingerprint"] = fingerprint
    } else if reused {
      // The installation changed during info. Retry once without the menu's versions.
      return try collect(previous: previous, notesFile: notesFile)
    }
    return snapshot
  }

  static func caskVersion(in versions: [String: String], for id: HomebrewPackageName, unique: Bool) -> String? {
    versions[id.qualifiedName] ?? (unique ? versions[id.token] : nil)
  }

  @discardableResult
  func generate(output: URL, reusingRecent: Bool = false) throws -> Record {
    let menu = MenuBar(directory: output.deletingLastPathComponent())
    if reusingRecent { try waitForMenuCheck(menu) }
    return try HomebrewOperationLock.withLock(
      at: output,
      openError: NSLocalizedString("Cannot write to the data folder.", comment: ""),
      busyError: NSLocalizedString(
        "Another inventory collection is in progress. Please try again shortly.", comment: "")
    ) {
      try checkCancellation()
      let previous = try? InventoryStore.load(output)
      let check = menu.read()
      let cached = reusingRecent ? reusableUpdates(check) : nil
      if reusingRecent, check.failedAt == nil, let previous,
        check.versions == nil || (cached != nil && check.snapshotID == previous["snapshotID"] as? String),
        InventoryFreshness.canReuse(previous, brew: brew, verifiedMenuFingerprint: cached?.fingerprint) {
        if menu.enabled && check.checkedAt == nil { menu.publish(previous) }
        try checkCancellation()
        return previous
      }
      let snapshot = try collectAndSave(at: output, previous: previous, menuUpdates: cached.map(MenuUpdates.cached))
      menu.publish(snapshot)
      return snapshot
    }
  }

  func collectAndSave(at output: URL, previous: Record?, menuUpdates: MenuUpdates?) throws -> Record {
    let notes = output.deletingLastPathComponent().appendingPathComponent("notes.json")
    let snapshot = try collect(previous: previous, notesFile: notes, menuUpdates: menuUpdates)
    try checkCancellation()
    try InventoryStore.save(snapshot, to: output)
    return snapshot
  }
}
