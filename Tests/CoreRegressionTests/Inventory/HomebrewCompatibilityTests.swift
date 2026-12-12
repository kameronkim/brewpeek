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

      # No installed targets and no mutating calls.
      raise "autoremove" unless Utils::Autoremove.removable_formulae([], []).empty?
      InstalledDependents.find_some_installed_dependents([], casks: [], formulae: [])
      safety = [InstalledDependents, Utils::Autoremove].find { |mod| mod.respond_to?(:formulae_safe_to_remove) }
      raise "missing formulae_safe_to_remove" unless safety
      if safety == InstalledDependents
        raise "build dependents" unless InstalledDependents.method(:find_installed_build_dependents).arity == 1
      end
      raise "dependency safety" unless safety.formulae_safe_to_remove([], []).empty?
      """
    _ = try Inventory(brew: brew).run(brew, ["ruby", "-e", script])
  }
}
#endif
