import Foundation
import XCTest
@testable import BrewPeek

final class SecuritySessionTests: XCTestCase {
  func testSavingInventoryOmitsSessionSecurityAndKeepsOtherData() throws {
    let workspace = try SecurityWorkspace()
    let snapshot = SecurityFixture.snapshot(check: try SecurityFixture.check("complete-open", status: 1))
    try InventoryStore.save(snapshot, to: workspace.inventory)
    let stored = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: workspace.inventory)) as? Record)
    XCTAssertNil(stored["securityCheck"])
    XCTAssertEqual(stored["snapshotID"] as? String, snapshot["snapshotID"] as? String)
    XCTAssertEqual((try InventoryStore.load(workspace.inventory)["formulae"] as? [Record])?.count,
      (snapshot["formulae"] as? [Record])?.count)
  }

  func testLegacyReportIsDiscardedAndDisplayStartsWithChecking() throws {
    let legacyChecks: [Any?] = [
      nil, try SecurityFixture.check("complete-open", status: 1),
      ["status": "succeeded", "scope": "formulae", "report": ["findings": "bad"]],
      "corrupt legacy security",
    ]
    for check in legacyChecks {
      var snapshot = SecurityFixture.snapshot()
      snapshot["securityCheck"] = check
      let loaded = try InventoryStore.decode(SecurityFixture.canonical(snapshot))
      XCTAssertEqual(loaded["snapshotID"] as? String, snapshot["snapshotID"] as? String)
      XCTAssertNil(loaded["securityCheck"])
      let display = InventoryStore.displaySnapshot(loaded)
      XCTAssertEqual((display["securityCheck"] as? Record)?["status"] as? String,"checking")
      XCTAssertNil((display["securityCheck"] as? Record)?["report"])
    }
  }
}
