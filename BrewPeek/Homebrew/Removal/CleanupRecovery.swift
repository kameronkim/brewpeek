import Foundation

/// Only an explicitly confirmed removal is persisted. Recovery never resumes commands automatically.
struct SavedRemovalPackage: Codable {
  let name: String
  let fullName: String
  let type: String
  let current: [String]
  let next: String
  let receipt: String
  let apps: [String]
  init(_ package: UpgradePackage) {
    name = package.name
    fullName = package.fullName
    type = package.type
    current = package.current
    next = package.next
    receipt = package.receipt
    apps = package.apps
  }
  var package: UpgradePackage {
    UpgradePackage(
      name: name, fullName: fullName, type: type, current: current, next: next,
      receipt: receipt, apps: apps, reason: "Previously confirmed")
  }
}
struct RemovalTask: Codable {
  let schemaVersion: Int
  let id: String
  let root: SavedRemovalPackage
  var dependencies: [SavedRemovalPackage]
  var packages: [UpgradePackage] { [root.package] + dependencies.map(\.package) }
  init(_ plan: PackageRemovalPlan) {
    schemaVersion = 1
    id = UUID().uuidString
    root = SavedRemovalPackage(plan.package)
    dependencies = plan.dependencies.map(SavedRemovalPackage.init)
  }
}
enum RemovalTaskStore {
  static func url(for inventory: URL) -> URL {
    inventory.deletingLastPathComponent().appendingPathComponent("pending-removal.json")
  }
  // Called under the package operation lock. Only malformed records are moved aside.
  static func load(at inventory: URL) throws -> RemovalTask? {
    let file = url(for: inventory)
    let data: Data
    do {
      data = try Data(contentsOf: file)
    } catch CocoaError.fileReadNoSuchFile {
      return nil
    }
    let decoder = JSONDecoder()
    if let task = try? decoder.decode(RemovalTask.self, from: data), valid(task) {
      return task
    }
    // A newer app may use a different payload. Leave that task for its owner.
    struct Header: Decodable { let schemaVersion: Int }
    if let header = try? decoder.decode(Header.self, from: data), header.schemaVersion > 1 {
      throw InventoryError(message: "The saved cleanup task requires a newer version of BrewPeek.")
    }
    let backup = file.deletingLastPathComponent()
      .appendingPathComponent("pending-removal.invalid-\(UUID().uuidString).json")
    try FileManager.default.moveItem(at: file, to: backup)
    NSLog("Set aside an invalid cleanup record as %@", backup.lastPathComponent)
    return nil
  }

