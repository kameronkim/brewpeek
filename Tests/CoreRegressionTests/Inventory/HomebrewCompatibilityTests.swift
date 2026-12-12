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

  func testTrustAndCleanupInterfaces() throws {
    let brew = try Inventory.locateBrew()
    let script = """
      require "trust"
      require "cleanup"
      require "utils/autoremove"
      require "installed_dependents"
      raise "trust signature" unless Homebrew::Trust.method(:trusted?).arity == 2
      raise "tap signature" unless Homebrew::Trust.method(:trusted_tap?).arity == 1
      raise "cleanup signature" unless Homebrew::Cleanup.method(:skip_clean_formula?).arity == 1
      raise "keg cleanup" unless Homebrew::Cleanup.instance_method(:cleanup_keg).arity == 1
      params = Formula.instance_method(:eligible_kegs_for_cleanup).parameters
      raise "keg eligibility" unless params.include?([:key, :quiet])

      # No installed targets and no mutating calls.
      raise "autoremove" unless Utils::Autoremove.removable_formulae([], []).empty?
      InstalledDependents.find_some_installed_dependents([], casks: [], formulae: [])
      owner = if Utils::Autoremove.respond_to?(:formulae_safe_to_remove)
        Utils::Autoremove
      else
        InstalledDependents
      end
      raise "dependency safety" unless owner.formulae_safe_to_remove([], []).empty?
      puts owner.name
      """
    let output = try Inventory(brew: brew).run(brew, ["ruby", "-e", script])
    if output.contains("InstalledDependents") {
      print("::warning::Homebrew moved formulae_safe_to_remove to InstalledDependents. Review optional dependency removal.")
    }
  }
}
#endif
