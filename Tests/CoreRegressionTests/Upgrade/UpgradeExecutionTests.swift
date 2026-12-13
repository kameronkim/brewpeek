import Foundation
import XCTest
@testable import BrewPeek

/// Logs are progress hints; receipts determine the result.
final class UpgradeExecutionTests: XCTestCase {
  func testPlanAndExecutionVerifyNewAndDiscoveredDependencies() throws {
    let f = try UpgradeFixture(), plan = try f.engine.prepare(keys:["formula:node"])
    XCTAssertEqual(plan.packages.count,2)
    let ssl = try XCTUnwrap(plan.packages.first { $0.name == "ssl" })
    XCTAssertTrue(ssl.current.isEmpty); XCTAssertEqual(ssl.relationship,"Required by node")
    XCTAssertTrue(try XCTUnwrap(plan.packages.first { $0.name == "node" }).relationship.isEmpty)
    XCTAssertEqual(plan.selected.first?.argument,"homebrew/core/node")
    XCTAssertTrue(f.workspace.commands.contains("upgrade --dry-run --no-ask homebrew/core/node"))
    var events:[Record]=[]
    let rows = try XCTUnwrap(f.engine.execute(plan) { events.append($0) }["packages"] as? [Record])
    XCTAssertEqual(rows.count,3)
    XCTAssertEqual(rows.filter { $0["outcome"] as? String == "installed" }.count,2)
    XCTAssertEqual(rows.first { $0["name"] as? String == "node" }?["outcome"] as? String,"updated")
    XCTAssertTrue(events.contains { ($0["packages"] as? [Record])?.count == 3 })
    XCTAssertTrue(events.contains { event in
      (event["packages"] as? [Record])?.contains { $0["name"] as? String == "extra" && $0["relationship"] as? String == "Required by node" && $0["reason"] as? String == "Detected during execution" } == true
    })
    XCTAssertEqual(rows.first { $0["name"] as? String == "extra" }?["relationship"] as? String,"Required by node")
  }

  func testHeadUpgradeAlongsideStableUsesThePreviewTargetAndInstalledReceipts() throws {
    let f = try UpgradeFixture()
    let oldHead = "HEAD-1234567", newHead = "HEAD-9876543"
    func metadata(stable: Any, receipts: [(String, Any)], node: String = "1.0") -> Record {
      let ssl: Record = [
        "name": "ssl", "versions": ["stable": stable, "head": "HEAD"] as Record,
        "installed": receipts.map { ["version": $0.0, "time": $0.1] as Record },
      ]
      let tool: Record = [
        "name": "node", "versions": ["stable": "2.0"], "installed": [["version": node, "time": node == "1.0" ? 1 : 2] as Record],
      ]
      return ["formulae": [ssl, tool], "casks": []]
    }
    func preview(_ version: String) throws -> UpgradePlan {
      try f.workspace.write("plan", """
        ==> Would upgrade 2 outdated packages:
        node  1.0           -> 2.0
        ssl   \(oldHead)  -> \(version) (1MB)
        """)
      return try f.engine.prepare(keys: ["formula:node", "formula:ssl"])
    }
    let old: [(String, Any)] = [("3.0", 1), (oldHead, 2)]
    try f.workspace.json("before.json", metadata(stable: "4.0", receipts: old))
    let latest = try preview("latest HEAD")
    let exact = try preview(newHead)
    XCTAssertEqual(latest.packages.first { $0.name == "ssl" }?.next, "latest HEAD")
    XCTAssertEqual(exact.packages.first { $0.name == "ssl" }?.next, newHead)
    XCTAssertNotEqual(latest.fingerprint, exact.fingerprint)
    let before = try f.engine.homebrew.installed()
    try f.workspace.write("done", "")
    let cases: [(UpgradePlan, [(String, Any)], String)] = [
      (latest, [(newHead, 3)], "updated"),
      (latest, [(oldHead, 3)], "updated"),
      (latest, [(oldHead, NSNull())], "attention"),
      (latest, [(newHead, NSNull())], "attention"),
      (exact, [(newHead, NSNull())], "attention"),
      (latest, [(oldHead, 1)], "attention"),
      (latest, [(oldHead, 2)], "attention"), // Only the old stable keg was cleaned up.
      (latest, [("4.0", 3), (oldHead, 2)], "attention"),
      (exact, [("HEAD-1111111", 3)], "attention"),
      (exact, [(newHead, 3)], "updated"),
    ]
    for (plan, receipts, expected) in cases {
      try f.workspace.json("after.json", metadata(stable: "4.0", receipts: receipts, node: "2.0"))
      let result = f.engine.verifiedResult(plan: plan, before: before, reportedItems: plan.packages,
        command: UpgradeCommandResult(), quitApps: [])
      let rows = try XCTUnwrap(result["packages"] as? [Record])
      XCTAssertEqual(rows.first { $0["name"] as? String == "ssl" }?["outcome"] as? String, expected, "\(receipts)")
      XCTAssertEqual(rows.first { $0["name"] as? String == "node" }?["outcome"] as? String, "updated")
    }
    // A failed command can leave a new keg directory without an installation receipt.
    var failed = UpgradeCommandResult()
    failed.record(status: 1, output: "interrupted", targets: latest.selected,
      activity: ["formula:ssl"])
    try f.workspace.json("after.json", metadata(stable: "4.0", receipts: [(oldHead, 2), (newHead, NSNull())]))
    let partial = f.engine.verifiedResult(plan: latest, before: before, reportedItems: latest.packages,
      command: failed, quitApps: [])
    let failedRows = try XCTUnwrap(partial["packages"] as? [Record])
    XCTAssertEqual(failedRows.first { $0["name"] as? String == "ssl" }?["outcome"] as? String, "failed")

    try f.workspace.remove("done")
    try f.workspace.json("before.json", metadata(stable: "4.0", receipts: [(newHead, 3)]))
    XCTAssertThrowsError(try preview("latest HEAD"), "Stale dry-run version")
    try f.workspace.json("before.json", metadata(stable: NSNull(), receipts: [(oldHead, 2)]))
    try f.workspace.json("after.json", metadata(stable: NSNull(), receipts: [(newHead, 3)], node: "2.0"))
    let headOnly = try preview("latest HEAD")
    let result = try f.engine.execute(headOnly) { _ in }
    let rows = try XCTUnwrap(result["packages"] as? [Record])
    XCTAssertEqual(rows.first { $0["name"] as? String == "ssl" }?["outcome"] as? String, "updated")
  }

