import Foundation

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

  func lines(_ text: String) -> [String] {
    text.split(whereSeparator: \.isNewline).map(String.init)
  }
  func size(_ path: String) -> Int? {
    guard FileManager.default.fileExists(atPath: path),
      let result = try? run("/usr/bin/du", ["-sk", path]),
      let first = result.split(whereSeparator: \.isWhitespace).first, let kib = Int(first)
    else { return nil }
    return kib * 1024
  }
  func nullable<T>(_ value: T?) -> Any { value.map { $0 as Any } ?? null }
  /// Use Homebrew's outdated result, including its default cask and revision rules.
  func checkUpdates(refreshMetadata: Bool = true) -> (
    formulae: [HomebrewPackageName: String], casks: [String: String], state: Record
  ) {
    do {
      if refreshMetadata { _ = try run(brew, ["update", "--quiet"], timeout: 90) }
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
      return (
        try versions(result["formulae"], key: HomebrewPackageName.formula), try versions(result["casks"], key: { $0 }),
        ["status": "succeeded"]
      )
    } catch {
      return ([:], [:], ["status": "failed", "error": error.localizedDescription])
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

  func collect(
    refreshMetadata: Bool = true, previous: Record? = nil, invalidatingSizes: Set<String> = [],
    installedInfo: Record? = nil, notesFile: URL? = nil
  ) throws -> Record {
    let updates = checkUpdates(refreshMetadata: refreshMetadata)
    try checkCancellation()
    let raw: Record
    if let installedInfo {
      raw = installedInfo
    } else {
      let text = try run(brew, ["info", "--json=v2", "--installed"])
      guard let value = try JSONSerialization.jsonObject(with: Data(text.utf8)) as? Record else {
        throw InventoryError(
          message: NSLocalizedString("The Homebrew data has an invalid format.", comment: ""))
      }
      raw = value
    }
    let installed = try Self.validateInstalledInfo(raw)
    let formerNotes = formerNoteIDs(in: installed, notesFile: notesFile)
    let formulae = installed.formulae
    let casks = installed.casks
    let leaves = Set(lines(try run(brew, ["leaves"])).map(HomebrewPackageName.formula))
    let taps = lines(try run(brew, ["tap"]))
    let prefix = try run(brew, ["--prefix"])
    let cellar = try run(brew, ["--cellar"])
    let caskroom = try run(brew, ["--caskroom"])
    let invalidated = Set(invalidatingSizes.compactMap { HomebrewPackageName(id: $0) })
    let formulaNames = Dictionary(grouping: formulae, by: \.name)
    let relationships = formulae.map { (formula: $0, dependencies: dependencies($0.raw)) }
    var reverse: [HomebrewPackageName: Set<String>] = [:]
    for (item, installedDependencies) in relationships {
      let label = (formulaNames[item.name]?.count ?? 0) > 1 ? item.fullName : item.name
      for dep in installedDependencies {
        reverse[.formula(dep), default: []].insert(label)
      }
    }
    var sizeRequests: [InventorySizeRequest] = []
    var formulas = relationships.map { item, installedDependencies in
      let id = item.identity.id
      let identity = item.identity
      return formulaRecord(
        item, cellar: cellar, availableVersion: updates.formulae[identity],
        leaf: leaves.contains(identity), dependencies: installedDependencies,
        usedBy: reverse[identity] ?? [], noteIDs: formerNotes[id],
        invalidateSize: invalidated.contains(item.identity), sizeRequests: &sizeRequests)
    }
    // Homebrew reports bare tokens for outdated Casks. Never assign one to two taps.
    let caskNames = Dictionary(grouping: casks, by: \.name)
    var applications = casks.map { item in
      let id = item.identity.id
      let version = updates.casks[item.identity.qualifiedName]
        ?? (caskNames[item.name]?.count == 1 ? updates.casks[item.name] : nil)
      return caskRecord(item, caskroom: caskroom, availableVersion: version,
        noteIDs: formerNotes[id], invalidateSize: invalidated.contains(item.identity), sizeRequests: &sizeRequests)
    }
    sizeRequests += [
      InventorySizeRequest(path: cellar, metadata: [:]),
      InventorySizeRequest(path: caskroom, metadata: [:]),
    ]
    try checkCancellation()
    let sizes = try InventorySizes.collect(
      sizeRequests, previous: previous?["sizeCache"] as? Record
    ) {
      paths in
      do {
        return try InventorySizes.measure(paths, checkCancellation: self.checkCancellation)
      } catch InventorySizes.ScanError.directoryHardLinks {
        // Rare directory hard links need du's filesystem-specific accounting.
        return Dictionary(
          uniqueKeysWithValues: paths.compactMap { path in
            self.size(path).map { (path, $0) }
          })
      }
    }
    try checkCancellation()
    for index in formulas.indices {
      let path = cellar + "/" + (formulas[index]["name"] as! String)
      formulas[index]["size"] = nullable(sizes.values[path])
    }
    for index in applications.indices {
      let path = caskroom + "/" + (applications[index]["name"] as! String)
      applications[index]["size"] = nullable(sizes.values[path])
      applications[index]["apps"] = (applications[index]["apps"] as! [Record]).map { app in
        var value = app
        value["kib"] = nullable(sizes.values[app["path"] as! String].map { $0 / 1024 })
        return value
      }
    }
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.dateFormat = "yyyy.MM.dd HH:mm z"
    let mac = try macEnvironment()
    let environment: Record = [
      "updated": formatter.string(from: Date()), "prefix": prefix,
      "brewVersion": try run(brew, ["--version"]),
      "architecture": mac.architecture,
      "macOS": mac.version,
      "build": mac.build,
      "cellarSize": nullable(sizes.values[cellar]),
      "caskSize": nullable(sizes.values[caskroom]),
    ]
    let snapshotID = UUID().uuidString
    try checkCancellation()
    return [
      "snapshotID": snapshotID, "securityRevision": snapshotID,
      "securityCheck": ["scope": "formulae", "status": "checking"],
      "formulae": formulas, "casks": applications, "taps": taps, "environment": environment,
      "updateCheck": updates.state, "sizeCache": sizes.cache,
    ]
  }

  @discardableResult
  func generate(output: URL) throws -> Record {
    try HomebrewOperationLock.withLock(
      at: output,
      openError: NSLocalizedString("Cannot write to the data folder.", comment: ""),
      busyError: NSLocalizedString(
        "Another inventory collection is in progress. Please try again shortly.", comment: "")
    ) {
      let snapshot = try collect(previous: try? InventoryStore.load(output),
        notesFile: output.deletingLastPathComponent().appendingPathComponent("notes.json"))
      try checkCancellation()
      try InventoryStore.save(snapshot, to: output)
      return snapshot
    }
  }
}
