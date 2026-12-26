import Foundation
import XCTest
@testable import BrewPeek

final class SecuritySessionTests: XCTestCase {
  func testSavingInventoryKeepsCompletedSecurityWithItsSnapshot() throws {
    let workspace = try SecurityWorkspace()
    let snapshot = SecurityFixture.snapshot(check: try SecurityFixture.check("complete-open", status: 1))
    try InventoryStore.save(snapshot, to: workspace.inventory)
    let stored = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: workspace.inventory)) as? Record)
    XCTAssertEqual(try SecurityFixture.canonical(stored["securityCheck"] as! Record),
      try SecurityFixture.canonical(snapshot["securityCheck"] as! Record))
    XCTAssertEqual(stored["snapshotID"] as? String, snapshot["snapshotID"] as? String)
    XCTAssertEqual((try InventoryStore.load(workspace.inventory)["formulae"] as? [Record])?.count,
      (snapshot["formulae"] as? [Record])?.count)
  }

  func testMissingAndInvalidReportsDoNotPreventDisplayingSavedInventory() throws {
    let legacyChecks: [Any?] = [
      nil, ["scope": "formulae", "status": "checking"],
      ["status": "succeeded", "scope": "formulae", "report": [:]] as Record,
      ["status": "succeeded", "scope": "formulae", "report": ["findings": "bad"]],
      "corrupt legacy security",
    ]
    for check in legacyChecks {
      var snapshot = SecurityFixture.snapshot()
      snapshot["securityCheck"] = check
      let loaded = try InventoryStore.decode(SecurityFixture.canonical(snapshot))
      XCTAssertEqual(loaded["snapshotID"] as? String, snapshot["snapshotID"] as? String)
      XCTAssertNil(loaded["securityCheck"])
      let display = InventorySnapshot.display(loaded)
      XCTAssertNil(display["securityCheck"])
    }
  }
}
