import Cocoa

/// Resolve a selection against the saved inventory. The page never supplies a file URL.
struct FinderRequest {
  let snapshotID: String
  let package: HomebrewPackageName
  let kind: String
  let index: Int

  init?(_ body: Any) {
    guard let request = body as? Record,
      let snapshotID = request["snapshotID"] as? String, !snapshotID.isEmpty,
      let id = request["id"] as? String, let package = HomebrewPackageName(id: id),
      let kind = request["kind"] as? String, ["paths", "apps"].contains(kind),
      let index = request["index"] as? Int, index >= 0
    else { return nil }
    self.snapshotID = snapshotID
    self.package = package
    self.kind = kind
    self.index = index
  }

  func target(in snapshot: Record) -> URL? {
    let group = package.type == "cask" ? "casks" : "formulae"
    guard snapshot["snapshotID"] as? String == snapshotID,
      let packages = snapshot[group] as? [Record],
      let item = packages.first(where: { $0["id"] as? String == package.id })
    else { return nil }
    let path: String
    if kind == "apps" {
      guard group == "casks", let apps = item["apps"] as? [Record], apps.indices.contains(index),
        let app = apps[index]["path"] as? String, app.hasSuffix(".app") else { return nil }
      path = app
    } else {
      guard let paths = item["paths"] as? [String], paths.indices.contains(index) else { return nil }
      path = paths[index]
    }
    var directory: ObjCBool = false
    guard path.hasPrefix("/"), path != "/", !path.contains("\0"),
      !path.split(separator: "/").contains(".."),
      FileManager.default.fileExists(atPath: path, isDirectory: &directory), directory.boolValue
    else { return nil }
    return URL(fileURLWithPath: path, isDirectory: true)
  }
}

extension DesktopApp {
  func revealPackage(_ request: FinderRequest) {
    guard pageReady, hasDisplayedData, !terminating else { return }
    let file = output
    DispatchQueue.global(qos: .userInitiated).async { [weak self] in
      let target = (try? InventoryStore.load(file)).flatMap { request.target(in: $0) }
      DispatchQueue.main.async { [weak self] in
        guard let self, self.pageReady, !self.terminating else { return }
        guard let target else { NSSound.beep(); return }
        NSWorkspace.shared.activateFileViewerSelecting([target])
      }
    }
  }
}
