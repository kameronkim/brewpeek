import Foundation
import XCTest
@testable import BrewPeek

final class DesktopRemovalTests: XCTestCase {
  func testRemovalRestoresOnFailureAndClearsOnlyOwnedDataOnSuccess() throws {
    let fm = FileManager.default
    let id = "brewpeek.removal." + UUID().uuidString
    let root = fm.temporaryDirectory.appendingPathComponent(id)
    defer { try? fm.removeItem(at: root) }
    let prefs = try XCTUnwrap(UserDefaults(suiteName: id))
    defer { prefs.removePersistentDomain(forName: id) }
    prefs.set(true, forKey: "fixture")
    let app = root.appendingPathComponent("BrewPeek.app")
    let reports = root.appendingPathComponent("Application Support/BrewPeek")
    let caches = root.appendingPathComponent("Caches/" + id)
    let http = root.appendingPathComponent("HTTPStorages/" + id)
    let webKit = root.appendingPathComponent("WebKit/" + id)
    let otherWebKit = root.appendingPathComponent("WebKit/" + id + ".other")
    let other = root.appendingPathComponent("Caches/" + id + ".other")
    let helper = root.appendingPathComponent("Caches/" + id + ".helper")
    let trash = root.appendingPathComponent("Trash")
    let owned = [app, reports, caches, helper, http, webKit]
    for url in owned + [other, otherWebKit, trash] {
      try fm.createDirectory(at: url, withIntermediateDirectories: true)
    }
    func move(_ url: URL) throws -> URL {
      let target = trash.appendingPathComponent(UUID().uuidString)
      try fm.moveItem(at: url, to: target)
      return target
    }
    XCTAssertThrowsError(try DesktopRemoval.remove(app: app, reports: reports, library: root,
      bundleID: id, preferences: prefs, trash: {
        if $0.path == helper.path { throw InventoryError(message: "fixture") }
        return try move($0)
      }))
    XCTAssertTrue(owned.allSatisfy { fm.fileExists(atPath: $0.path) })
    XCTAssertTrue(prefs.bool(forKey: "fixture"))
    try DesktopRemoval.remove(app: app, reports: reports, library: root, bundleID: id,
      preferences: prefs, trash: move)
    XCTAssertTrue(owned.allSatisfy { !fm.fileExists(atPath: $0.path) })
    XCTAssertNil(prefs.object(forKey: "fixture"))
    XCTAssertTrue(fm.fileExists(atPath: other.path))
    XCTAssertTrue(fm.fileExists(atPath: otherWebKit.path))
  }
}
