import Foundation

/// A menu-only check can advance availability without renewing inventory freshness.
struct PackageCheckTime {
  let snapshotID: String
  let date: Date

  var timestamp: String { ISO8601DateFormatter().string(from: date) }
}

/// Validate persisted data before it can supply package identities to the UI.
enum InventorySnapshot {
  static func normalize(_ raw: Any) throws -> Record {
    guard var value = raw as? Record, let formulae = value["formulae"] as? [Record],
      let casks = value["casks"] as? [Record], value["taps"] is [String],
      let environment = value["environment"] as? Record
    else { throw invalid() }
    if let schema = optional(value, "schemaVersion") {
      guard let number = schema as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
        number == 1 else { throw invalid() }
    }

    let reclassify = value["categoryRevision"] as? Int != PackageCategory.revision
    value["formulae"] = try packages(formulae, type: "formula", reclassify: reclassify)
    value["casks"] = try packages(casks, type: "cask", reclassify: reclassify)
    value["categoryRevision"] = PackageCategory.revision
    value["environment"] = try normalizeEnvironment(environment)
    value["securityCheck"] = securityCheck(in: value)
    return value
  }

  private static func normalizeEnvironment(_ original: Record) throws -> Record {
    guard let updated = original["updated"] as? String, !updated.isEmpty else { throw invalid() }
    var environment = original
    for field in ["prefix", "brewVersion", "architecture", "macOS", "build"] {
      environment[field] = try text(environment, field)
    }
    for field in ["cellarSize", "caskSize"] { environment[field] = try number(environment, field) }
    return environment
  }

  private static func packages(_ records: [Record], type: String, reclassify: Bool) throws -> [Record] {
    var identities = Set<HomebrewPackageName>()
    return try records.map { original in
      let identity = try packageIdentity(original, type: type)
      guard identities.insert(identity).inserted else { throw invalid() }

      var package = original
      package["id"] = identity.id
      if package["formerNoteIDs"] != nil {
        package["formerNoteIDs"] = try strings(package, "formerNoteIDs").filter { former in
          guard former != identity.id, let previous = HomebrewPackageName(id: former) else { return false }
          return identity.sharesTap(with: previous)
        }
      }
      let category = try text(package, "category", fallback: "Other")
      // Retain the original macOS value across rule changes, including a missing category.
      if type == "cask", package["appCategory"] == nil { package["appCategory"] = category }
      package["category"] = reclassify
        ? PackageCategory.resolve(identity, description: package["description"] as? String,
          appCategory: type == "cask" ? package["appCategory"] as? String : nil)
        : category
      for field in ["displayName", "description", "homepage", "tap", "availableVersion",
        "deprecationReason", "replacementFormula", "replacementCask"] {
        if let raw = optional(package, field), !(raw is String) { throw invalid() }
      }
      if package["usedBy"] != nil { package["usedBy"] = try strings(package, "usedBy") }
      for field in ["dependencies", "paths", "installedVersions"] {
        package[field] = try strings(package, field)
      }
      for field in ["leaf", "direct", "deprecated", "appExpected"] {
        if let raw = optional(package, field) {
          guard let flag = raw as? NSNumber, CFGetTypeID(flag) == CFBooleanGetTypeID()
          else { throw invalid() }
        }
        package[field] = optional(package, field) ?? false
      }
      package["size"] = try number(package, "size")
      package["apps"] = try applications(in: package)
      return package
    }
  }

  private static func packageIdentity(_ package: Record, type: String) throws -> HomebrewPackageName {
    guard let name = package["name"] as? String, HomebrewPackageName.isValid(name),
      package["type"] as? String == type,
      let version = package["version"] as? String, !version.isEmpty else { throw invalid() }
    if let rawID = optional(package, "id") {
      guard let id = rawID as? String, let saved = HomebrewPackageName(id: id), saved.type == type,
        saved.matches(name: name, tap: package["tap"]) else { throw invalid() }
      return saved
    }
    guard let legacy = HomebrewPackageName(type: type, name: name, fullName: nil, tap: package["tap"])
    else { throw invalid() }
    return legacy
  }

