import Foundation
import XCTest
@testable import BrewPeek

/// Regression-checks the product projection and execution path against pinned Homebrew helpers.
/// The upstream Ruby algorithms are pinned; all installed packages and receipts are doubles.
final class RemovalSafetyTests: XCTestCase {
  private func script(_ scenario: String, afterSelection: Bool) throws -> String {
    let selectsFormula = scenario.hasPrefix("renamed-") || ["selected-formula", "malformed-older-runtime",
      "missing-older-runtime", "invalid-selected-type", "invalid-dependent-type"].contains(scenario)
    var request: Record = ["type": selectsFormula ? "formula" : "cask", "name": "remove-me"]
    if scenario.hasPrefix("renamed-") {
      switch scenario {
      case "renamed-reinstalled": request["name"] = "original-lib"
      case "renamed-unrelated": request["name"] = "old-lib"
      default: request["name"] = "fixture/tools/remove-me"
      }
    }
    if scenario == "build-tool" { request = ["type": "formula", "name": "cmake"] }
    if afterSelection {
      request["scope"] = scenario == "outside-scope" || selectsFormula ? ["cmake"]
        : scenario == "chain" ? ["bar", "mid", "cmake"]
        : scenario == "same-external" ? ["vendor/tools/bar", "cmake"] : ["bar", "cmake"]
    }
    let encoded = try JSONSerialization.data(withJSONObject: request).base64EncodedString()
    return PackageRemoval.dependencyScript.replacingOccurrences(of: "PAYLOAD", with: "\"" + encoded + "\"")
  }

  private func project(_ cases: [(String, Bool)], capability: String, reinstalled: Bool = false) throws
    -> (status: Int32, rows: [Record], diagnostic: String)
  {
    let fixture = try XCTUnwrap(Bundle.module.url(forResource: "projection_fixture", withExtension: "rb",
      subdirectory: "Fixtures/HomebrewAutoremove"))
    let workspace = try CoreWorkspace()
    let inputs = try cases.map { name, after in
      [name, after && !reinstalled ? "after" : "before", try script(name, afterSelection: after)]
    }
    try workspace.json("cases.json", inputs)
    let task = Process(), stdout = Pipe(), stderr = Pipe()
    task.executableURL = URL(fileURLWithPath: ProcessInfo.processInfo.environment["BREWPEEK_TEST_RUBY"] ?? "/usr/bin/ruby")
    task.arguments = [fixture.path, "--batch", "-", capability, workspace.url("cases.json").path]
    task.standardOutput = stdout; task.standardError = stderr
    try task.run()
    let output = stdout.fileHandleForReading.readDataToEndOfFile()
    let error = stderr.fileHandleForReading.readDataToEndOfFile()
    task.waitUntilExit()
    let rows = try output.split(separator: 10).map { line in
      try XCTUnwrap(JSONSerialization.jsonObject(with: Data(line)) as? Record)
    }
    return (task.terminationStatus, rows, String(decoding: error, as: UTF8.self))
  }

  private func check(_ scenarios: [String], dependencies: [String] = [], blocked: [String]? = nil,
                     phases: [Bool] = [false, true], capability: String = "supported",
                     file: StaticString = #filePath, line: UInt = #line) throws {
    let cases = scenarios.flatMap { name in phases.map { (name, $0) } }
    let result = try project(cases, capability: capability)
    XCTAssertEqual(result.status, 0, result.diagnostic, file: file, line: line)
    XCTAssertEqual(result.rows.count, cases.count, file: file, line: line)
    for ((scenario, after), row) in zip(cases, result.rows) {
      let context = "\(scenario), after=\(after)"
      XCTAssertEqual(row["dependencies"] as? [String], dependencies, context, file: file, line: line)
      if let blocked {
        XCTAssertEqual(row["blocked"] as? [String], blocked, context, file: file, line: line)
      }
    }
  }

  private func rejection(_ name: String, afterSelection: Bool = false, reinstalled: Bool = false,
                         capability: String = "supported", file: StaticString = #filePath, line: UInt = #line) throws -> String {
    let result = try project([(name, afterSelection)], capability: capability, reinstalled: reinstalled)
    XCTAssertNotEqual(result.status, 0, name, file: file, line: line)
    XCTAssertTrue(result.rows.isEmpty, name, file: file, line: line)
    return result.diagnostic.trimmingCharacters(in: .whitespacesAndNewlines)
  }

