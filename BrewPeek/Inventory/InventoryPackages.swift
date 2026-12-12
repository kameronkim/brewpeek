import Foundation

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

extension Inventory {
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

  func formulaRecord(
    _ item: InstalledFormulaInfo, cellar: String, availableVersion: String?, leaf: Bool,
    dependencies installedDependencies: [String], usedBy: Set<String>, noteIDs: [String]?,
    invalidateSize: Bool, sizeRequests: inout [InventorySizeRequest]
  ) -> Record {
    let formula = item.raw
    let name = item.name
    let receipts = item.receipts
    let versions = item.versions
    let id = "formula:" + item.fullName
    sizeRequests.append(
      InventorySizeRequest(
        path: cellar + "/" + name, metadata: ["installed": receipts],
        force: invalidateSize))
    var record: Record = [
      "id": id,
      "name": name, "displayName": name, "version": versions.joined(separator: ", "),
      "installedVersions": versions,
      "availableVersion": nullable(availableVersion),
      "type": "formula", "description": formula["desc"] ?? null, "tap": formula["tap"] ?? null,
      "category": category(name, formula["desc"] as? String ?? ""),
      "leaf": leaf,
      "direct": receipts.contains { $0["installed_on_request"] as? Bool == true },
      "homepage": formula["homepage"] ?? null, "dependencies": installedDependencies,
      "usedBy": usedBy.sorted(),
      "paths": versions.map { cellar + "/" + name + "/" + $0 },
      "size": null, "apps": [Record](),
    ]
    if let ids = noteIDs { record["formerNoteIDs"] = ids }
    return withDeprecation(record, from: formula)
  }

  func caskRecord(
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
}