  private typealias Receipts = [(String, Any)]

  private func nodeListing(_ receipts: Receipts, versions: [String: String], fullName: String? = nil) -> Record {
    let installed: [Record] = receipts.map { ["version": $0.0, "time": $0.1] }
    var formula: Record = ["name": "node", "versions": versions, "installed": installed]
    formula["full_name"] = fullName
    return ["formulae": [formula], "casks": []]
  }

  func testFormulaVerificationRequiresANewValidReceiptForTheTarget() throws {
    let f = try UpgradeFixture()
    let head = "HEAD-1234567"
    let versions = ["stable": "2.0", "head": "HEAD"]
    for (version, target) in [(head, "latest HEAD"), ("2.0", "2.0")] {
      let duplicate: Receipts = [(version, 1), (version, 3)]
      let old: Receipts = [(target == "latest HEAD" ? "HEAD-7654321" : "1.0", 1)]
      let cases: [(Receipts, Receipts, Int32, String)] = [
        (duplicate, duplicate, 1, "failed"),
        (duplicate, Array(duplicate.reversed()), 0, "attention"),
        (duplicate, [(version, 2)], 0, "attention"),
        (duplicate, [(version, 4)], 0, "updated"),
        ([(version, NSNull())], [(version, 4)], 0, "updated"),
        ([(version, NSNull()), (version, 4)], [(version, 4)], 0, "attention"),
        (old, old + [(version, NSNull())], 1, "failed"),
        (old, [(version, 0)], 0, "attention"),
        (old, [(version, true)], 1, "failed"),
        (old, [(version, 2)], 1, "updated"), // A later operation in the batch failed.
      ]
      for (initial, final, status, expected) in cases {
        let before = HomebrewPackages.packages(try Inventory.validateInstalledInfo(nodeListing(initial, versions: versions)))
        var package = try XCTUnwrap(before.first)
        package.next = target
        if target == "latest HEAD" { package.headPreview = (from: initial.first?.0, to: target) }
        let plan = UpgradePlan(selected: [package], packages: [package], excluded: [])
        try f.workspace.json("before.json", nodeListing(final, versions: versions))
        var command = UpgradeCommandResult()
        command.record(status: status, output: "", targets: [package], activity: [package.id])
        let result = f.engine.verifiedResult(plan: plan, before: before, reportedItems: plan.packages,
          command: command, quitApps: [])
        let rows = try XCTUnwrap(result["packages"] as? [Record])
        XCTAssertEqual(rows.first?["outcome"] as? String, expected, "\(initial) -> \(final)")
      }
    }
  }

