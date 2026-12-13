import Foundation
import XCTest
@testable import BrewPeek

final class UpgradePreparationTests: XCTestCase {
  func testPinnedExclusionsDoNotBlockOtherSelectedPackages() throws {
    let f = try UpgradeFixture()
    var info = UpgradeFixture.info("1.0",false)
    var formulas = try XCTUnwrap(info["formulae"] as? [Record])
    formulas.append(["name":"pinned","full_name":"pinned","versions":["stable":"2.0"],"installed":[["version":"1.0"]]])
    info["formulae"] = formulas
    try f.workspace.json("before.json",info)
    try f.workspace.json("metadata.json",UpgradeFixture.info("1.0",false))
    try f.workspace.write("targeted","")
    let plan = try f.engine.prepare(keys:["formula:node","formula:pinned"])
    XCTAssertEqual(plan.selected.count,1); XCTAssertEqual(plan.excluded,["pinned"])
  }

  func testPackageIdentityPreservesStoredIDsAndOnlyNormalizesOfficialNamesOfTheSameType() throws {
    let core = try XCTUnwrap(HomebrewPackageName(id: "formula:homebrew/core/demo"))
    let cask = try XCTUnwrap(HomebrewPackageName(id: "cask:demo"))
    XCTAssertEqual(core.id, "formula:homebrew/core/demo")
    XCTAssertEqual(core, .formula("demo"))
    XCTAssertEqual(cask.qualifiedName, "homebrew/cask/demo")
    XCTAssertEqual(HomebrewPackageName(id: "cask:homebrew/cask/demo"), cask)
    let distinct = ["formula:vendor/tools/demo", "cask:vendor/tools/demo", "formula:homebrew/cask/demo"]
      .compactMap { HomebrewPackageName(id: $0) }
    XCTAssertEqual(Set(distinct + [core, .formula("demo"), cask]).count, 5)
    for id in ["formula:vendor/tools", ":formula:demo", "cask:", "formula:demo\n", "unknown:demo"] {
      XCTAssertNil(HomebrewPackageName(id: id), id)
    }
  }

  func testPreviewPrefersExactIdentityAndRejectsAmbiguousShortNames() throws {
    func package(_ name: String, type: String = "formula") -> UpgradePackage {
      UpgradePackage(name: "demo", fullName: name, type: type, current: ["1"], next: "2",
        receipt: "", apps: [], reason: "Selected")
    }
    let core = package("demo"), alpha = package("alpha/tools/demo"), beta = package("beta/tools/demo")
    XCTAssertEqual(try Upgrade.previewMatch("demo", in: [alpha, core])?.id, core.id)
    let qualified = package("homebrew/core/demo")
    XCTAssertEqual(try Upgrade.previewMatch("demo", in: [alpha, qualified])?.id, qualified.id)
    XCTAssertEqual(try Upgrade.previewMatch("beta/tools/demo", in: [alpha, beta])?.id, beta.id)
    XCTAssertThrowsError(try Upgrade.previewMatch("demo", in: [alpha, beta]))
    let commands = try UpgradeTrust.commands([core, package("demo", type: "cask")], preview: true)
    XCTAssertEqual(commands.map { Array($0.arguments.suffix(2)) },
      [["--formula", "homebrew/core/demo"], ["--cask", "homebrew/cask/demo"]])
  }

  func testStoredIdentitySurvivesDifferentOfficialSpellingInMetadata() throws {
    let f = try UpgradeFixture()
    let key = "formula:homebrew/core/node"
    let plan = try f.engine.prepare(keys: [key])
    XCTAssertEqual(plan.selected.map(\.id), [key])
    let result = try f.engine.execute(plan) { _ in }
    let rows = try XCTUnwrap(result["packages"] as? [Record]).filter { $0["name"] as? String == "node" }
    XCTAssertEqual(rows.compactMap { $0["id"] as? String }, [key])
    XCTAssertEqual(rows.first?["outcome"] as? String, "updated")
    XCTAssertThrowsError(try f.engine.prepare(keys: [key, "formula:node"]))
  }

  func testInvalidSelectionsAndEmptyPlansAreRejected() throws {
    let f = try UpgradeFixture()
    for name in ["--help","node;touch /tmp/oops","../node","a/b/c/d",""] { XCTAssertFalse(HomebrewPackageName.isValid(name),name) }
    XCTAssertThrowsError(try f.engine.prepare(keys:["formula:--help"]))
    try f.workspace.write("plan","Warning: node already installed\n")
    XCTAssertThrowsError(try f.engine.prepare(keys:["formula:node"]))
  }

  func testPlanDistinguishesVersionRowsFromCompactCaskNames() throws {
    let text = """
      ==> Would install 2 dependencies for tool:
      sample HEAD-abc (1MB)
      owner/tap/other v2.0
      ==> Would install 2 dependencies for demo:
      foo 7zip
      ==> Would install 2 casks:
      alpha vendor/tap/beta
      """
    XCTAssertEqual(try Upgrade.parsePreview(text).names,
      ["7zip", "alpha", "foo", "owner/tap/other", "sample", "vendor/tap/beta"])
    XCTAssertEqual(try Upgrade.parsePreview("==> Would install 1 dependency:\nsample v2.0").names, ["sample"])
    XCTAssertThrowsError(try Upgrade.parsePreview("==> Would install 2 dependencies for demo:\nsample  v2.0"))
    XCTAssertThrowsError(try Upgrade.parsePreview("==> Would install 2 dependencies:\nsample 1.0"))
    XCTAssertThrowsError(try Upgrade.parsePreview("==> Would install 1 dependency:\nsample 1.0\nextra 2.0"))
  }

