import Foundation
import XCTest
@testable import BrewPeek

/// Preserve saved data even when fresh collection fails.
final class InventoryStoreTests: XCTestCase {
  private var snapshot: Record {
    ["formulae": [], "casks": [], "taps": [], "environment": Record()]
  }

  func testCollectionFailurePreservesSavedJSONAndSchema() throws {
    let w = try CoreWorkspace(), output = w.url("inventory.json")
    try InventoryStore.save(snapshot, to: output)
    let before = try Data(contentsOf: output)
    let saved = try InventoryStore.load(output)
    XCTAssertEqual(saved["schemaVersion"] as? Int, 1)
    XCTAssertFalse(try XCTUnwrap((saved["environment"] as? Record)?["updated"] as? String).isEmpty)
    XCTAssertThrowsError(try Inventory(brew: "/usr/bin/false").generate(output: output))
    XCTAssertEqual(try Data(contentsOf: output), before)
  }

  func testLegacyCategoriesMatchNewInventoryWithoutOverridingThirdPartyAppMetadata() throws {
    var data = snapshot
    data["formulae"] = [["type": "formula", "name": "gnupg", "version": "1", "category": "Utility"]]
    data["casks"] = [
      ["type": "cask", "name": "claude", "version": "1", "category": "Development"],
      ["type": "cask", "name": "tool", "version": "1", "category": "Media", "appCategory": NSNull(),
        "description": "Explore container images"],
      ["type": "cask", "name": "claude", "tap": "vendor/apps", "version": "1",
        "description": "AI assistant", "category": "Productivity"],
    ]
    let saved = try InventorySnapshot.normalize(data)
    let restored = try InventorySnapshot.normalize(saved)
    XCTAssertEqual((restored["formulae"] as? [Record])?.first?["category"] as? String, "Security")
    XCTAssertEqual((restored["casks"] as? [Record])?.compactMap { $0["category"] as? String }, ["AI", "Other", "Productivity"])
  }

  func testLegacySnapshotRestoresDefaultsAndKeepsOnlySameOriginNotes() throws {
    var data = snapshot
    data["formulae"] = [["name": "demo", "type": "formula", "version": "1", "tap": "owner/tools",
      "formerNoteIDs": ["formula:owner/tools/before", "formula:before", "cask:owner/tools/before"]]]
    let saved = try InventoryStore.decode(JSONSerialization.data(withJSONObject: data))
    XCTAssertEqual((saved["environment"] as? Record)?["prefix"] as? String, "—")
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
    let rows = try XCTUnwrap(InventorySnapshot.display(saved)["formulae"] as? [Record])
    XCTAssertEqual(rows.first?["usedBy"] as? [[String: String]], [
      ["name": "app", "id": "formula:app"], ["name": "old"],
      ["name": "other/tools/app", "id": "formula:other/tools/app"],
    ])
  }

  func testRejectsInvalidStructureAndFieldTypes() throws {
    let formula: Record = ["type": "formula", "name": "test", "version": "1"]
    let malformed: [Record] = [
      ["schemaVersion": true], ["schemaVersion": 2], ["taps": [1]],
      ["environment": ["updated": "test", "cellarSize": false]],
      ["formulae": [formula, formula]],
      ["formulae": [formula.merging(["direct": 1]) { _, new in new }]],
      ["casks": [["type": "cask", "name": "test", "version": "1", "apps": [["path": ""]]]]],
    ]
    for fields in malformed {
      let data = try JSONSerialization.data(withJSONObject: snapshot.merging(fields) { _, new in new })
      XCTAssertThrowsError(try InventoryStore.decode(data), String(describing: fields))
    }
  }
}
