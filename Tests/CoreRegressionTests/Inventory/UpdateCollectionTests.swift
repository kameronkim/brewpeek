import Foundation
import MenuBarKit
import XCTest
@testable import BrewPeek

final class UpdateFixture {
  let workspace: CoreWorkspace
  let inventory: Inventory
  init() throws {
    let w = try CoreWorkspace()
    workspace = w
    try w.json("info.json", ["formulae": [
      ["name": "alpha", "full_name": "alpha", "installed": [["version": "1.0", "installed_on_request": true]], "versions": ["stable": "99.0"]],
      ["name": "alpha", "full_name": "vendor/tools/alpha", "installed": [["version": "1.0"]]],
      ["name": "beta", "full_name": "beta", "installed": [["version": "1.0", "runtime_dependencies": [["full_name": "vendor/tools/alpha"]]]], "versions": ["stable": "2.0"]],
    ], "casks": [
      ["token": "sample", "installed": "1.0", "version": "2.0"],
      ["token": "self-updating", "installed": "1.0", "version": "2.0", "auto_updates": true],
    ]])
    try w.brew(#"""
      case "$1" in
        update) test ! -f fail-update ;;
        outdated) test ! -f fail-outdated || exit 1; cat outdated.json ;;
        info) if test -f change-during-info; then mkdir -p Cellar/other/1; fi; cat info.json ;;
        leaves) echo alpha ;;
        tap) echo vendor/tools ;;
        --prefix) echo "$PWD" ;;
        --cellar) echo "$PWD/Cellar" ;;
        --caskroom) echo "$PWD/Caskroom" ;;
        --version) echo 'Homebrew fixture' ;;
        *) exit 99 ;;
      esac
      """#)
    try FileManager.default.createDirectory(at: w.url("bin"), withIntermediateDirectories: true)
    let brew = try w.executable("bin/brew", #"""
      #!/bin/sh
      exec "\#(w.url("brew-fixture").path)" "$@"
      """#)
    inventory = Inventory(brew: brew)
    try w.write("outdated.json", #"{"formulae":[{"name":"alpha","current_version":"1.0_1","pinned":true},{"name":"vendor/tools/alpha","current_version":"3.0"}],"casks":[{"name":"sample","current_version":"2.0,42"}]}"#)
  }
}

final class UpdateCollectionTests: XCTestCase {
  func testEmbeddedCategoryCatalog() throws {
    let data = Data(PackageResources.PackageCategories_json)
    let catalog = try JSONDecoder().decode(PackageCategory.Catalog.self, from: data)
    XCTAssertGreaterThan(catalog.revision, 0)
    for groups in [catalog.formula, catalog.cask] {
      let names = groups.values.flatMap { $0 }
      XCTAssertEqual(names.count, Set(names).count, "Each token has one category per package type")
    }
    let terms = catalog.keywords.flatMap { $0.terms }.map { $0.lowercased() }
    XCTAssertFalse(terms.contains(""))
    XCTAssertEqual(terms.count, Set(terms).count)
  }

  func testPackageCategoriesRespectTapTypeAndDescriptionPriority() throws {
    let cases = [
      ("formula:homebrew/core/openssl@3", "TLS library", "Security"),
      ("formula:sevenzip", "File archiver", "Compression"),
      ("formula:gh", "Command-line tool", "Version Control"),
      ("formula:python@3.15", "", "Runtime"),
      ("formula:imagemagick@6", "Tools and libraries", "Media"),
      ("formula:imagemagick@beta", "", "Other"),
      ("formula:example/tools/imagemagick@6", "", "Other"),
      ("formula:tool", "Debugger for the Go programming language", "Development"),
      ("formula:tool", "Neural network Go engine", "Other"),
      ("formula:tool", "Build OCI images from packages", "Other"),
      ("formula:tool", "Music library manager", "Media"),
      ("cask:tool", "JDK with the OpenJDK class libraries", "Runtime"),
      ("formula:tool", "Generate compilation database for clang tooling", "Build"),
      ("formula:tool", "Find files with SQL-like queries", "Utility"),
      ("formula:tool", "Relational database client", "Database"),
      ("formula:tool", "Parser generator for the OCaml programming language", "Development"),
      ("formula:tool", "Vulnerability scanner using the OSV database", "Security"),
      ("formula:tool", "Web server with optional SSL support", "Network"),
      ("cask:codex-app", "", "AI"),
      ("formula:example/tools/gh", "Video codec", "Media"),
      ("formula:claude", "Audio library", "Library"),
      ("cask:homebrew/cask/ollama-app", "", "AI"),
      ("cask:vendor/apps/font-demo", "Email client", "Other"),
      ("cask:tool", "Local large language model", "AI"),
      ("formula:tool", "JPEG image compression", "Media"),
      ("formula:archive", "Data compression utility", "Compression"),
      ("formula:custom", "Certificate store", "Security"),
    ]
    for (id, description, expected) in cases {
      let identity = try XCTUnwrap(HomebrewPackageName(id: id))
      XCTAssertEqual(PackageCategory.resolve(identity, description: description), expected, id)
    }
  }

  func testCaskCategoriesFromInstalledAppBundles() throws {
    let fixture = try UpdateFixture()
    let workspace = fixture.workspace
    func app(_ name: String, _ category: Any? = nil) throws -> Record {
      let bundle = workspace.url(name + ".app")
      let contents = bundle.appendingPathComponent("Contents")
      try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
      var plist: Record = ["CFBundleName": name]
      plist["LSApplicationCategoryType"] = category
      try PropertyListSerialization.data(fromPropertyList: plist, format: .binary, options: 0)
        .write(to: contents.appendingPathComponent("Info.plist"))
      return ["app": [name + ".app"], "target": bundle.path]
    }
    let dev = try app("Editor", "public.app-category.developer-tools")
    let video = try app("Video", "public.app-category.video")
    let music = try app("Music", "public.app-category.music")
    let helper = try app("Helper")
    let cases: [(String, [Record], String)] = [
      ("dev", [helper, dev], "Development"),
      ("claude", [dev], "AI"),
      ("font-example", [], "Font"),
      ("utility", [try app("Utility", "public.app-category.utilities")], "Utility"),
      ("office", [try app("Office", "public.app-category.productivity")], "Productivity"),
      ("studio", [video, music], "Media"),
      ("mixed", [dev, video], "Other"),
      ("unclassified", [helper], "Other"),
      ("unknown", [try app("Unknown", "com.example.video")], "Other"),
      ("malformed", [try app("Malformed", 42)], "Other"),
      ("missing", [["app": ["Absent.app"], "target": workspace.url("Absent.app").path]], "Other"),
      ("no-app", [["binary": ["tool"]]], "Other"),
    ]
    let casks: [Record] = cases.map { name, artifacts, _ in
      ["token": name, "installed": "1.0", "artifacts": artifacts]
    }
    let snapshot = try fixture.inventory.collect(
      refreshMetadata: false, installedInfo: ["formulae": [Record](), "casks": casks])
    let rows = try XCTUnwrap(snapshot["casks"] as? [Record])
    XCTAssertEqual(rows.count, cases.count)
    for (name, _, category) in cases {
      let row = try XCTUnwrap(rows.first { $0["name"] as? String == name })
      XCTAssertEqual(row["category"] as? String, category, name)
    }
  }

  func testCaskSizeUsesKiBAndReusesOnlyValidMeasurements() throws {
    let f = try UpdateFixture()
    let app = f.workspace.url("Editor.app")
    let contents = app.appendingPathComponent("Contents")
    let binary = contents.appendingPathComponent("MacOS/Editor")
    try FileManager.default.createDirectory(at: binary.deletingLastPathComponent(), withIntermediateDirectories: true)
    let plist = ["CFBundleExecutable": "Editor", "CFBundleVersion": "1"]
    try PropertyListSerialization.data(fromPropertyList: plist, format: .binary, options: 0)
      .write(to: contents.appendingPathComponent("Info.plist"))
    try Data(repeating: 1, count: 8192).write(to: binary)
    let artifact: Record = ["app": ["Editor.app"], "target": app.path]
    let cask: Record = ["token": "sample", "installed": "1", "artifacts": [artifact]]

    func collect(previous: Record? = nil, force: Bool = false) throws -> Record {
      try f.inventory.collect(refreshMetadata: false, previous: previous,
        invalidatingSizes: force ? ["cask:sample"] : [], installedInfo: ["formulae": [Record](), "casks": [cask]])
    }
    func application(_ snapshot: Record) throws -> Record {
      let row = try XCTUnwrap((snapshot["casks"] as? [Record])?.first)
      return try XCTUnwrap((row["apps"] as? [Record])?.first)
    }

    var first = try collect()
    let installed = try application(first)
    let path = try XCTUnwrap(installed["path"] as? String)
    var cache = try XCTUnwrap(first["sizeCache"] as? Record)
    var entries = try XCTUnwrap(cache["entries"] as? [String: Record])
    let bytes = try XCTUnwrap(entries[path]?["bytes"] as? Int)
    XCTAssertGreaterThan(bytes, 0)
    XCTAssertEqual(installed["kib"] as? Int, bytes / 1024)

    // A distinct cached value makes reuse observable without timing assumptions.
    let marker = 1234567
    entries[path]?["bytes"] = marker * 1024
    cache["entries"] = entries
    first["sizeCache"] = cache
    XCTAssertEqual(try application(collect(previous: first))["kib"] as? Int, marker)
    XCTAssertEqual(try application(collect(previous: first, force: true))["kib"] as? Int, bytes / 1024)

    try Data(repeating: 2, count: 32768).write(to: binary)
    let changed = try application(collect(previous: first))
    XCTAssertNotEqual(try XCTUnwrap(changed["kib"] as? Int), marker)
  }

  func testDeprecationMetadataSurvivesCollectionAndSnapshotStorage() throws {
    let f = try UpdateFixture()
    let info: Record = [
      "formulae": [
        ["name":"old", "installed":[["version":"1"]], "deprecated":true,
          "deprecation_reason":"unsupported", "deprecation_replacement_cask":"new-app"],
        ["name":"current", "installed":[["version":"2"]], "deprecated":false,
          "deprecation_reason":"unmaintained", "deprecation_replacement_formula":"future"],
      ],
      "casks": [["token":"old-app", "installed":"1", "deprecated":true,
        "deprecation_reason":"Moved to another project", "deprecation_replacement_formula":"vendor/tools/new"]],
    ]
    let output = f.workspace.url("inventory.json")
    try InventoryStore.save(f.inventory.collect(installedInfo: info), to: output)
    let saved = try InventoryStore.load(output)
    let formulae = try XCTUnwrap(saved["formulae"] as? [Record])
    XCTAssertEqual(formulae[0]["deprecationReason"] as? String, "unsupported")
    XCTAssertEqual(formulae[0]["replacementCask"] as? String, "new-app")
    XCTAssertNil(formulae[0]["replacementFormula"])
    XCTAssertNil(formulae[1]["deprecationReason"])
    XCTAssertNil(formulae[1]["replacementFormula"])
    let cask = try XCTUnwrap((saved["casks"] as? [Record])?.first)
    XCTAssertEqual(cask["deprecationReason"] as? String, "Moved to another project")
    XCTAssertEqual(cask["replacementFormula"] as? String, "vendor/tools/new")
  }

  func testHomebrewDecisionsKeepTapIdentitiesRevisionsAndCaskExclusions() throws {
    let f = try UpdateFixture(), snapshot = InventorySnapshot.display(try f.inventory.collect())
    let formulas = try XCTUnwrap(snapshot["formulae"] as? [Record])
    let casks = try XCTUnwrap(snapshot["casks"] as? [Record])
    XCTAssertEqual(formulas.count, 3); XCTAssertEqual(casks.count, 2)
    let core = try XCTUnwrap(formulas.first { $0["id"] as? String == "formula:alpha" })
    let tapped = try XCTUnwrap(formulas.first { $0["id"] as? String == "formula:vendor/tools/alpha" })
    let beta = try XCTUnwrap(formulas.first { $0["id"] as? String == "formula:beta" })
    let sample = try XCTUnwrap(casks.first { $0["id"] as? String == "cask:sample" })
    let selfUpdating = try XCTUnwrap(casks.first { $0["id"] as? String == "cask:self-updating" })
    XCTAssertEqual(core["leaf"] as? Bool, true)
    XCTAssertEqual(tapped["leaf"] as? Bool, false)
    XCTAssertEqual(core["usedBy"] as? [[String: String]], [])
    XCTAssertEqual(tapped["usedBy"] as? [[String: String]], [["name": "beta", "id": "formula:beta"]])
    XCTAssertEqual(core["availableVersion"] as? String, "1.0_1")
    XCTAssertEqual(tapped["availableVersion"] as? String, "3.0")
    XCTAssertNil(beta["availableVersion"] as? String)
    XCTAssertEqual(sample["availableVersion"] as? String, "2.0,42")
    XCTAssertNil(selfUpdating["availableVersion"] as? String)
    XCTAssertEqual((snapshot["updateCheck"] as? Record)?["status"] as? String, "succeeded")
    XCTAssertEqual(Array(f.workspace.commands.prefix(3)), ["update --quiet", "outdated --json=v2", "info --json=v2 --installed"])
  }

  func testTapIdentitySurvivesCollectionAndReloadWithoutGuessingBareCaskUpdates() throws {
    let f = try UpdateFixture()
    let info: Record = [
      "formulae": [["name": "alpha", "full_name": "homebrew/core/alpha", "installed": [["version": "1"]]]],
      "casks": [["token": "sample", "tap": "vendor/tools", "installed": "1"],
                ["token": "sample", "full_token": "other/apps/sample", "installed": "1"]]
    ]
    let collected = try f.inventory.collect(refreshMetadata: false, installedInfo: info)
    let snapshot = try InventoryStore.decode(JSONSerialization.data(withJSONObject: collected))
    let formula = try XCTUnwrap((snapshot["formulae"] as? [Record])?.first)
    XCTAssertEqual(formula["id"] as? String, "formula:homebrew/core/alpha")
    XCTAssertEqual(formula["availableVersion"] as? String, "1.0_1")
    let casks = try XCTUnwrap(snapshot["casks"] as? [Record])
    XCTAssertEqual(casks.first?["id"] as? String, "cask:vendor/tools/sample")
    XCTAssertTrue(casks.allSatisfy { $0["availableVersion"] as? String == nil })

    let menu = MenuBar(directory: f.workspace.root)
    let output = f.workspace.url("inventory.json")
    try menu.setEnabled(true)
    try f.workspace.json("info.json", info)
    try f.workspace.write("outdated.json", #"{"formulae":[],"casks":[{"name":"sample","current_version":"2"}]}"#)
    let initial = try f.inventory.generate(output: output)
    XCTAssertEqual(menu.read().count, 0)
    XCTAssertEqual(try f.inventory.checkForMenu(at: output)?.count, 0, "A bare token cannot select either tap")
    try f.workspace.write("outdated.json", #"{"formulae":[],"casks":[{"name":"other/apps/sample","current_version":"2"}]}"#)
    XCTAssertEqual(try f.inventory.checkForMenu(at: output)?.count, 1)
    let latest = try f.inventory.generate(output: output, reusingRecent: true)
    XCTAssertEqual(latest["snapshotID"] as? String, initial["snapshotID"] as? String)
    let refreshed = try XCTUnwrap(latest["casks"] as? [Record])
    XCTAssertEqual(refreshed.compactMap { $0["availableVersion"] as? String == nil ? nil : $0["id"] as? String },
      ["cask:other/apps/sample"])
  }

  func testInconsistentPackageNameOrTapIsRejectedBeforeUse() throws {
    for fullName in ["other/tools/demo", "vendor/tools/unrelated", "demo"] {
      let row: Record = ["name": "demo", "full_name": fullName, "tap": "vendor/tools", "installed": []]
      XCTAssertThrowsError(try Inventory.validateInstalledInfo(["formulae": [row], "casks": []]))
      let cached: Record = ["type": "formula", "name": "demo", "id": "formula:" + fullName,
                            "version": "1", "tap": "vendor/tools"]
      let snapshot: Record = ["formulae": [cached], "casks": [], "taps": [], "environment": ["updated": "now"]]
      XCTAssertThrowsError(try InventoryStore.decode(JSONSerialization.data(withJSONObject: snapshot)))
    }
  }

  func testDirectCaskRequiresAnExplicitInstallationReceipt() throws {
    let fixture = try UpdateFixture()
    let metadata = fixture.workspace.url("Caskroom/sample/.metadata")
    try FileManager.default.createDirectory(at: metadata, withIntermediateDirectories: true)
    let receipt = metadata.appendingPathComponent("INSTALL_RECEIPT.json")
    for (contents, expected) in [("{}", false), ("invalid", false), (#"{"installed_on_request":1}"#, false),
                                 (#"{"installed_on_request":false}"#, false), (#"{"installed_on_request":true}"#, true)] {
      try contents.write(to: receipt, atomically: true, encoding: .utf8)
      XCTAssertEqual(Inventory.directlyRequestedCask("sample", caskroom: fixture.workspace.url("Caskroom").path), expected)
    }
    let casks = try XCTUnwrap(fixture.inventory.collect()["casks"] as? [Record])
    XCTAssertEqual(casks.first { $0["name"] as? String == "sample" }?["direct"] as? Bool, true)
    XCTAssertEqual(casks.first { $0["name"] as? String == "self-updating" }?["direct"] as? Bool, false)
  }

  func testOnlyLaunchCanReuseARecentSuccessfulCheck() throws {
    let f = try UpdateFixture(), output = f.workspace.url("inventory.json")
    let first = try f.inventory.generate(output: output)
    let id = try XCTUnwrap(first["snapshotID"] as? String)
    let check = try XCTUnwrap(first["updateCheck"] as? Record)
    let checked = try XCTUnwrap(ISO8601DateFormatter().date(from: try XCTUnwrap(check["lastSuccessAt"] as? String)))
    let commands = f.workspace.commands
    let saved = try Data(contentsOf: output)
    let launch = try f.inventory.generate(output: output, reusingRecent: true)
    XCTAssertEqual(launch["snapshotID"] as? String, id)
    XCTAssertEqual(f.workspace.commands, commands)
    XCTAssertEqual(try Data(contentsOf: output), saved)
    XCTAssertNil(InventorySnapshot.display(launch)["installationFingerprint"])

    for seconds in [-1, InventoryFreshness.lifetime] {
      XCTAssertFalse(InventoryFreshness.canReuse(launch, brew: f.inventory.brew,
        now: checked.addingTimeInterval(seconds)))
    }
    let manual = try f.inventory.generate(output: output)
    XCTAssertNotEqual(manual["snapshotID"] as? String, id)
    XCTAssertEqual(f.workspace.commands.filter { $0 == "update --quiet" }.count, 2)
  }

  func testExternalChangesInvalidateReuseEvenWhenTheVersionDoesNotChange() throws {
    let f = try UpdateFixture(), w = f.workspace, output = w.url("inventory.json")
    for dir in ["Cellar/alpha/1.0", "Caskroom/sample/.metadata", "var/homebrew/pinned"] {
      try FileManager.default.createDirectory(at: w.url(dir), withIntermediateDirectories: true)
    }
    let receipt = "Cellar/alpha/1.0/INSTALL_RECEIPT.json"
    try w.write(receipt, "{}")
    var latest = try f.inventory.generate(output: output)
    for path in [receipt, "Caskroom/sample/.metadata/INSTALL_RECEIPT.json", "var/homebrew/pinned/alpha"] {
      XCTAssertTrue(InventoryFreshness.canReuse(latest, brew: f.inventory.brew))
      try w.write(path, #"{"installed_on_request":true}"#)
      let next = try f.inventory.generate(output: output, reusingRecent: true)
      XCTAssertNotEqual(next["snapshotID"] as? String, latest["snapshotID"] as? String, path)
      latest = next
    }

    try w.write("change-during-info", "")
    try w.remove("Cellar/alpha/1.0")
    let changed = try f.inventory.generate(output: output, reusingRecent: true)
    XCTAssertNil(changed["installationFingerprint"])
  }

  func testFailedOrPartialRefreshCannotExtendTheLaunchWindow() throws {
    let f = try UpdateFixture(), output = f.workspace.url("inventory.json")
    let first = try f.inventory.generate(output: output)
    let last = try XCTUnwrap((first["updateCheck"] as? Record)?["lastSuccessAt"] as? String)
    let partial = try f.inventory.collect(refreshMetadata: false, previous: first)
    try f.workspace.write("fail-update", "")
    let failed = try f.inventory.generate(output: output)
    for snapshot in [partial, failed] {
      XCTAssertEqual((snapshot["updateCheck"] as? Record)?["lastSuccessAt"] as? String, last)
      XCTAssertFalse(InventoryFreshness.canReuse(snapshot, brew: f.inventory.brew))
    }
    try f.workspace.remove("fail-update")
    let fresh = try f.inventory.generate(output: output, reusingRecent: true)
    XCTAssertTrue(InventoryFreshness.canReuse(fresh, brew: f.inventory.brew))
    _ = try InventoryStore.beginSecurityRecheck(revision: "changed", at: output)
    XCTAssertFalse(InventoryFreshness.canReuse(try InventoryStore.load(output), brew: f.inventory.brew))
  }

  func testSuccessfulEmptyCheckClearsPreviouslySavedAvailability() throws {
    let f = try UpdateFixture(), output = f.workspace.url("inventory.json")
    try InventoryStore.save(f.inventory.collect(), to: output)
    try f.workspace.write("outdated.json", #"{"formulae":[],"casks":[]}"#)
    try f.inventory.generate(output: output)
    let refreshed = try InventoryStore.load(output)
    XCTAssertTrue(try XCTUnwrap(refreshed["formulae"] as? [Record]).allSatisfy { $0["availableVersion"] as? String == nil })
    XCTAssertEqual((refreshed["updateCheck"] as? Record)?["status"] as? String, "succeeded")
  }

  func testCommandFailuresKeepInventoryWithoutUpdateClaims() throws {
    for marker in ["fail-update", "fail-outdated"] {
      let f = try UpdateFixture()
      try f.workspace.write(marker, "")
      let snapshot = try f.inventory.collect()
      XCTAssertEqual((snapshot["updateCheck"] as? Record)?["status"] as? String, "failed", marker)
      let formulas = try XCTUnwrap(snapshot["formulae"] as? [Record])
      XCTAssertEqual(formulas.count, 3)
      XCTAssertTrue(formulas.allSatisfy { $0["availableVersion"] as? String == nil })
    }
  }

  func testMalformedOutdatedResultDoesNotClaimPackagesAreCurrent() throws {
    let f = try UpdateFixture()
    try f.workspace.write("outdated.json", #"{"formulae":[{"name":"alpha"}],"casks":[]}"#)
    XCTAssertEqual((try f.inventory.collect()["updateCheck"] as? Record)?["status"] as? String, "failed")
  }

  func testCancelledInventoryCannotStartCommands() throws {
    let w = try CoreWorkspace(), inventory = Inventory(brew: "/usr/bin/false")
    inventory.cancel()
    XCTAssertThrowsError(try inventory.run("/usr/bin/touch", [w.url("unexpected").path]))
    XCTAssertFalse(FileManager.default.fileExists(atPath: w.url("unexpected").path))
  }

  func testCancellationStopsCommandIgnoringTermination() throws {
    let w = try CoreWorkspace()
    let slow = try w.executable("slow", "#!/bin/sh\ntrap '' TERM\nexec /bin/sleep 10\n")
    let inventory = Inventory(brew: slow)
    DispatchQueue.global().asyncAfter(deadline: .now() + 0.15) { inventory.cancel() }
    let began = ProcessInfo.processInfo.systemUptime
    XCTAssertThrowsError(try inventory.run(slow, []))
    XCTAssertLessThan(ProcessInfo.processInfo.systemUptime - began, 2)
  }
}