  func testInstallationEvidenceMustBeNewerThanBothSnapshotsAcrossOfficialNames() throws {
    let f = try UpgradeFixture()
    func listing(_ name: String, time: Int) -> Record {
      nodeListing([("2", time)], versions: ["stable": "2"], fullName: name)
    }
    func packages(_ name: String, time: Int) throws -> [UpgradePackage] {
      HomebrewPackages.packages(try Inventory.validateInstalledInfo(listing(name, time: time)))
    }
    let short = "node", qualified = "homebrew/core/node"
    let planned = try packages(short, time: 100)
    let plan = UpgradePlan(selected: planned, packages: planned, excluded: [])
    var command = UpgradeCommandResult()
    command.record(status: 1, output: "", targets: planned, activity: ["formula:node"])
    let cases: [([UpgradePackage], String, Int, String)] = [
      ([], short, 100, "failed"),
      (try packages(qualified, time: 100), short, 100, "failed"),
      (try packages(short, time: 100), qualified, 100, "failed"),
      (try packages(qualified, time: 90), short, 95, "failed"),
      (try packages(short, time: 120), qualified, 110, "failed"),
      (try packages(short, time: 120), qualified, 130, "updated"),
    ]
    for (before, name, time, expected) in cases {
      try f.workspace.json("before.json", listing(name, time: time))
      let result = f.engine.verifiedResult(plan: plan, before: before, reportedItems: planned,
        command: command, quitApps: [])
      let rows = try XCTUnwrap(result["packages"] as? [Record])
      XCTAssertEqual(rows.compactMap { $0["id"] as? String }, ["formula:node"])
      XCTAssertEqual(rows.first?["outcome"] as? String, expected, "\(name) @ \(time)")
    }
  }

  func testHeadRevisionPreviewAllowsOnlyFreshCommitsAtTheExpectedRevision() throws {
    let f = try UpgradeFixture()
    let old = "HEAD-1234567", retained = "HEAD-2345678_1", new = "HEAD-3456789"
    func preview(from: String? = nil, to: String) throws -> UpgradePlan {
      let source = from.map { $0 + " -> " } ?? ""
      try f.workspace.write("plan", "==> Would upgrade 1 outdated package:\nnode \(source)\(to)\n")
      return try f.engine.prepare(keys: ["formula:node"])
    }
    try f.workspace.json("before.json", nodeListing([(old, 2), (retained, 1)], versions: ["head": "HEAD"]))
    let before = try f.engine.homebrew.installed()
    let latest = try preview(from: old, to: "latest HEAD")
    let latestRevision = try preview(from: retained, to: "latest HEAD")
    let revision = try preview(from: old, to: old + "_1")
    let explicit = try preview(from: retained, to: old + "_1")
    let reset = try preview(from: retained, to: "HEAD-2345678")
    // Without an opt link Homebrew omits the old version and may display its commit.
    let compact = try preview(to: old)
    let compactRevision = try preview(to: old + "_1")
    let compactExact = try preview(to: "HEAD-7654321")
    let bare = try preview(to: "HEAD_1")
    XCTAssertNotEqual(revision.fingerprint, explicit.fingerprint)
    try f.workspace.write("done", "")
    let cases: [(UpgradePlan, String, Int, String)] = [
      (latest, new, 3, "updated"),
      (latest, new + "_1", 3, "attention"),
      (latestRevision, new + "_1", 3, "updated"),
      (latestRevision, new + "_2", 3, "attention"),
      (latestRevision, new, 3, "attention"),
      (revision, new + "_1", 3, "updated"),
      (revision, old + "_1", 3, "updated"),
      (revision, new + "_2", 3, "attention"),
      (revision, retained, 1, "attention"),
      (revision, "HEAD_1", 3, "attention"),
      (explicit, new + "_1", 3, "attention"),
      (reset, new, 3, "updated"),
      (reset, new + "_1", 3, "attention"),
      (compact, new, 3, "updated"),
      (compact, old, 2, "attention"),
      (compactRevision, new + "_1", 3, "updated"),
      (compactRevision, new, 3, "attention"),
      (bare, new + "_1", 3, "updated"),
      (bare, new, 3, "attention"),
      (compactExact, new, 3, "attention"),
      (compactExact, "HEAD-7654321", 3, "updated"),
    ]
    for (plan, version, time, expected) in cases {
      try f.workspace.json("after.json", nodeListing([(version, time)], versions: ["head": "HEAD"]))
      let result = f.engine.verifiedResult(plan: plan, before: before, reportedItems: plan.packages,
        command: UpgradeCommandResult(), quitApps: [])
      let row = try XCTUnwrap((result["packages"] as? [Record])?.first)
      XCTAssertEqual(row["outcome"] as? String, expected, "\(plan.packages[0].next) vs \(version)")
    }
  }

