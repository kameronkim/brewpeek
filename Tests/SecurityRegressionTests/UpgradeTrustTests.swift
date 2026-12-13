import Foundation
import XCTest
@testable import BrewPeek

final class UpgradeTrustTests: XCTestCase {
  func testTapAndPackageTrustPreviewUseExactPathsWithoutTrustWrites() throws {
    for state in ["tap","package"] {
      let f = try TrustTestFixture(state:state)
      let before = try Data(contentsOf:f.workspace.root.appendingPathComponent("states"))
      let plan = try Upgrade(brew:f.brew).prepare(keys:f.keys)
      XCTAssertEqual(plan.selected.count,2)
      XCTAssertTrue(f.commands.contains(["info", "--json=v2", "--cask", "vendor/tools/app"]))
      XCTAssertTrue(plan.selected.allSatisfy { $0.upgradeArgument.hasPrefix(f.workspace.root.path) })
      XCTAssertEqual(try Data(contentsOf:f.workspace.root.appendingPathComponent("states")),before)
      XCTAssertFalse(FileManager.default.fileExists(atPath:f.workspace.root.appendingPathComponent("implicit-write").path))
      let commands = try UpgradeTrust.commands(plan.selected,preview:true)
      XCTAssertEqual(commands.count,2)
      XCTAssertTrue(try XCTUnwrap(commands.first).arguments.contains("--formula"))
      XCTAssertTrue(try XCTUnwrap(commands.last).arguments.contains("--cask"))
      XCTAssertTrue(try UpgradeTrust.commands(plan.selected,preview:false).allSatisfy { !$0.arguments.contains("--dry-run") })
    }
  }

  func testModernTapTrustNeedsExplicitItemConsentBeforeNamedUpgrade() throws {
    let f = try TrustTestFixture(state: "tap")
    try f.workspace.write("named", "")
    let trust = try f.requiredPlan()
    XCTAssertEqual(trust.targets.map(\.state), ["tap", "tap"])
    XCTAssertTrue(f.writes.isEmpty)
    XCTAssertFalse(f.commands.contains { $0.first == "upgrade" })
    f.approve(trust)
    try f.wait { if case .update? = f.app.operation.plan { return true }; return false }
    XCTAssertEqual(f.writes, f.keys)
    XCTAssertEqual(f.commands.filter { $0.first == "upgrade" }, [
      ["upgrade", "--dry-run", "--no-ask", "--formula", "vendor/tools/alpha"],
      ["upgrade", "--dry-run", "--no-ask", "--cask", "vendor/tools/app"],
    ])
    f.app.handleUpdate(["action":"cancel"])
    XCTAssertFalse(FileManager.default.fileExists(atPath: f.workspace.root.appendingPathComponent("implicit-write").path))
  }

  func testModernPreviewAndExecutionRequireMatchingInspectedTargets() throws {
    let f = try TrustTestFixture(state: "package")
    try f.workspace.write("named", "")
    try f.workspace.write("execute-fixture", "")
    let engine = Upgrade(brew: f.brew)
    let plan = try engine.prepare(keys: f.keys)
    var wrong = plan.selected[0]
    wrong.upgradeTrust = plan.selected[1].upgradeTrust
    XCTAssertThrowsError(try UpgradeTrust.commands([wrong], preview: true))
    let execution = try UpgradeTrust.commands(plan.selected, preview: false)
    XCTAssertThrowsError(try engine.homebrew.process.previewUpgrade(execution[0], control: UpgradePreparation()))
    let result = try engine.execute(plan) { _ in }
    XCTAssertEqual(result["exitCode"] as? Int32, 0)
    XCTAssertEqual(f.commands.filter { $0.first == "upgrade" && !$0.contains("--dry-run") }, [
      ["upgrade", "--no-ask", "--formula", "vendor/tools/alpha"],
      ["upgrade", "--no-ask", "--cask", "vendor/tools/app"],
    ])
    XCTAssertTrue(f.writes.isEmpty)
  }

