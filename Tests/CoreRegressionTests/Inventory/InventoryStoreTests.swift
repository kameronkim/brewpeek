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

  func testUsedByUsesInstalledEdgesAndPreservesUnresolvedLegacyLabels() throws {
    var data = snapshot
    data["formulae"] = [
      ["type": "formula", "name": "lib", "version": "1", "usedBy": ["old"]],
      ["type": "formula", "name": "app", "version": "1", "dependencies": ["homebrew/core/lib"]],
      ["type": "formula", "name": "app", "version": "2", "tap": "other/tools",
       "dependencies": ["lib", "lib"], "formerNoteIDs": ["formula:other/tools/old"]],
    ]
    let saved = try InventoryStore.decode(JSONSerialization.data(withJSONObject: data))
    let rows = try XCTUnwrap(InventoryStore.displaySnapshot(saved)["formulae"] as? [Record])
    XCTAssertEqual(rows.first?["usedBy"] as? [[String: String]], [
      ["name": "app", "id": "formula:app"], ["name": "old"],
      ["name": "other/tools/app", "id": "formula:other/tools/app"],
    ])
  }

  func testInvalidSnapshotIsRejected() {
    XCTAssertThrowsError(try InventoryStore.decode(Data("{}".utf8)))
  }
}