  private static func applications(in package: Record) throws -> [Record] {
    guard let raw = optional(package, "apps") else { return [] }
    guard let apps = raw as? [Record] else { throw invalid() }
    return try apps.map { original in
      var app = original
      guard let path = app["path"] as? String, !path.isEmpty else { throw invalid() }
      app["version"] = try text(app, "version")
      app["kib"] = try number(app, "kib")
      return app
    }
  }

  private static func securityCheck(in value: Record) -> Record? {
    guard let check = value["securityCheck"] as? Record, check["scope"] as? String == "formulae",
      let status = check["status"] as? String else { return nil }
    switch status {
    case "succeeded", "incomplete":
      guard let report = check["report"] as? Record, FormulaSecurity.validReport(report) else { return nil }
      return check
    case "checking":
      guard let revision = value["securityRevision"] as? String,
        revision == value["snapshotID"] as? String else { return nil }
    case "failed", "unsupported": break
    default: return nil
    }
    return ["scope": "formulae", "status": status]
  }

  private static func invalid() -> InventoryError {
    InventoryError(
      message: NSLocalizedString("The saved inventory has an invalid format.", comment: ""))
  }

  private static func optional(_ object: Record, _ name: String) -> Any? {
    guard let field = object[name], !(field is NSNull) else { return nil }
    return field
  }

  private static func strings(_ object: Record, _ name: String) throws -> [String] {
    guard let field = optional(object, name) else { return [] }
    guard let values = field as? [String] else { throw invalid() }
    return values
  }

  private static func text(_ object: Record, _ name: String, fallback: String = "—") throws -> String {
    guard let field = optional(object, name) else { return fallback }
    guard let value = field as? String else { throw invalid() }
    return value
  }

  private static func number(_ object: Record, _ name: String) throws -> Any {
    guard let field = optional(object, name) else { return NSNull() }
    guard let value = field as? NSNumber, CFGetTypeID(value) != CFBooleanGetTypeID(),
      value.doubleValue.isFinite, value.doubleValue >= 0 else { throw invalid() }
    return value
  }

  /// Internal cache metadata stays native; the web view only receives display data.
  static func display(_ value: Record, checkTime: PackageCheckTime? = nil) -> Record {
    var snapshot = value
    if let checkTime, checkTime.snapshotID == value["snapshotID"] as? String,
      var state = value["updateCheck"] as? Record {
      let previous = (state["lastSuccessAt"] as? String).flatMap { ISO8601DateFormatter().date(from: $0) }
      if checkTime.date > (previous ?? .distantPast) {
        state["lastSuccessAt"] = checkTime.timestamp
        snapshot["updateCheck"] = state
      }
    }
    if let formulae = value["formulae"] as? [Record] {
      snapshot["formulae"] = formulaeWithDependents(formulae)
    }
    snapshot.removeValue(forKey: "sizeCache")
    snapshot.removeValue(forKey: "installationFingerprint")
    snapshot.removeValue(forKey: "securityRevision")
    return snapshot
  }

  /// Resolve reverse edges from the same installed receipts as Dependencies.
  /// A label from a legacy cache alone is never enough to attach a note.
  private static func formulaeWithDependents(_ formulae: [Record]) -> [Record] {
    let ids = formulae.map { ($0["id"] as? String).flatMap(HomebrewPackageName.init(id:)) }
    let names = Dictionary(grouping: ids.compactMap { $0 }, by: \.token)
    var users: [HomebrewPackageName: [String: String]] = [:]
    for (formula, id) in zip(formulae, ids) {
      guard let id else { continue }
      let label = names[id.token]?.count == 1 ? id.token : id.fullName
      for dependency in formula["dependencies"] as? [String] ?? [] {
        users[.formula(dependency), default: [:]][label] = id.id
      }
    }
    return zip(formulae, ids).map { formula, id in
      var row = formula
      let known = id.flatMap { users[$0] } ?? [:]
      let labels = Set(formula["usedBy"] as? [String] ?? []).union(known.keys)
      row["usedBy"] = labels.sorted().map { name in
        var entry = ["name": name]
        entry["id"] = known[name]
        return entry
      }
      return row
    }
  }
}
