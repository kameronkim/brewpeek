import Darwin
import Foundation

typealias Record = [String: Any]
struct InventoryError: LocalizedError {
  let message: String
  var errorDescription: String? { message }
}
struct InstalledFormulaInfo {
  let raw: Record
  let name: String
  let fullName: String
  let receipts: [Record]
  let versions: [String]
}
struct InstalledCaskInfo {
  let raw: Record
  let name: String
  let fullName: String
  let versions: [String]
}
struct InstalledPackageInfo {
  let formulae: [InstalledFormulaInfo]
  let casks: [InstalledCaskInfo]
}

final class Inventory {
  let brew: String
  let null = NSNull()
  private let processLock = NSLock()
  private var cancelled = false
  private var currentProcess: Process?
  init(brew: String) { self.brew = brew }
  func cancel(waitForExit: Bool = true) {
    processLock.lock()
    cancelled = true
    let task = currentProcess
    if let task, task.isRunning { task.terminate() }
    processLock.unlock()
    guard let task, task.isRunning else { return }
    if !waitForExit {
      DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 0.2) {
        if task.isRunning { kill(task.processIdentifier, SIGKILL) }
      }
    } else {
      let deadline = ProcessInfo.processInfo.systemUptime + 0.2
      while task.isRunning && ProcessInfo.processInfo.systemUptime < deadline {
        Thread.sleep(forTimeInterval: 0.01)
      }
      if task.isRunning { kill(task.processIdentifier, SIGKILL) }
    }
  }
  var isCancelled: Bool {
    processLock.lock()
    defer { processLock.unlock() }
    return cancelled
  }
  private func checkCancellation() throws {
    if isCancelled {
      throw InventoryError(
        message: NSLocalizedString("Inventory collection was cancelled.", comment: ""))
    }
  }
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
  struct CommandResult {
    let output: String
    let error: String
    let status: Int32
    let exited: Bool
  }
  /// Keep stdout separate from exit status for commands whose documented results use exit 1.
  /// Ordinary callers still require success through run(_:_:timeout:).
  func runResult(_ executable: String, _ arguments: [String], timeout: Double = 180) throws -> CommandResult {
    try checkCancellation()
    let fm = FileManager.default
    let dir = fm.temporaryDirectory.appendingPathComponent("brew-report-" + UUID().uuidString)
    try fm.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: dir) }
    let out = dir.appendingPathComponent("stdout")
    let err = dir.appendingPathComponent("stderr")
    fm.createFile(atPath: out.path, contents: nil)
    fm.createFile(atPath: err.path, contents: nil)
    let stdout = try FileHandle(forWritingTo: out)
    let stderr = try FileHandle(forWritingTo: err)
    defer {
      try? stdout.close()
      try? stderr.close()
    }
    let task = Process()
    task.executableURL = URL(fileURLWithPath: executable)
    task.arguments = arguments
    var env = ProcessInfo.processInfo.environment
    env["HOMEBREW_NO_AUTO_UPDATE"] = "1"
    env["HOMEBREW_NO_API_AUTO_UPDATE"] = "1"
    env["HOMEBREW_NO_ANALYTICS"] = "1"
    env["HOMEBREW_NO_UPDATE_CLEANUP"] = "1"
    // Keep background inspection under the same explicit trust policy as package operations.
    env.removeValue(forKey: "HOMEBREW_NO_REQUIRE_TAP_TRUST")
    env["PATH"] =
      URL(fileURLWithPath: brew).deletingLastPathComponent().path + ":/usr/bin:/bin:/usr/sbin:/sbin"
    task.environment = env
    task.standardOutput = stdout
    task.standardError = stderr
    task.standardInput = FileHandle.nullDevice
    let finished = DispatchSemaphore(value: 0)
    task.terminationHandler = { _ in finished.signal() }
    processLock.lock()
    if cancelled {
      processLock.unlock()
      throw InventoryError(
        message: NSLocalizedString("Inventory collection was cancelled.", comment: ""))
    }
    do {
      try task.run()
      currentProcess = task
    } catch {
      processLock.unlock()
      throw error
    }
    processLock.unlock()
    defer {
      processLock.lock()
      currentProcess = nil
      processLock.unlock()
    }
    if finished.wait(timeout: .now() + timeout) == .timedOut {
      task.terminate()
      if finished.wait(timeout: .now() + 2) == .timedOut {
        kill(task.processIdentifier, SIGKILL)
        finished.wait()
      }
      throw InventoryError(
        message: NSLocalizedString("The command timed out: ", comment: "") + executable + " "
          + arguments.joined(separator: " "))
    }
    try checkCancellation()
    return CommandResult(
      output: try String(contentsOf: out, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines),
      error: (try? String(contentsOf: err, encoding: .utf8)) ?? "",
      status: task.terminationStatus, exited: task.terminationReason == .exit)
  }
  func run(_ executable: String, _ arguments: [String], timeout: Double = 180) throws -> String {
    let result = try runResult(executable, arguments, timeout: timeout)
    guard result.exited, result.status == 0 else {
      throw InventoryError(message: executable + " " + arguments.joined(separator: " ") + "\n" + result.error)
    }
    return result.output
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
  func category(_ name: String, _ description: String) -> String {
    let groups = [
      "CLI": "bat eza fd fzf", "Development": "cask emacs uv", "Build": "m4 libtool",
      "Version Control": "git gh git-lfs git-filter-repo", "Runtime": "node deno",
      "Media": "ffmpeg imagemagick exiftool yt-dlp", "Network": "openfortivpn unbound",
      "Database": "sqlite", "Utility": "fish coreutils gnupg sevenzip unar pinentry",
    ]
    for (category, names) in groups where names.split(separator: " ").contains(Substring(name)) {
      return category
    }
    if name.hasPrefix("python@") { return "Runtime" }
    if description.lowercased().contains("library")
      || description.lowercased().contains("libraries")
    {
      return "Library"
    }
    return "Other"
  }
  func dependencies(_ formula: Record) -> [String] {
    let receipts = formula["installed"] as? [Record] ?? []
    return Array(
      Set(
        receipts.flatMap {
          ($0["runtime_dependencies"] as? [Record] ?? []).compactMap { $0["full_name"] as? String }
        })
    ).sorted()
  }
  /// Use Homebrew's outdated result, including its default cask and revision rules.
  func checkUpdates(refreshMetadata: Bool = true) -> (
    formulae: [String: String], casks: [String: String], state: Record
  ) {
    do {
      if refreshMetadata { _ = try run(brew, ["update", "--quiet"], timeout: 90) }
      let text = try run(brew, ["outdated", "--json=v2"], timeout: 90)
      guard let result = try JSONSerialization.jsonObject(with: Data(text.utf8)) as? Record else {
        throw InventoryError(
          message: NSLocalizedString("Could not read Homebrew update information.", comment: ""))
      }
      func versions(_ value: Any?) throws -> [String: String] {
        guard let records = value as? [Record] else {
          throw InventoryError(
            message: NSLocalizedString(
              "The Homebrew update list has an invalid format.", comment: ""))
        }
        var versions: [String: String] = [:]
        for record in records {
          guard let name = record["name"] as? String, !name.isEmpty,
            let version = record["current_version"] as? String, !version.isEmpty
          else {
            throw InventoryError(
              message: NSLocalizedString(
                "Homebrew update version information is missing.", comment: ""))
          }
          versions[name] = version
        }
        return versions
      }
      return (
        try versions(result["formulae"]), try versions(result["casks"]),
        ["status": "succeeded"]
      )
    } catch {
      return ([:], [:], ["status": "failed", "error": error.localizedDescription])
    }
  }
  /// Validate installed metadata before it can be cached or used to verify a mutation.
  @discardableResult
  static func validateInstalledInfo(_ info: Record) throws -> InstalledPackageInfo {
    func invalid() -> InventoryError {
      InventoryError(message: "Homebrew returned incomplete installed package information.")
    }
    func validIdentifier(_ value: Any?) -> Bool {
      guard let text = value as? String, !text.isEmpty else { return false }
      return HomebrewPackageName.isValid(text)
    }
    guard let formulae = info["formulae"] as? [Record], let casks = info["casks"] as? [Record]
    else { throw invalid() }
    var identities = Set<String>()
    let validatedFormulae = try formulae.map { formula -> InstalledFormulaInfo in
      guard validIdentifier(formula["name"]),
        let name = formula["name"] as? String,
        validIdentifier(formula["full_name"] ?? name),
        let receipts = formula["installed"] as? [Record],
        receipts.allSatisfy({ ($0["version"] as? String)?.isEmpty == false }),
        identities.insert("formula:" + (formula["full_name"] as? String ?? name)).inserted
      else { throw invalid() }
      return InstalledFormulaInfo(
        raw: formula, name: name, fullName: formula["full_name"] as? String ?? name,
        receipts: receipts, versions: receipts.compactMap { $0["version"] as? String })
    }
    let validatedCasks = try casks.map { cask -> InstalledCaskInfo in
      guard validIdentifier(cask["token"]), let token = cask["token"] as? String,
        validIdentifier(cask["full_token"] ?? token),
        identities.insert("cask:" + (cask["full_token"] as? String ?? token)).inserted
      else { throw invalid() }
      let versions = cask["installed"] as? [String]
        ?? (cask["installed"] as? String).map { [$0] }
      guard let versions, versions.allSatisfy({ !$0.isEmpty }) else { throw invalid() }
      return InstalledCaskInfo(
        raw: cask, name: token, fullName: cask["full_token"] as? String ?? token, versions: versions)
    }
    return InstalledPackageInfo(formulae: validatedFormulae, casks: validatedCasks)
  }

  private func withDeprecation(_ package: Record, from metadata: Record) -> Record {
    var result = package
    let deprecated = metadata["deprecated"] as? Bool == true
    result["deprecated"] = deprecated
    if deprecated {
      for (field, source) in [
        ("deprecationReason", "deprecation_reason"),
        ("replacementFormula", "deprecation_replacement_formula"),
        ("replacementCask", "deprecation_replacement_cask"),
      ] {
        if let value = metadata[source] as? String, !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
          result[field] = value
        }
      }
    }
    return result
  }

  // brew info does not include the Cask install origin. Homebrew records it in the Cask tab.
  static func directlyRequestedCask(_ token: String, caskroom: String) -> Bool {
    guard HomebrewPackageName.isValid(token), !token.contains("/") else { return false }
    let path = URL(fileURLWithPath: caskroom).appendingPathComponent(token)
      .appendingPathComponent(".metadata/INSTALL_RECEIPT.json")
    guard let data = try? Data(contentsOf: path),
      let receipt = (try? JSONSerialization.jsonObject(with: data)) as? Record,
      let requested = receipt["installed_on_request"] as? NSNumber,
      CFGetTypeID(requested) == CFBooleanGetTypeID()
    else { return false }
    return requested.boolValue
  }

  private func caskRecord(
    _ item: InstalledCaskInfo, caskroom: String, availableVersion: String?, noteIDs: [String]?,
    invalidateSize: Bool, sizeRequests: inout [InventorySizeRequest]
  ) -> Record {
    let cask = item.raw
    let name = item.name
    let id = "cask:" + item.fullName
    let installation: Record = [
      "installed": cask["installed"] ?? null,
      "installedTime": cask["installed_time"] ?? null,
    ]
    sizeRequests.append(
      InventorySizeRequest(
        path: caskroom + "/" + name, metadata: installation,
        force: invalidateSize))
    var apps: [Record] = []
    var appCategories = Set<String>()
    var expected = false
    for path in CaskApps.paths(cask, caskroom: caskroom) {
      expected = true
      if let data = try? Data(contentsOf: URL(fileURLWithPath: path + "/Contents/Info.plist")),
        let plist = (try? PropertyListSerialization.propertyList(from: data, format: nil))
          as? Record
      {
        if let category = CaskApps.category(for: plist["LSApplicationCategoryType"] as? String) {
          appCategories.insert(category)
        }
        var watchedPaths = ["Contents/Info.plist"]
        if let executable = plist["CFBundleExecutable"] as? String,
          !executable.isEmpty, executable != ".", executable != "..",
          !executable.contains("/")
        {
          watchedPaths.append("Contents/MacOS/" + executable)
        }
        sizeRequests.append(
          InventorySizeRequest(
            path: path,
            metadata: [
              "installation": installation,
              "version": plist["CFBundleShortVersionString"] ?? null,
              "build": plist["CFBundleVersion"] ?? null,
            ], force: invalidateSize, watchedPaths: watchedPaths))
        apps.append([
          "path": path,
          "version": plist["CFBundleShortVersionString"] ?? plist["CFBundleVersion"] ?? null,
          "kib": null,
        ])
      }
    }
    let version = item.versions.joined(separator: ", ")
    let names = cask["name"] as? [String] ?? [name]
    let category = appCategories.count > 1 ? "Other" : (appCategories.first ?? "Other")
    var record: Record = [
      "id": id,
      "name": name, "displayName": names.joined(separator: " / "), "version": version,
      "availableVersion": nullable(availableVersion),
      "type": "cask", "description": cask["desc"] ?? null, "tap": cask["tap"] ?? null,
      "category": category, "leaf": false,
      "direct": Self.directlyRequestedCask(name, caskroom: caskroom), "homepage": cask["homepage"] ?? null,
      "dependencies": (cask["depends_on"] as? Record)?["formula"] ?? [String](), "usedBy": null,
      "paths": [caskroom + "/" + name], "size": null,
      "apps": apps, "appExpected": expected,
    ]
    if let ids = noteIDs { record["formerNoteIDs"] = ids }
    return withDeprecation(record, from: cask)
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
    installedInfo: Record? = nil, notesFile: URL? = nil, deferSecurity: Bool = false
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
    let leaves = Set(lines(try run(brew, ["leaves"])).map(HomebrewPackageName.formulaIdentity))
    let taps = lines(try run(brew, ["tap"]))
    let prefix = try run(brew, ["--prefix"])
    let cellar = try run(brew, ["--cellar"])
    let caskroom = try run(brew, ["--caskroom"])
    let formulaNames = Dictionary(grouping: formulae, by: \.name)
    let relationships = formulae.map { (formula: $0, dependencies: dependencies($0.raw)) }
    var reverse: [String: Set<String>] = [:]
    for (item, installedDependencies) in relationships {
      let label = (formulaNames[item.name]?.count ?? 0) > 1 ? item.fullName : item.name
      for dep in installedDependencies {
        reverse[HomebrewPackageName.formulaIdentity(dep), default: []].insert(label)
      }
    }
    var sizeRequests: [InventorySizeRequest] = []
    var formulas: [Record] = []
    for (item, installedDependencies) in relationships {
      let formula = item.raw
      let name = item.name
      let receipts = item.receipts
      let versions = item.versions
      let id = "formula:" + item.fullName
      sizeRequests.append(
        InventorySizeRequest(
          path: cellar + "/" + name, metadata: ["installed": receipts],
          force: invalidatingSizes.contains(id)))
      var record: Record = [
        "id": id,
        "name": name, "displayName": name, "version": versions.joined(separator: ", "),
        "installedVersions": versions,
        "availableVersion": nullable(updates.formulae[formula["full_name"] as? String ?? name]),
        "type": "formula", "description": formula["desc"] ?? null, "tap": formula["tap"] ?? null,
        "category": category(name, formula["desc"] as? String ?? ""),
        "leaf": leaves.contains(HomebrewPackageName.formulaIdentity(item.fullName)),
        "direct": receipts.contains { $0["installed_on_request"] as? Bool == true },
        "homepage": formula["homepage"] ?? null, "dependencies": installedDependencies,
        "usedBy": Array(reverse[HomebrewPackageName.formulaIdentity(item.fullName)] ?? []).sorted(),
        "paths": versions.map { cellar + "/" + name + "/" + $0 },
        "size": null, "apps": [Record](),
      ]
      if let ids = formerNotes[id] { record["formerNoteIDs"] = ids }
      formulas.append(withDeprecation(record, from: formula))
    }
    var applications = casks.map { item in
      let id = "cask:" + item.fullName
      return caskRecord(item, caskroom: caskroom, availableVersion: updates.casks[item.name],
        noteIDs: formerNotes[id], invalidateSize: invalidatingSizes.contains(id), sizeRequests: &sizeRequests)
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
    var snapshot: Record = [
      "snapshotID": snapshotID,
      "formulae": formulas, "casks": applications, "taps": taps, "environment": environment,
      "updateCheck": updates.state, "sizeCache": sizes.cache,
    ]
    if deferSecurity {
      snapshot["securityRevision"] = snapshotID
      snapshot["securityCheck"] = ["scope": "formulae", "status": "checking"]
    } else {
      snapshot["securityCheck"] = FormulaSecurity.check(inventory: self, supportCache: FormulaSecurity.supportCache,
        brewVersion: environment["brewVersion"] as? String)
    }
    try checkCancellation()
    return snapshot
  }
  func generate(output: URL) throws {
    try HomebrewOperationLock.withLock(
      at: output,
      openError: NSLocalizedString("Cannot write to the data folder.", comment: ""),
      busyError: NSLocalizedString(
        "Another inventory collection is in progress. Please try again shortly.", comment: "")
    ) {
      let snapshot = try collect(previous: try? InventoryStore.load(output),
        notesFile: output.deletingLastPathComponent().appendingPathComponent("notes.json"), deferSecurity: true)
      try checkCancellation()
      try InventoryStore.save(snapshot, to: output)
    }
  }
}