  func testNonzeroExitRetainsVerifiedPartialSuccess() throws {
    let f = try UpgradeFixture(), plan = try f.engine.prepare(keys:["formula:node"])
    try f.workspace.write("fail","")
    try f.workspace.json("after.json",UpgradeFixture.info("1.0",true))
    let rows = try XCTUnwrap(f.engine.execute(plan) { _ in }["packages"] as? [Record])
    XCTAssertEqual(rows.first { $0["name"] as? String == "node" }?["outcome"] as? String,"failed")
    XCTAssertEqual(rows.first { $0["name"] as? String == "ssl" }?["outcome"] as? String,"installed")
  }

  func testAuthenticationMessagesRequireAnExplicitDiagnostic() throws {
    let f = try UpgradeFixture(), plan = try f.engine.prepare(keys: ["formula:node"])
    let node = try XCTUnwrap(plan.packages.first { $0.name == "node" })
    for (log, outcome, message) in [
      ("Downloading 1password-cli: connection timed out", "failed", "Update failed. Review activity."),
      ("sudo: a password is required", "attention", "Administrator authentication did not complete. Review activity and retry."),
      (BrewProcess.authenticationCancelledLine, "attention", "Authentication cancelled. Retry when ready."),
    ] {
      var command = UpgradeCommandResult()
      command.record(status: 1, output: log, targets: [node], activity: [node.id])
      let result = f.engine.verifiedResult(plan: plan, before: [node], reportedItems: [node],
        command: command, quitApps: [])
      let row = try XCTUnwrap((result["packages"] as? [Record])?.first)
      XCTAssertEqual(row["outcome"] as? String, outcome, log)
      XCTAssertEqual(row["message"] as? String, message, log)
    }
    var shared = UpgradeCommandResult()
    shared.record(status: 1, output: BrewProcess.authenticationCancelledLine, targets: plan.packages)
    XCTAssertTrue(shared.authenticationByID.isEmpty)
    XCTAssertTrue(shared.warning.contains("Authentication cancelled"))
  }

