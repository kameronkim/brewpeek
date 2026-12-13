import Foundation
import XCTest
@testable import BrewPeek

/// Preserve saved data even when fresh collection fails.
final class InventoryStoreTests: XCTestCase {
  private var snapshot: Record {
    ["formulae": [], "casks": [], "taps": [], "environment": ["updated": "test"]]
  }

  func testCollectionFailurePreservesSavedJSONAndSchema() throws {
    let w = try CoreWorkspace(), output = w.url("inventory.json")
    try InventoryStore.save(snapshot, to: output)
    let before = try Data(contentsOf: output)
    XCTAssertEqual(try InventoryStore.load(output)["schemaVersion"] as? Int, 1)
    XCTAssertThrowsError(try Inventory(brew: "/usr/bin/false").generate(output: output))
    XCTAssertEqual(try Data(contentsOf: output), before)
  }

  func testLegacySnapshotUsesRecordedTapAndKeepsOnlySameOriginNotes() throws {
    var data = snapshot
    data["formulae"] = [["name": "demo", "type": "formula", "version": "1", "tap": "owner/tools",
      "formerNoteIDs": ["formula:owner/tools/before", "formula:before", "cask:owner/tools/before"]]]
    let saved = try InventoryStore.decode(JSONSerialization.data(withJSONObject: data))
    let row = try XCTUnwrap((saved["formulae"] as? [Record])?.first)
    XCTAssertEqual(row["id"] as? String, "formula:owner/tools/demo")
    XCTAssertEqual(row["formerNoteIDs"] as? [String], ["formula:owner/tools/before"])
  }

  func testInvalidSnapshotIsRejected() {
    XCTAssertThrowsError(try InventoryStore.decode(Data("{}".utf8)))
  }
}