  func testPreviewAcceptsLatestHeadAlongsideStableUpgrades() throws {
    let header = "==> Would upgrade 1 outdated package\n"
    let head = "head-formula HEAD-1234567 -> latest HEAD"
    let preview = try Upgrade.parsePreview(header + head)
    XCTAssertEqual(preview.headTargets["head-formula"]?.from, "HEAD-1234567")
    XCTAssertEqual(preview.headTargets["head-formula"]?.to, "latest HEAD")
    XCTAssertThrowsError(try Upgrade.parsePreview(header + head + "\n" + header + "head-formula HEAD-1234567 -> HEAD-1234568"))
    let mixed = "==> Would upgrade 2 outdated packages\n\(head) (1MB)\ntool 3.0 -> 4.0"
    XCTAssertEqual(try Upgrade.parsePreview(mixed).names, ["head-formula", "tool"])
    for row in ["tool 3.0 -> latest stable", "tool HEAD-123 latest HEAD", head + " extra"] {
      XCTAssertThrowsError(try Upgrade.parsePreview(header + row), row)
    }
  }

  func testHomebrewPlanParsingKeepsWarningsAndRejectsTruncationOrErrors() throws {
    XCTAssertEqual(try Upgrade.parsePreview("==> Would upgrade 1 dependent\nssl 2.0 -> 3.0\n").names,["ssl"])
    XCTAssertEqual(try Upgrade.parsePreview("==> Would upgrade 2 outdated packages:\na 1 -> 2\nvendor/tap/b 1 -> 2\n").names,["a","vendor/tap/b"])
    XCTAssertEqual(try Upgrade.parsePreview("==> Would upgrade 2 outdated packages\nnode 1 -> 2\nWarning: a diagnostic\nssl 2 -> 3\n").names,["node","ssl"])
    XCTAssertEqual(try Upgrade.parsePreview("==> Would upgrade 1 requested outdated package\ntarget 1 -> 3\n==> Would `brew cleanup`\nWould remove: /fixture/target/1\n").names,["target"])
    for text in [
      "==> Would upgrade 2 outdated packages\nnode 1 -> 2\nWarning: truncated\n",
      "==> Would upgrade 2 outdated packages\nnode 1 -> 2\nWarning: truncated\n==> Done\n",
      "==> Would upgrade 1 outdated package\nError: failed\nnode 1 -> 2\n",
    ] { XCTAssertThrowsError(try Upgrade.parsePreview(text),text) }
  }

  func testOperationLockRejectsConcurrentOwner() throws {
    let w = try CoreWorkspace()
    try HomebrewOperationLock.withLock(at:w.url("inventory.json")) {
      XCTAssertThrowsError(try HomebrewOperationLock.withLock(at:w.url("inventory.json")) {})
    }
  }

  func testCancellationAndTimeoutStopEveryPreparationPhaseWithoutMutation() throws {
    let w = try CoreWorkspace()
    try w.json("metadata.json",UpgradeFixture.info("1.0",false))
    try w.write("plan","==> Would upgrade 1 requested outdated package\nnode 1.0 -> 2.0\n")
    let brew = try w.brew(#"""
      case "$1 $*" in
        info*--installed*) phase=installed ;;
        info*) phase=metadata ;;
        upgrade*--dry-run*) phase=dry ;;
        *) touch MUTATED; exit 99 ;;
      esac
      if test "$phase" = "$(cat slow-phase)"; then trap '' TERM; exec /bin/sleep 10; fi
      if test "$phase" = dry; then cat plan; else cat metadata.json; fi
      """#)
    let engine = Upgrade(brew:brew)
    for phase in ["installed","dry","metadata"] {
      try w.write("slow-phase",phase)
      for cancel in [false,true] {
        let control = UpgradePreparation(timeout:cancel ? 10:0.25)
        if cancel { DispatchQueue.global().asyncAfter(deadline:.now()+0.25) { control.cancel() } }
        let start = ProcessInfo.processInfo.systemUptime
        XCTAssertThrowsError(try engine.prepare(keys:["formula:node"],control:control)) { error in
          XCTAssertTrue(error.localizedDescription.contains(cancel ? "cancelled":"timed out"),"\(phase): \(error)")
        }
        XCTAssertLessThan(ProcessInfo.processInfo.systemUptime-start,2,phase)
        try HomebrewOperationLock.withLock(at:w.url("inventory.json")) {}
      }
    }
    XCTAssertThrowsError(try engine.homebrew.process.readOnly(["upgrade","node"],control:UpgradePreparation()))
    XCTAssertFalse(FileManager.default.fileExists(atPath:w.url("MUTATED").path))
  }
}