  private static func valid(_ task: RemovalTask) -> Bool {
    let packages = [task.root] + task.dependencies
    return task.schemaVersion == 1 && UUID(uuidString: task.id) != nil
      && ["formula", "cask"].contains(task.root.type)
      && task.dependencies.allSatisfy { $0.type == "formula" }
      && packages.allSatisfy { HomebrewPackageName.isValid($0.fullName) && $0.package.identity.token == $0.name && !$0.current.isEmpty }
      && Set(packages.map(\.package.identity)).count == packages.count
  }
  static func checkUninstall(_ packageID: String, at inventory: URL) throws {
    guard let task = try load(at: inventory), task.root.package.id != packageID else { return }
    throw InventoryError(
      message: "Close this dialog and click Refresh to review the saved cleanup task. "
        + "Finish or discard it before uninstalling another package.")
  }
  static func save(_ task: RemovalTask, at inventory: URL) throws {
    let file = url(for: inventory)
    try FileManager.default.createDirectory(
      at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
    try JSONEncoder().encode(task).write(to: file, options: .atomic)
  }
  static func clear(at inventory: URL, id: String) throws {
    guard let task = try load(at: inventory), task.id == id else {
      throw InventoryError(message: "The saved cleanup task changed. Refresh before continuing.")
    }
    try FileManager.default.removeItem(at: url(for: inventory))
  }
  /// Persistence errors must not replace a completed Homebrew operation's results.
  static func finishPreservingResult(
    _ task: RemovalTask, result: inout Record, at inventory: URL, cleanup: Bool = false
  ) {
    do {
      let pending = try finish(task, result: result, at: inventory)
      result.removeValue(forKey: "recoveryID")
      result.removeValue(forKey: "pendingCleanup")
      if pending {
        result["recoveryID"] = task.id
        result["pendingCleanup"] = (cleanup && result["verified"] as? Bool != true)
          || (result["packages"] as? [Record])?.first?["actualVersion"] as? String == "Not installed"
      }
    } catch {
      // Do not promise that a stale or unreadable task can be retried from this result.
      result.removeValue(forKey: "recoveryID")
      result.removeValue(forKey: "pendingCleanup")
      result["recoveryError"] = "Could not update the saved cleanup task. Refresh to check recovery status.\n"
        + error.localizedDescription
    }
  }
  static func finish(_ task: RemovalTask, result: Record, at inventory: URL) throws -> Bool {
    guard result["verified"] as? Bool == true, let rows = result["packages"] as? [Record] else {
      return true
    }
    let rootGone =
      rows.first(where: { $0["id"] as? String == task.root.package.id })?["actualVersion"]
      as? String == "Not installed"
    var pending = task
    pending.dependencies = task.dependencies.filter { saved in
      guard let row = rows.first(where: { $0["id"] as? String == saved.package.id }) else {
        return true
      }
      return row["actualVersion"] as? String != "Not installed"
        && row["outcome"] as? String != "kept"
    }
    if rootGone && pending.dependencies.isEmpty {
      try clear(at: inventory, id: task.id)
      return false
    }
    try save(pending, at: inventory)
    return true
  }
}
struct CleanupPlan {
  let token = UUID().uuidString
  let task: RemovalTask
  let packages: [UpgradePackage]
  let kept: [Record]
  var fingerprint: [String] {
    packages.map { $0.id + "|" + $0.current.joined(separator: ",") + "|" + $0.receipt }.sorted()
      + kept.map {
        ($0["id"] as? String ?? "") + "|" + ($0["message"] as? String ?? "") + "|"
          + ($0["version"] as? String ?? "")
      }.sorted()
  }
  var record: Record {
    [
      "operation": "cleanup", "token": token, "selectedCount": packages.count,
      "packages": packages.map { p -> Record in
        var row = p.record
        row["action"] = "uninstall"
        row["status"] = "Ready to remove"
        return row
      }, "kept": kept, "rootName": task.root.name,
    ]
  }
}
extension PackageRemoval {
  func checkHomebrewIdle(control: UpgradePreparation) throws {
    let response = try engine.process.inspectMetadata(
      #"""
      require "json"
      busy = Dir.glob((HOMEBREW_LOCKS/"*.lock").to_s).filter_map do |path|
        begin
          File.open(path, "r") do |file|
            if file.flock(File::LOCK_EX | File::LOCK_NB)
              file.flock(File::LOCK_UN)
              nil
            else
              File.basename(path)
            end
          end
        rescue Errno::ENOENT
          nil
        end
      end
      puts JSON.generate({"busy" => busy})
      """#, control: control)
    guard let object = try JSONSerialization.jsonObject(with: Data(response.utf8)) as? Record,
      let busy = object["busy"] as? [String]
    else {
      throw InventoryError(message: "Could not check whether Homebrew is busy. Try again.")
    }
    guard busy.isEmpty else {
      throw InventoryError(
        message: "Another Homebrew task is running. Wait for it to finish, then retry cleanup.")
    }
  }
  func recoveryResult(_ task: RemovalTask, control: UpgradePreparation = UpgradePreparation())
    throws -> Record
  {
    let installed = try engine.installed(control: control).retainingIDs(of: task.packages)
    let rootGone = !installed.contains { $0.id == task.root.package.id }
    let rows = ([task.root] + task.dependencies).map { saved -> Record in
      var row = saved.package.record
      let actual = installed.first { $0.id == saved.package.id }
      row["actualVersion"] = actual?.current.joined(separator: ", ") ?? "Not installed"
      row["outcome"] = actual == nil ? "uninstalled" : "attention"
      row["message"] = actual == nil ? "Uninstalled" : "Still installed. Review before retrying."
      return row
    }
    return [
      "kind": "result", "operation": "uninstall", "packages": rows, "verified": true,
      "details": "Recovered a saved removal task. Current Homebrew registrations checked.",
      "recovered": true, "recoveryID": task.id,
      "pendingCleanup": rootGone
        && rows.dropFirst().contains { $0["actualVersion"] as? String != "Not installed" },
    ]
  }
  func prepareCleanup(_ task: RemovalTask, control: UpgradePreparation = UpgradePreparation())
    throws -> CleanupPlan
  {
    try checkHomebrewIdle(control: control)
    let installed = try engine.installed(control: control).retainingIDs(of: task.packages)
    guard !installed.contains(where: { $0.id == task.root.package.id }) else {
      throw InventoryError(
        message:
          "The selected package is still installed. Retry its uninstall before dependency cleanup.")
    }
    let review = try reviewDependencies(
      of: task.root.package, confirmed: task.dependencies.map(\.package), installed: installed,
      control: control)
    return CleanupPlan(task: task, packages: review.targets, kept: review.kept)
  }
  func executeCleanup(_ plan: CleanupPlan, event: @escaping (Record) -> Void) throws -> Record {
    var log = UpdateLogBuffer()
    let exit: Int32
    if plan.packages.isEmpty {
      exit = 0
    } else {
      event([
        "kind": "progress", "packages": plan.record["packages"]!,
        "states": Dictionary(
          uniqueKeysWithValues: plan.packages.map { ($0.id, "Removing unused dependency…") }),
        "processed": 0,
      ])
      exit = try runUninstall(Self.formulaUninstallArguments(plan.packages), log: &log, event: event)
    }
    event(["kind": "verifying"])
    let installed: [UpgradePackage]
    do { installed = try engine.installed().retainingIDs(of: plan.task.packages) } catch {
      log.append("\n" + error.localizedDescription)
      let rows = ([plan.task.root] + plan.task.dependencies).map { saved -> Record in
        var row = saved.package.record
        row["actualVersion"] = "Unknown"
        row["outcome"] = "attention"
        row["message"] = "Could not verify removal. Retry cleanup to review the current installation."
        return row
      }
      return [
        "kind": "result", "operation": "uninstall", "packages": rows,
        "verified": false, "details": log.text, "exitCode": exit,
      ]
    }
    var root = plan.task.root.package.record
    let actualRoot = installed.first { $0.id == plan.task.root.package.id }
    root["actualVersion"] = actualRoot?.current.joined(separator: ", ") ?? "Not installed"
    root["outcome"] = actualRoot == nil ? "uninstalled" : "attention"
    root["message"] =
      actualRoot == nil
      ? "Uninstalled" : "The package is installed again. Review its current installation."
    let rows: [Record] = plan.task.dependencies.map { saved in
      if let kept = plan.kept.first(where: { $0["id"] as? String == saved.package.id }) {
        return kept
      }
      var row = saved.package.record
      let actual = installed.first { $0.id == saved.package.id }
      row["actualVersion"] = actual?.current.joined(separator: ", ") ?? "Not installed"
      let attempted = plan.packages.contains { $0.id == saved.package.id }
      row["outcome"] = actual == nil ? (attempted && exit != 0 ? "attention" : "uninstalled") : "failed"
      row["message"] = actual == nil
        ? (attempted && exit != 0
          ? "Removed, but Homebrew reported an error. Review activity." : "Uninstalled")
        : "Still installed. Retry cleanup to review it again."
      return row
    }
    return [
      "kind": "result", "operation": "uninstall", "packages": [root] + rows,
      "verified": true, "details": log.text, "exitCode": exit,
    ]
  }
}
