import Foundation
import XCTest
@testable import BrewPeek

private final class UpdateFixture {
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
    let brew = try w.brew(#"""
      case "$1" in
        update) test ! -f fail-update ;;
        outdated) test ! -f fail-outdated || exit 1; cat outdated.json ;;
        info) cat info.json ;;
        leaves) echo alpha ;;
        tap) echo vendor/tools ;;
        --prefix|--cellar|--caskroom) echo "$PWD/missing" ;;
        --version) echo 'Homebrew fixture' ;;
        *) exit 99 ;;
      esac
      """#)
    inventory = Inventory(brew: brew)
    try w.write("outdated.json", #"{"formulae":[{"name":"alpha","current_version":"1.0_1","pinned":true},{"name":"vendor/tools/alpha","current_version":"3.0"}],"casks":[{"name":"sample","current_version":"2.0,42"}]}"#)
  }
}

final class UpdateCollectionTests: XCTestCase {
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
    let f = try UpdateFixture(), snapshot = InventoryStore.displaySnapshot(try f.inventory.collect())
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
    func collect() throws -> Record {
      let snapshot = try f.inventory.collect(refreshMetadata: false, installedInfo: info)
      return try InventoryStore.decode(JSONSerialization.data(withJSONObject: snapshot))
    }
    let snapshot = try collect()
    let formula = try XCTUnwrap((snapshot["formulae"] as? [Record])?.first)
    XCTAssertEqual(formula["id"] as? String, "formula:homebrew/core/alpha")
    XCTAssertEqual(formula["availableVersion"] as? String, "1.0_1")
    let casks = try XCTUnwrap(snapshot["casks"] as? [Record])
    XCTAssertEqual(casks.first?["id"] as? String, "cask:vendor/tools/sample")
    XCTAssertTrue(casks.allSatisfy { $0["availableVersion"] as? String == nil })
    try f.workspace.write("outdated.json", #"{"formulae":[],"casks":[{"name":"other/apps/sample","current_version":"2"}]}"#)
    let refreshed = try XCTUnwrap(try collect()["casks"] as? [Record])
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
    let metadata = fixture.workspace.url("missing/sample/.metadata")
    try FileManager.default.createDirectory(at: metadata, withIntermediateDirectories: true)
    let receipt = metadata.appendingPathComponent("INSTALL_RECEIPT.json")
    for (contents, expected) in [("{}", false), ("invalid", false), (#"{"installed_on_request":1}"#, false),
                                 (#"{"installed_on_request":false}"#, false), (#"{"installed_on_request":true}"#, true)] {
      try contents.write(to: receipt, atomically: true, encoding: .utf8)
      XCTAssertEqual(Inventory.directlyRequestedCask("sample", caskroom: fixture.workspace.url("missing").path), expected)
    }
    let casks = try XCTUnwrap(fixture.inventory.collect()["casks"] as? [Record])
    XCTAssertEqual(casks.first { $0["name"] as? String == "sample" }?["direct"] as? Bool, true)
    XCTAssertEqual(casks.first { $0["name"] as? String == "self-updating" }?["direct"] as? Bool, false)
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
