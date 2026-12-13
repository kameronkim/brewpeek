#if HOMEBREW_COMPATIBILITY
import XCTest
@testable import BrewPeek

// Opt in only on the weekly runner. Ordinary regression tests use fixtures.
final class HomebrewCompatibilityTests: XCTestCase {
  func testInventoryAndUpdates() throws {
    let brew = try Inventory.locateBrew()
    let inventory = Inventory(brew: brew)
    let output = try inventory.run(brew, ["info", "--json=v2", "--installed"])
    let info = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(output.utf8)) as? Record)
    _ = try Inventory.validateInstalledInfo(info)
    let updates = inventory.checkUpdates(refreshMetadata: false)
    XCTAssertEqual(updates.state["status"] as? String, "succeeded")
  }

  func testUpgradePreviewWithHomebrewFormatter() throws {
    let brew = try Inventory.locateBrew()
    let script = """
      require "utils/formatter"
      changes = [
        VersionChange.new(name: "head-formula", old_version: "HEAD-1234567", new_version: "latest HEAD"),
        VersionChange.new(name: "tool", old_version: "3.0", new_version: "4.0", size: "1MB"),
      ]
      puts Formatter.headline("Would upgrade 2 outdated packages:")
      puts Formatter.version_changes(changes)
      """
    let preview = try Inventory(brew: brew).run(brew, ["ruby", "-e", script])
    let parsed = try Upgrade.parsePreview(preview)
    XCTAssertEqual(parsed.names, ["head-formula", "tool"])
    XCTAssertEqual(parsed.headTargets["head-formula"]?.to, "latest HEAD")
  }

  func testLiveRemovalProjectionPreservesDirectKegsAndTheirDependencies() throws {
    let brew = try Inventory.locateBrew()
    let fixture = try XCTUnwrap(Bundle.module.url(forResource: "live_projection", withExtension: "rb",
      subdirectory: "Fixtures/HomebrewAutoremove"))
    let setup = try String(contentsOf: fixture, encoding: .utf8)
    let request: Record = ["type": "cask", "name": "removed",
      "scope": ["mixed", "shared", "fixture/tools/older-runtime", "fixture/tools/core-moved",
                "fixture/tools/unmapped", "unknown-origin", "foreign", "foreign-runtime", "unused"]]
    let payload = try JSONSerialization.data(withJSONObject: request).base64EncodedString()
    let script = PackageRemoval.dependencyScript.replacingOccurrences(of: "PAYLOAD", with: "\"\(payload)\"")
    let output = try Inventory(brew: brew).run(brew, ["ruby", "-e", setup + "\n" + script])
    let result = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(output.utf8)) as? Record)
    XCTAssertEqual(result["dependencies"] as? [String], ["unused"])
    XCTAssertEqual(result["blocked"] as? [String], [])
  }

  func testSecurityReportFormat() throws {
    let brew = try Inventory.locateBrew()
    let inventory = Inventory(brew: brew)
    // Exercise Homebrew's real formatter without submitting installed packages to OSV.
    for (skipped, status) in [("[]", "succeeded"), ("['fixture']", "incomplete")] {
      let script = """
        require "vulns"
        results = Homebrew::Vulns::Scanner::Results.new(
          findings: [], checked: 0, skipped_formulae: \(skipped))
        Homebrew::Vulns::Output.json(results)
        """
      let response = try inventory.runResult(brew, ["ruby", "-e", script])
      XCTAssertEqual(FormulaSecurity.interpret(response)["status"] as? String, status)
    }
  }

  func testRecoveryLockPaths() throws {
    let brew = try Inventory.locateBrew()
    let script = """
      require "lock_file"
      # Recovery scans HOMEBREW_LOCKS/*.lock. Construct paths without acquiring locks.
      [FormulaLock, CaskLock].each do |kind|
        path = kind.new("brewpeek-fixture").path
        raise "unrecognized #{kind} path" unless path.dirname == HOMEBREW_LOCKS && path.basename.fnmatch?("*.lock")
      end
      """
    _ = try Inventory(brew: brew).run(brew, ["ruby", "-e", script])
  }

  func testModernTapProjectionUsesTheCanonicalHomebrewTrustEntry() throws {
    let request = ["formula", "cask"].map { ["id": $0 + ":fixture/tools/demo", "type": $0, "name": "fixture/tools/demo"] }
    let payload = try JSONSerialization.data(withJSONObject: request).base64EncodedString()
    let setup = """
      require "trust"
      require "keg"
      require "cask/caskroom"
      raise "installed keg lookup" unless Keg.respond_to?(:from_rack) && Keg.public_method_defined?(:to_path)
      raise "installed cask lookup" unless Cask::Caskroom.respond_to?(:cask_installed?)
      tap = Tap.fetch("fixture/tools")
      path = HOMEBREW_LIBRARY_PATH/"trust.rb"
      tap.define_singleton_method(:installed?) { true }
      tap.define_singleton_method(:formula_files_by_name) { {"demo" => path} }
      tap.define_singleton_method(:cask_files_by_name) { {"demo" => path} }
      tap.define_singleton_method(:alias_table) { {} }
      tap.define_singleton_method(:formula_renames) { {} }
      tap.define_singleton_method(:remote) { "https://github.com/fixture/homebrew-tools" }
      tap.define_singleton_method(:uses_custom_remote?) { false }
      Homebrew::Trust.define_singleton_method(:trusted_entries) { |type| type == :formula ? ["fixture/tools/demo"] : [] }
      Homebrew::Trust.define_singleton_method(:trusted_tap?) { |_| true }
      Homebrew::Trust.define_singleton_method(:trust!) { |*| raise "unexpected trust change" }
      """
    let projection = UpgradeTrust.script.replacingOccurrences(of: "PAYLOAD", with: "\"\(payload)\"")
    let brew = try Inventory.locateBrew()
    let output = try Inventory(brew: brew).run(brew, ["ruby", "-e", setup + "\n" + projection])
    let rows = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(output.utf8)) as? [Record])
    XCTAssertEqual(rows.compactMap { $0["argument"] as? String }, ["fixture/tools/demo", "fixture/tools/demo"])
    XCTAssertEqual(rows.compactMap { $0["state"] as? String }, ["package", "tap"])
  }

  func testTrustAndCleanupInterfaces() throws {
    let brew = try Inventory.locateBrew()
    let script = """
      require "trust"
      require "cleanup"
      require "utils/autoremove"
      require "installed_dependents"
      raise "trust signature" unless Homebrew::Trust.method(:trusted?).arity == 2
      raise "tap signature" unless Homebrew::Trust.method(:trusted_tap?).arity == 1
      %i[formula_files_by_name cask_files_by_name reference formula_renames cask_renames].each do |name|
        raise "missing Tap##{name}" unless Tap.public_method_defined?(name)
      end
      raise "cleanup signature" unless Homebrew::Cleanup.method(:skip_clean_formula?).arity == 1
      raise "keg cleanup" unless Homebrew::Cleanup.instance_method(:cleanup_keg).arity == 1
      params = Formula.instance_method(:eligible_kegs_for_cleanup).parameters
      raise "keg eligibility" unless params.include?([:key, :quiet])

      if InstalledDependents.respond_to?(:formulae_safe_to_remove)
        raise "build dependents" unless InstalledDependents.method(:find_installed_build_dependents).arity == 1
      end
      """
    _ = try Inventory(brew: brew).run(brew, ["ruby", "-e", script])
  }
}
#endif