  func testKeptSourceBuildDependenciesAreProtected() throws {
    try check(["cask-kept", "pinned", "cleanup-excluded", "outside-scope"])
  }

  func testSafetyPassRepeatsForDependenciesOfNewlyKeptCandidates() throws {
    try check(["chain"])
  }

  func testExistingRuntimeProtectionAndOrdinaryRemovalRemainUnchanged() throws {
    try check(["runtime"])
    try check(["bottle"], dependencies: ["cmake"])
    try check(["unused"], dependencies: ["bar", "cmake"])
  }

  func testDirectInstallInAnyKegProtectsTheFormulaAndItsBuildDependencies() throws {
    try check(["direct-older", "direct-active", "direct-both"], capability: "moved")
    try check(["unused-both"], dependencies: ["bar", "cmake"], capability: "moved")
  }

  func testOnlyRetainedOlderKegsProtectTheirRecordedRuntimeDependencies() throws {
    try check(["older-runtime", "older-runtime-chain"])
    try check(["unused-older-runtime"], dependencies: ["bar", "cmake"])
  }

  func testUnmappedOlderReceiptProtectsOnlyPlausibleCleanupCandidates() throws {
    try check(["missing-source-tap"])
    try check(["unrelated-source-tap"], dependencies: ["cmake"])
  }

  func testCleanupRequiresEveryKegToMatchTheUninstallArgument() throws {
    try check(["mixed-taps", "mixed-active", "split-racks", "missing-tap", "foreign-single"])
    try check(["same-external"], dependencies: ["cmake", "vendor/tools/bar"])
  }

  func testRenamedFormulaIsProtectedAcrossInstalledVersionsAndTaps() throws {
    let same = ["single", "primary", "older", "both", "migrated", "tap-only", "tap-only-older",
                "chain-older", "core-migration", "core-migration-older"]
    let distinct = ["core-collision-older", "other-tap", "other-tap-older", "other-tap-current"]
    try check(same.map { "renamed-" + $0 }, blocked: ["bar"], phases: [false], capability: "moved")
    try check(distinct.map { "renamed-" + $0 }, blocked: [], phases: [false], capability: "moved")
  }

  func testMigratedDependencySurvivesPreviewAndCleanupForAnyRetainedKeg() throws {
    try check(["migrated-primary", "migrated-older", "core-migrated-primary", "core-migrated-older"],
              dependencies: ["bar"])
  }

  func testUnresolvableMigrationStopsRemoval() throws {
    let diagnostic = try rejection("renamed-loop")
    XCTAssertTrue(diagnostic.contains("loop/tools/remove-me"), diagnostic)
  }

  func testFormerNameFromAnotherTapDoesNotProveReinstallation() throws {
    try check(["renamed-unrelated"], phases: [true])
  }

  func testReinstalledFormulaOrCaskStopsThePostRemovalCheck() throws {
    for scenario in ["selected-formula", "renamed-reinstalled", "unused"] {
      let diagnostic = try rejection(scenario, afterSelection: true, reinstalled: true)
      XCTAssertTrue(diagnostic.contains("installed again"), diagnostic)
    }
  }

  func testInvalidDependencyTypeStopsFormulaRemovalWithAnActionableMessage() throws {
    for (scenario, name) in [("invalid-selected-type", "remove-me"), ("invalid-dependent-type", "other")] {
      let diagnostic = try rejection(scenario)
      XCTAssertEqual(diagnostic,
        "Could not verify dependencies. The Homebrew installation record for \(name) is invalid. No packages were removed.")
    }
  }

  func testInvalidCaskDependencyTypeStopsPreviewAndCleanupWithThePackageName() throws {
    for (scenario, name) in [("invalid-cask-dependency", "bar"), ("primary-invalid-type", "other"),
                             ("invalid-pinned-type", "cmake")] {
      for after in [false, true] {
        let diagnostic = try rejection(scenario, afterSelection: after)
        let action = after ? "Dependency cleanup stopped." : "No packages were removed."
        XCTAssertEqual(diagnostic,
          "Could not verify dependencies. The Homebrew installation record for \(name) is invalid. \(action)")
      }
    }
  }

  func testIncompleteReceiptsOnlySuspendCompanionRemoval() throws {
    try check(["malformed-older-runtime", "missing-older-runtime", "trailing-space", "partial-tap",
               "single-trailing-space", "primary-missing-name"], blocked: [])
  }

