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

  @MainActor private func queuedUpdate(_ ids: [String], refreshed: Record?) -> DesktopApp {
    let app = DesktopApp()
    let operation = app.operation
    operation.reconcileQueue(with: snapshot([selected] + ids))
    XCTAssertNotNil(operation.beginPreparation(requestID: "active"))
    XCTAssertTrue(operation.beginExecution("active", plan: ["packages": [["id": selected]]],
      update: UpdateQuit(closedApps: [])))
    for id in ids {
      app.handleUpdate(["action": "enqueueUpdate", "owner": "active", "key": id])
    }

    var result: Record = ["kind": "result"]
    result["snapshot"] = refreshed
    XCTAssertNotNil(operation.complete(result, requestID: "active"))
    return app
  }

  @MainActor func testFreshCollectionReconcilesQueueDuringWebRecovery() {
    let app = queuedUpdate([other, cask], refreshed: nil)
    XCTAssertTrue(app.operation.queue.needsRefresh)

    app.webRecovery.beginRecovery()
    app.webRecovery.isLoading = true
    app.finishRefresh(.success(snapshot([cask])))

    XCTAssertFalse(app.operation.queue.needsRefresh)
    XCTAssertEqual(app.operation.queue.pending, [cask])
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

    let app = queuedUpdate([other], refreshed: snapshot([other]))
    guard case .confirmQueueDiscard = TerminationDecision.resolve(operation: app.operation) else {
      return XCTFail("Closing an idle queue requires confirmation")
    }
    XCTAssertNotNil(app.operation.beginPreparation(requestID: "review"))
    XCTAssertFalse(app.operation.discardQueueForQuit())
    app.operation.reconcileQueue(with: snapshot([]))

    XCTAssertEqual(app.applicationShouldTerminate(.shared), .terminateCancel)
    app.operation.cancel(requestID: "review", allowDismissal: false)
    XCTAssertFalse(app.windowShouldClose(NSWindow()))
    XCTAssertEqual(app.operation.queue.pending, [other])

    XCTAssertFalse(app.operation.finishPreparation("review"))
    XCTAssertTrue(app.operation.discardQueueForQuit())
    XCTAssertFalse(app.operation.hasQueuedUpdates)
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
