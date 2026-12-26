import Cocoa
import XCTest
@testable import BrewPeek

final class UpdateQueueTests: XCTestCase {
  let selected = "formula:alpha/tools/demo"
  let other = "formula:beta/tools/demo"
  let cask = "cask:demo"

  func snapshot(_ ids: [String]) -> Record {
    let rows = ids.map { ["id": $0, "availableVersion": "2"] }
    return ["formulae": rows.filter { $0["id"]!.hasPrefix("formula:") },
      "casks": rows.filter { $0["id"]!.hasPrefix("cask:") }, "updateCheck": ["status":"succeeded"]]
  }

  func testUnapprovedIDsSurviveUntilReviewedAndStarted() {
    var queue = UpdateQueue()
    queue.observe(snapshot([selected, other, cask]))
    queue.enqueue(other)
    XCTAssertTrue(queue.pending.isEmpty)
    queue.started([["id":selected]])
    for key in [selected, other, "formula:demo", cask, other] { queue.enqueue(key) }
    XCTAssertEqual(queue.pending, [other, cask])
    queue.finished(snapshot: snapshot([other, cask]))
    XCTAssertTrue(queue.allows("prepare", keys:[other, cask]))
    XCTAssertFalse(queue.allows("prepare", keys:[other]))
    XCTAssertFalse(queue.allows("prepareUninstall", keys:[other, cask]))
    queue.remove(other)
    XCTAssertEqual(queue.pending, [cask])
    queue.started([["id":cask]])
    XCTAssertTrue(queue.pending.isEmpty)
  }

  @MainActor func testClosingCannotDropQueuedUpdatesWhilePreparingTheirReview() {
    let ordinary = DesktopApp()
    XCTAssertNotNil(ordinary.operation.beginPreparation(requestID: "preview"))
    XCTAssertEqual(ordinary.applicationShouldTerminate(.shared), .terminateNow)

    let app = DesktopApp()
    app.updateQueue.observe(snapshot([selected, other]))
    app.updateQueue.started([["id": selected]])
    app.updateQueue.enqueue(other)
    app.updateQueue.finished(snapshot: snapshot([other]))
    XCTAssertNotNil(app.operation.beginPreparation(requestID: "review"))

    XCTAssertEqual(app.applicationShouldTerminate(.shared), .terminateCancel)
    app.operation.cancel(requestID: "review", allowDismissal: false)
    XCTAssertFalse(app.windowShouldClose(NSWindow()))
    XCTAssertEqual(app.updateQueue.pending, [other])
  }

  func testReconcileRequiresFreshUpdatesAndNeverFollowsShortNames() {
    var queue = UpdateQueue()
    queue.observe(snapshot([selected, other, cask]))
    queue.started([["id":selected]])
    queue.enqueue(other)
    queue.enqueue(cask)
    queue.finished(snapshot: nil)
    queue.observe(["updateCheck":["status":"failed"]])
    XCTAssertEqual(queue.pending, [other, cask])
    XCTAssertFalse(queue.allows("prepare", keys:queue.pending))
    queue.observe(snapshot([selected, cask]))
    XCTAssertEqual(queue.pending, [cask])
    XCTAssertTrue(queue.allows("prepare", keys:[cask]))
  }
}