  func testAuthenticationFromCaskBatchDoesNotOverrideFormulaFailure() throws {
    let w = try CoreWorkspace()
    try w.json("info.json", [
      "formulae": [["name": "demo", "installed": [["version": "1"]]]],
      "casks": [["token": "demo", "installed": "1"]],
    ])
    let brew = try w.brew(#"""
      case "$1" in
        --caskroom) pwd ;;
        info) cat info.json ;;
        upgrade)
          case "$*" in
            *--formula*)
              echo '==> Upgrading homebrew/core/demo'
              echo 'Installing demo dependency: helper (2)'
              if test -f formula-ok; then exit 0; fi
              echo 'download timed out' ;;
            *--cask*) echo 'sudo: a password is required' ;;
            *) exit 99 ;;
          esac
          exit 1 ;;
        *) exit 99 ;;
      esac
      """#)
    let engine = Upgrade(brew: brew)
    let packages = ["formula", "cask"].map {
      UpgradePackage(name: "demo", fullName: "demo", type: $0, current: ["1"],
        next: "2", receipt: "", apps: [], reason: "Selected")
    }
    let plan = UpgradePlan(selected: packages, packages: packages, excluded: [])
    let rows = try XCTUnwrap(engine.execute(plan) { _ in }["packages"] as? [Record])
    XCTAssertEqual(rows.first { $0["type"] as? String == "formula" }?["outcome"] as? String, "failed")
    XCTAssertEqual(rows.first { $0["type"] as? String == "cask" }?["message"] as? String,
      "Administrator authentication did not complete. Review activity and retry.")
    XCTAssertEqual(rows.first { $0["id"] as? String == "formula:helper" }?["outcome"] as? String, "failed")
    try w.write("formula-ok", "")
    let retried = try XCTUnwrap(engine.execute(plan) { _ in }["packages"] as? [Record])
    XCTAssertEqual(retried.first { $0["id"] as? String == "formula:helper" }?["outcome"] as? String, "attention")
  }

  func testMixedFormulaAndCompoundCaskVersionsRequireChangedInstallation() throws {
    let w = try CoreWorkspace()
    let bundle = w.url("Sample.app"), contents = bundle.appendingPathComponent("Contents")
    try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
    let bundleID = "test.brewpeek.sample"
    try PropertyListSerialization.data(
      fromPropertyList: ["CFBundlePackageType": "APPL", "CFBundleIdentifier": bundleID],
      format: .binary, options: 0).write(to: contents.appendingPathComponent("Info.plist"))
    let closed = QuitCaskApp(packageID: "cask:sample-app", path: bundle.path, bundleID: bundleID)
    let wrongTap = QuitCaskApp(packageID: "cask:other/tap/sample-app", path: bundle.path, bundleID: bundleID)
    let replaced = QuitCaskApp(packageID: closed.packageID, path: bundle.path, bundleID: "test.other.app")
    func mixed(_ updated:Bool)->Record {
      ["formulae":[["name":"node","full_name":"node","versions":["stable":"2.0"],"installed":[["version":updated ? "2.0":"1.0","time":updated ? 2:1] as Record]]],
       "casks":[["token":"sample-app","full_token":"sample-app","version":"2.0,abcdef1234567890","installed":updated ? "2.0,abcdef1234567890":"1.0,oldbuild","artifacts":[["app":["Sample.app"],"target":bundle.path]]]]]
    }
    try w.json("before.json",mixed(false)); try w.json("after.json",mixed(true))
    try w.write("plan","==> Would upgrade 2 outdated packages\nnode 1.0 -> 2.0\nsample-app 1.0,oldbuild -> 2.0,abcdef1234567890\n")
    let brew = try w.brew(#"""
      case "$1" in
        --caskroom) pwd ;;
        info) if test -f done; then cat after.json; else cat before.json; fi ;;
        upgrade) case "$*" in *--dry-run*) cat plan ;; *) echo '==> Upgrading node'; echo '==> Upgrading sample-app'; touch done ;; esac ;;
        *) exit 99 ;;
      esac
      """#)
    let engine = Upgrade(brew:brew), plan = try engine.prepare(keys:["formula:node","cask:sample-app"])
    XCTAssertEqual(plan.packages.count,2)
    XCTAssertTrue(plan.selected.contains { $0.argument == "homebrew/cask/sample-app" })
    let result = try engine.execute(plan, quitApps: [closed, wrongTap, replaced]) { _ in }
    let targets = try XCTUnwrap(result["reopenApps"] as? [String: Record])
    XCTAssertEqual(targets.count, 1)
    XCTAssertEqual(targets.values.first?["packageID"] as? String, closed.packageID)
    XCTAssertEqual(targets.values.first?["path"] as? String, bundle.path)
    let rows = try XCTUnwrap(result["packages"] as? [Record])
    XCTAssertTrue(rows.allSatisfy { $0["outcome"] as? String == "updated" })
    XCTAssertEqual(rows.first { $0["id"] as? String == "cask:sample-app" }?["actualVersion"] as? String,"2.0,abcdef1234567890")
    try w.remove("done"); try w.json("after.json",mixed(false))
    let second = try engine.execute(plan, quitApps: [closed]) { _ in }
    XCTAssertNil(second["reopenApps"])
    let unchanged = try XCTUnwrap(second["packages"] as? [Record])
    XCTAssertTrue(unchanged.allSatisfy { $0["outcome"] as? String == "attention" })
  }
}