  func testLegacyPrimaryReceiptUsesHomebrewDependencyFallback() throws {
    try check(["legacy-primary"], dependencies: ["bar"])
  }

  func testUnknownOlderInstallOriginProtectsOnlyThatFormula() throws {
    try check(["unknown-older-origin"], dependencies: ["cmake"])
  }

  func testExplicitlySelectedFormulaIsNotTreatedAsKept() throws {
    try check(["selected-formula"], dependencies: ["cmake"])
  }

  func testUnavailableCaskDependencyDoesNotExpandCleanupOrHideTrustFailures() throws {
    try check(["missing-only"], phases: [false])
    try check(["missing-mixed"], dependencies: ["bar"], phases: [false])
    XCTAssertTrue(try rejection("untrusted").contains("tap trust required"))
  }

  func testSelectedBuildToolIsBlockedWhenHomebrewProvidesBuildDependents() throws {
    try check(["build-tool"], blocked: ["bar"], phases: [false], capability: "moved")
    try check(["build-tool"], blocked: [], phases: [false])
  }

  func testMovedSafetyAPIKeepsRequiredDependenciesAndReturnsUnusedOnes() throws {
    try check(["selected-formula"], dependencies: ["cmake"], blocked: [], capability: "moved")
    try check(["unused"], dependencies: ["bar", "cmake"], capability: "moved")
    try check(["cask-kept", "pinned"], capability: "moved")
  }

  func testExecutionChecksReceiptMatchedScopeBeforeRemovingDependencies() throws {
    let fixture = try XCTUnwrap(Bundle.module.url(forResource: "projection_fixture", withExtension: "rb", subdirectory: "Fixtures/HomebrewAutoremove"))
    for capability in ["supported", "moved", "missing", "broken"] {
      let f = try RemovalFixture(dependencies: true)
      func formula(_ name: String, receipt: Int = 1) -> Record {
        var record = RemovalFixture.dependency(receipt: receipt)
        record["name"] = name; record["full_name"] = name
        return record
      }
      try f.workspace.json("before.json", ["formulae": [formula("bar"), formula("cmake")], "casks": [RemovalFixture.cask(dependencies: true)]])
      try f.workspace.json("before-plan.json", ["dependencies": ["bar", "cmake"], "blocked": [String]()])
      let plan = try f.removal.prepare(key: f.key)
      // bar changed since confirmation and must stay; its build dependency cmake
      // is unchanged. The *actual* Swift execution must narrow the Ruby scope first.
      let remaining: Record = ["formulae": [formula("bar", receipt: 2), formula("cmake")], "casks": [Record]()]
      try f.workspace.json("middle.json", remaining)
      try f.workspace.json("after.json", remaining)
      try f.workspace.write("fixture-path", fixture.path)
      try f.workspace.write("capability", capability)
      let path = f.workspace.url("brew-fixture")
      let script = try String(contentsOf: path, encoding: .utf8)
      let anchor = "if test -f done; then cat after-plan.json; else cat before-plan.json; fi"
      XCTAssertTrue(script.contains(anchor))
      try f.workspace.write("brew-fixture", script.replacingOccurrences(of: anchor, with: #"""
        if test -f done; then
          printf '%s' "$3" > execution-projection.rb
          exec "${BREWPEEK_TEST_RUBY:-/usr/bin/ruby}" "$(cat fixture-path)" unused after "$(cat capability)" "$PWD/execution-projection.rb"
        else cat before-plan.json; fi
        """#))
      let result = try f.removal.execute(plan) { _ in }
      let rows = try XCTUnwrap(result["packages"] as? [Record])
      XCTAssertEqual(rows.first?["outcome"] as? String, "uninstalled")
      XCTAssertFalse(f.workspace.commands.contains { $0.hasPrefix("uninstall --formula") }, capability)
      if capability == "broken" {
        XCTAssertTrue((result["details"] as? String)?.contains("fixture safety API failure") == true)
      } else {
        XCTAssertTrue(rows.dropFirst().allSatisfy { $0["outcome"] as? String == "kept" })
      }
    }
  }

  func testUnavailableSafetyAPIDoesNotFallBackToUnsafeCandidates() throws {
    try check(["unused"], phases: [false], capability: "missing")
  }

  func testSafetyAPIExecutionFailureDoesNotReturnCandidates() throws {
    XCTAssertTrue(try rejection("cask-kept", capability: "broken").contains("fixture safety API failure"))
  }
}