  func testOnePreviewRowCannotAdmitBothSameNameFormulae() throws {
    let f = try TrustTestFixture(state: "package")
    try f.workspace.write("packages", #"[{"type":"formula","name":"alpha","full":"alpha"},{"type":"formula","name":"alpha","full":"vendor/tools/alpha"}]"#)
    try f.workspace.write("preview-output", "==> Would upgrade 1 outdated package:\nalpha 1 -> 2")
    let plan = try Upgrade(brew: f.brew).prepare(keys: ["formula:alpha", "formula:vendor/tools/alpha"])
    XCTAssertEqual(plan.packages.map(\.id), ["formula:alpha"])
    XCTAssertEqual(plan.selected.map(\.id), ["formula:alpha"])
    XCTAssertEqual(plan.excluded, ["vendor/tools/alpha (formula)"])
    XCTAssertTrue(f.commands.contains(["info", "--json=v2", "homebrew/core/alpha"]))
    XCTAssertThrowsError(try Upgrade(brew: f.brew).prepare(keys: ["formula:vendor/tools/alpha"])) { error in
      XCTAssertTrue(error.localizedDescription.contains("excluded the selected packages"))
    }
  }

  func testSameTapAndNameKeepTheirFormulaAndCaskPreviewBatches() throws {
    let f = try TrustTestFixture(state: "package")
    try f.workspace.write("packages", #"[{"type":"formula","name":"alpha","full":"vendor/tools/alpha"},{"type":"cask","name":"alpha","full":"vendor/tools/alpha"}]"#)
    try f.workspace.write("states", #"{"formula:vendor/tools/alpha":"package","cask:vendor/tools/alpha":"package"}"#)
    let keys = ["formula:vendor/tools/alpha", "cask:vendor/tools/alpha"]
    let plan = try Upgrade(brew: f.brew).prepare(keys: keys)
    XCTAssertEqual(plan.selected.map(\.id), keys)
    let caskOnly = try Upgrade(brew: f.brew).prepare(keys: [keys[1]])
    XCTAssertEqual(caskOnly.packages.map(\.id), [keys[1]])
    for flag in ["--formula", "--cask"] {
      XCTAssertTrue(f.commands.contains(["info", "--json=v2", flag, "vendor/tools/alpha"]))
    }
  }

  func testSeparateFormulaAndCaskBatchesVerifyActualSuccessAndPartialFailure() throws {
    for partial in [false,true] {
      let f = try TrustTestFixture(state:"package")
      try f.workspace.write("execute-fixture","")
      if partial { try f.workspace.write("fail-cask","") }
      let engine = Upgrade(brew:f.brew), plan = try engine.prepare(keys:f.keys)
      let result = try engine.execute(plan) { _ in }
      let rows = try XCTUnwrap(result["packages"] as? [Record])
      XCTAssertEqual(result["exitCode"] as? Int32,partial ? 42:0)
      XCTAssertEqual(rows.first { $0["id"] as? String == f.keys.first }?["outcome"] as? String,"updated")
      XCTAssertEqual(rows.first { $0["id"] as? String == f.keys.last }?["outcome"] as? String,partial ? "skipped":"updated")
    }
  }

  func testOfficialTapsRemainImplicitAndUnsafePreviewNeverExecutes() throws {
    let f = try TrustTestFixture()
    let official = try UpgradeTrust.inspect(["formula:alpha","cask:app"],process:BrewProcess(brew:f.brew),control:UpgradePreparation())
    XCTAssertTrue(official.allSatisfy { $0.state == "official" })
    XCTAssertTrue(f.commands.isEmpty)
    XCTAssertThrowsError(try BrewProcess(brew:f.brew).readOnly(["upgrade","--dry-run","vendor/tools/alpha"],control:UpgradePreparation()))
    XCTAssertTrue(f.commands.isEmpty)
  }

  func testUntrustedPackagesRequireDedicatedConsentAndCancelCannotWrite() throws {
    let f = try TrustTestFixture(), plan = try f.requiredPlan()
    let before = try Data(contentsOf:f.workspace.root.appendingPathComponent("states"))
    XCTAssertTrue(f.commands.allSatisfy { $0.first == "ruby" })
    f.app.operation.plan = .trust(plan)
    f.app.handleUpdate(["action":"startTrust","token":"wrong","requestID":"bad"])
    XCTAssertTrue(f.writes.isEmpty)
    f.app.handleUpdate(["action":"cancel"])
    XCTAssertFalse(f.app.operation.hasPlan); XCTAssertTrue(f.writes.isEmpty)
    XCTAssertEqual(try Data(contentsOf:f.workspace.root.appendingPathComponent("states")),before)
  }

  func testApprovedTrustReturnsToSeparateUpdateConfirmationWithoutUpdating() throws {
    let f = try TrustTestFixture(), plan = try f.requiredPlan()
    f.approve(plan)
    try f.wait { if case .update? = f.app.operation.plan { return true }; return false }
    XCTAssertEqual(f.writes.count,2)
    XCTAssertFalse(FileManager.default.fileExists(atPath:f.workspace.root.appendingPathComponent("implicit-write").path))
    XCTAssertFalse(f.commands.contains { $0.first == "upgrade" && !$0.contains("--dry-run") })
    f.app.handleUpdate(["action":"cancel"])
  }

  func testMissingInstallationBlocksTheWholeTrustBatchBeforeWrites() throws {
    let f = try TrustTestFixture(), plan = try f.requiredPlan()
    try f.workspace.write("missing", try XCTUnwrap(f.keys.last))
    f.approve(plan)
    try f.wait { f.app.operation.requestID == nil || !f.writes.isEmpty }
    XCTAssertTrue(f.writes.isEmpty)
    XCTAssertFalse(f.commands.contains { $0.first == "upgrade" })
    XCTAssertEqual(f.scans, 0)
    XCTAssertThrowsError(try Upgrade(brew: f.brew).prepare(keys: f.keys)) { error in
      XCTAssertFalse(error is UpgradeTrustRequired)
      XCTAssertTrue(error.localizedDescription.contains("vendor/tools/app"))
    }
  }

  func testChangedTapReferenceRequiresNewConsentBeforeAnyTrustWrite() throws {
    let f = try TrustTestFixture(), plan = try f.requiredPlan()
    try f.workspace.write("reference","https://changed.example/tap")
    f.approve(plan,request:"changed-source")
    try f.wait { if case .trust(let changed)? = f.app.operation.plan { return changed.token != plan.token }; return false }
    XCTAssertTrue(f.writes.isEmpty)
    f.app.handleUpdate(["action":"cancel"])
  }

  func testCancellationDuringTrustRecheckCannotSaveTrust() throws {
    let f = try TrustTestFixture(), plan = try f.requiredPlan()
    try f.workspace.write("slow-inspect","")
    f.approve(plan,request:"cancel-during-recheck")
    f.app.handleUpdate(["action":"cancel"])
    try f.wait { f.app.operation.phase == .idle }
    XCTAssertFalse(f.app.operation.hasPlan); XCTAssertTrue(f.writes.isEmpty)
  }
}
