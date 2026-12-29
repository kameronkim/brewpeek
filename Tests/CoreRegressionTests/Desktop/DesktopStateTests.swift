import Cocoa
import XCTest
@testable import BrewPeek

/// No package commands are started by these state transitions.
final class DesktopStateTests: XCTestCase {
  private var plan: PackageOperationPlan { .update(UpgradePlan(selected: [], packages: [], excluded: [])) }

  @MainActor func testRefreshIgnoresOverlapsAndLateCompletionAfterCancellation() throws {
    let app = DesktopApp()
    let refresh = app.inventoryRefresh
    var first: InventoryRefreshCoordinator.Completion?
    var second: InventoryRefreshCoordinator.Completion?
    refresh.refresh(collect: { first = $0 }) { _ in XCTFail("Cancelled result") }
    XCTAssertTrue(app.availability.busy && app.availability.homebrewBlocksAppUpdate)
    refresh.refresh(collect: { _ in XCTFail("Duplicate collection") }) { _ in XCTFail("Duplicate result") }
    refresh.cancel()
    XCTAssertFalse(app.availability.busy)
    var failures = [String]()
    refresh.refresh(collect: { _ in throw InventoryError(message: "Lookup failed") }) { result in
      guard case .failure(let error) = result else { return XCTFail("Expected lookup failure") }
      failures.append(error.localizedDescription)
      XCTAssertEqual(refresh.state, .failed)
      XCTAssertTrue(app.availability.canStartStandaloneTask)
      XCTAssertFalse(app.availability.canUseCurrentInventory)
    }
    XCTAssertEqual(failures, ["Lookup failed"])

    var delivered = 0
    refresh.refresh(collect: { second = $0 }) { _ in
      XCTAssertEqual(refresh.state, .idle)
      delivered += 1
    }
    try XCTUnwrap(first)(.success([:]))
    XCTAssertEqual(refresh.state, .refreshing)
    try XCTUnwrap(second)(.success([:]))
    XCTAssertEqual(delivered, 1)
  }

  @MainActor func testWindowPlacementAcrossConnectedDisplays() {
    let main = NSRect(x: 0, y: 0, width: 2560, height: 1410)
    let right = NSRect(x: 2560, y: -521, width: 1440, height: 2530)
    let spanning = NSRect(x: 1970, y: 546, width: 890, height: 668)
    let external = NSRect(x: 2770, y: 317, width: 890, height: 668)
    for frame in [spanning, external] {
      XCTAssertTrue(DesktopApp.frameFitsDisplays(frame, visibleFrames: [right, main]))
      XCTAssertFalse(DesktopApp.frameFitsDisplays(frame, visibleFrames: [main]))
    }
    XCTAssertTrue(DesktopApp.frameFitsDisplays(external.offsetBy(dx: -2562, dy: 0), visibleFrames: [main, right]))
    XCTAssertFalse(DesktopApp.frameFitsDisplays(spanning, visibleFrames: [main, right.offsetBy(dx: 80, dy: 0)]))
    let vertical = NSRect(x: 100, y: 1100, width: 890, height: 668)
    XCTAssertTrue(DesktopApp.frameFitsDisplays(vertical, visibleFrames: [main, main.offsetBy(dx: 0, dy: 1410)]))
  }

  @MainActor func testSavedWindowRemainsReachableAfterDisplayRemoval() throws {
    _ = NSApplication.shared
    let suite = UUID().uuidString
    let prefs = try XCTUnwrap(UserDefaults(suiteName: suite))
    defer { prefs.removePersistentDomain(forName: suite) }
    let app = DesktopApp(preferences: prefs)
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 540),
      styleMask: [.titled, .resizable], backing: .buffered, defer: false)
    window.alphaValue = 0
    app.window = window
    defer { window.orderOut(nil) }
    let screens = NSScreen.screens.map(\.visibleFrame)
    let offscreen = NSRect(x: 100000, y: 100000, width: 580, height: 530)
    prefs.set(NSStringFromRect(offscreen), forKey: "mainWindowFrame")
    app.showMainWindow()
    XCTAssertTrue(screens.contains { $0.contains(window.frame) })
    XCTAssertEqual(window.frame.size, offscreen.size)
    app.windowWillClose(Notification(name: NSWindow.willCloseNotification))
    XCTAssertEqual(prefs.string(forKey: "mainWindowFrame"), NSStringFromRect(window.frame))
  }

  func testCancelledRecheckKeepsOwnershipUntilAcknowledged() throws {
    var events: [Record] = []
    let state = PackageOperationCoordinator(output: FileManager.default.temporaryDirectory,
      availabilityChanged: {}, sendUpdate: { events.append($0) })
    let first = try XCTUnwrap(state.beginPreparation(requestID: "first"))
    let initial = plan
    state.publishPlan(initial, requestID: "first")
    XCTAssertNil(state.approvedPlan(token: "unrelated"))
    XCTAssertEqual(state.approvedPlan(token: initial.token)?.token, initial.token)
    let second = try XCTUnwrap(state.beginPreparation(requestID: "second", rechecking: true))
    XCTAssertFalse(first === second)
    XCTAssertTrue(state.isPreparing)
    XCTAssertTrue(state.isExecuting)
    XCTAssertNil(state.approvedPlan(token: initial.token))
    XCTAssertFalse(state.finishPreparation("first"))
    XCTAssertNil(state.complete(["kind": "error"], requestID: "first"))
    XCTAssertTrue(state.control === second)
    state.cancel(requestID: "second", allowDismissal: false)
    XCTAssertNil(state.beginPreparation(requestID: "overlap"))
    XCTAssertTrue(state.hasRequest)
    XCTAssertFalse(state.beginExecution("second", plan: [:]))
    XCTAssertFalse(state.hasRequest)
    XCTAssertNil(state.control)
    XCTAssertEqual(events.last?["kind"] as? String, "cancelled")
    XCTAssertEqual(events.last?["requestID"] as? String, "second")
  }

  func testChangedPlanRequiresNewConsentAndLatePreparationCannotReplaceExecution() {
    var availabilityChanges = 0
    let state = PackageOperationCoordinator(output: FileManager.default.temporaryDirectory,
      availabilityChanged: { availabilityChanges += 1 }, sendUpdate: { _ in })
    let previous = plan, replacement = plan
    _ = state.beginPreparation(requestID: "first")
    state.publishPlan(previous, requestID: "first")
    _ = state.beginPreparation(requestID: "second", rechecking: true)
    XCTAssertFalse(state.acceptRecheckedPlan(replacement, unchanged: false, requestID: "second"))
    XCTAssertNil(state.approvedPlan(token: previous.token))
    XCTAssertEqual(state.approvedPlan(token: replacement.token)?.token, replacement.token)
    XCTAssertFalse(state.beginExecution("second", plan: [:]))
    _ = state.beginPreparation(requestID: "third", rechecking: true)
    XCTAssertTrue(state.beginExecution("third", plan: replacement.record))
    XCTAssertNil(state.beginPreparation(requestID: "overlap"))
    XCTAssertNil(state.beginRecoveryInspection())
    state.publishPlan(previous, requestID: "third")
    state.dismissPendingRequest()
    XCTAssertEqual(state.phase, .running)
    XCTAssertFalse(state.hasPlan)
    XCTAssertNotNil(state.complete(["kind": "result"], requestID: "third"))
    XCTAssertNil(state.complete(["kind": "error"], requestID: "third"))
    XCTAssertFalse(state.hasRequest)
    XCTAssertEqual(availabilityChanges, 2)
  }

  func testTrustContinuationAndSavedCleanupCannotTakeOverAnotherRequest() throws {
    let state = PackageOperationCoordinator(output: FileManager.default.temporaryDirectory,
      availabilityChanged: {}, sendUpdate: { _ in })
    let target = QuitCaskApp(packageID: "cask:fixture", path: "/Applications/Fixture.app", bundleID: "test.fixture")
    state.quitPreparation.record(.current, target: target)
    _ = state.beginPreparation(requestID: "trust", operation: "trust")
    XCTAssertTrue(state.beginTrustWrite("trust"))
    XCTAssertFalse(state.finishTrustWrite("old"))
    XCTAssertFalse(state.beginDiscard(requestID: "discard"))
    XCTAssertTrue(state.finishTrustWrite("trust"))
    XCTAssertTrue(state.hasRequest)
    _ = state.beginPreparation(requestID: "trust", operation: "update")
    XCTAssertEqual(state.quitPreparation.requests[.current], target)
    state.publishPlan(plan, requestID: "trust")
    XCTAssertFalse(state.beginDiscard(requestID: "discard"))
    state.cancel(requestID: "old", allowDismissal: true)
    XCTAssertTrue(state.hasPlan)
    state.cancel(requestID: "trust", allowDismissal: true)
    XCTAssertTrue(state.quitPreparation.requests.isEmpty)

    let inspection = try XCTUnwrap(state.beginRecoveryInspection())
    XCTAssertFalse(state.finishRecoveryInspection(UpgradePreparation()))
    XCTAssertFalse(state.beginDiscard(requestID: "discard"))
    XCTAssertTrue(state.finishRecoveryInspection(inspection))
    XCTAssertFalse(state.beginDiscard(requestID: "discard"))
    _ = state.beginPreparation(requestID: "review")
    state.publishPlan(.discard(id: "task", token: "approval"), requestID: "review")
    XCTAssertTrue(state.beginDiscard(requestID: "discard"))
    XCTAssertFalse(state.finishDiscard("old"))
    XCTAssertTrue(state.finishDiscard("discard"))
    XCTAssertFalse(state.hasRequest)
  }

  @MainActor func testDiscardBlocksTerminationOnlyUntilTheStoreFinishes() {
    let app = DesktopApp()
    _ = app.operation.beginPreparation(requestID: "review")
    app.operation.publishPlan(.discard(id: "task", token: "approval"), requestID: "review")
    XCTAssertTrue(app.operation.beginDiscard(requestID: "discard"))
    XCTAssertEqual(app.applicationShouldTerminate(.shared), .terminateCancel)
    XCTAssertTrue(app.operation.finishDiscard("discard"))
    XCTAssertEqual(app.applicationShouldTerminate(.shared), .terminateNow)
  }

  func testRecoveryRetainsOnlyDisplayResultsAndReplaysErrorBeforePlan() {
    var web = WebRecoveryState()
    web.remember(["kind":"result","packages":[],"snapshot":["large":"inventory"],"recoveryID":"saved","pendingCleanup":true,"recovered":true])
    XCTAssertNil(web.lastResult?["snapshot"])
    web.remember(["kind":"cleanupDiscarded"])
    for key in ["recoveryID","pendingCleanup","recovered"] { XCTAssertNil(web.lastResult?[key]) }
    web.remember(["kind":"checking","operation":"uninstall"])
    web.remember(["kind":"error","message":"fixture failure"])
    let replay = web.replayEvents(plan:plan,requestID:"current")
    XCTAssertEqual(replay.compactMap { $0["kind"] as? String },["result","checking","error"])
    XCTAssertEqual(replay.last?["operation"] as? String,"uninstall")
    XCTAssertNil(replay.last?["retryKeys"])
    web.beginRecovery()
    XCTAssertTrue(web.isRecovering); XCTAssertFalse(web.isLoading); XCTAssertFalse(web.isRestoring)
    XCTAssertNotNil(web.lastResult); XCTAssertNotNil(web.pendingEvent)
    web.isLoading = true; web.isRestoring = true; web.finishRecovery()
    XCTAssertFalse(web.isRecovering); XCTAssertFalse(web.isLoading); XCTAssertFalse(web.isRestoring)
    XCTAssertNil(web.pendingEvent); XCTAssertNotNil(web.lastResult)
    let pendingPlan = web.replayEvents(plan:plan,requestID:"confirm")
    XCTAssertEqual(pendingPlan.count,2); XCTAssertEqual(pendingPlan.last?["requestID"] as? String,"confirm")
    web.beginRecovery(); web.remember(["kind":"plan","plan":plan.record])
    XCTAssertEqual(web.pendingEvent?["kind"] as? String,"plan")
    web.remember(["kind":"cancelled"])
    XCTAssertNil(web.pendingEvent); XCTAssertNotNil(web.lastResult)
    web.remember(["kind":"started","plan":plan.record])
    XCTAssertNil(web.pendingEvent); XCTAssertNil(web.lastResult)
  }

  func testRepeatedRecoveryPreservesOwnedPreparationErrorUntilCancelled() throws {
    _ = NSApplication.shared
    let workspace = try CoreWorkspace()
    let app = DesktopApp(output: workspace.url("inventory.json"))
    app.webRecovery.updateKeys = ["formula:fixture"]
    _ = app.operation.beginPreparation(requestID: "pending", operation: "update")
    XCTAssertTrue(app.operation.finishPreparation("pending"))
    app.sendUpdate(["kind": "error", "requestID": "pending", "message": "Fixture failure"])
    for _ in 0..<2 {
      app.webRecovery.beginRecovery()
      let events = app.webRecovery.replayEvents(plan: app.operation.plan, requestID: app.operation.requestID)
      XCTAssertEqual(events.compactMap { $0["kind"] as? String }, ["checking", "error"])
      XCTAssertEqual(events.last?["requestID"] as? String, "pending")
      XCTAssertEqual(events.last?["retryKeys"] as? [String], ["formula:fixture"])
      app.webRecovery.finishRecovery(retainingErrorFor: app.operation.requestID)
    }
    app.handleUpdate(["action": "cancel", "requestID": "pending"])
    XCTAssertNil(app.operation.requestID)
    XCTAssertTrue(app.webRecovery.replayEvents(plan: nil, requestID: nil).isEmpty)
  }

  func testDefaultInventoryLocationRemainsUnchanged() {
    _ = NSApplication.shared
    let expected = FileManager.default.urls(for:.applicationSupportDirectory,in:.userDomainMask)[0]
      .appendingPathComponent("BrewPeek").appendingPathComponent("inventory.json")
    XCTAssertEqual(DesktopApp().output,expected)
  }

  @MainActor func testQuitApprovalTracksInstancesAndRejectsReplayedRequests() throws {
    final class MockApp: NSRunningApplication, @unchecked Sendable {
      let name = "Example"
      var requests = 0
      var acceptsQuit = true
      override var localizedName: String? { name }
      override var bundleIdentifier: String? { "test." + name }
      override var processIdentifier: pid_t { 1 }
      override var hash: Int { ObjectIdentifier(self).hashValue }
      override func isEqual(_ object: Any?) -> Bool { self === (object as? MockApp) }
      override func terminate() -> Bool { requests += 1; return acceptsQuit }
    }
    _ = NSApplication.shared
    let desktop = DesktopApp()
    let plan = UpgradePlan(selected: [], packages: [], excluded: [])
    let a = MockApp(), b = MockApp(), relaunched = MockApp()
    _ = desktop.operation.awaitAppQuit(plan, requestID: "check", apps: [a])
    func request(_ token: String, _ apps: [MockApp]) {
      desktop.requestAppQuit(["requestID":"check", "token":plan.token, "quitToken":token]) { _ in
        apps.map { ($0, "cask:" + $0.name, "/" + $0.name + ".app") }
      }
    }
    let first = try XCTUnwrap(desktop.operation.quitPreparation.prompt?.token)
    request(first, [a, b])
    let changed = try XCTUnwrap(desktop.webRecovery.pendingEvent?["quitToken"] as? String)
    XCTAssertNotEqual(first, changed)
    XCTAssertEqual(desktop.webRecovery.pendingEvent?["runningApps"] as? [String], ["Example (2)"])
    request(first, [a, b])
    request(changed, [relaunched, b])
    let replay = desktop.webRecovery.replayEvents(plan: desktop.operation.plan, requestID: "check")
    XCTAssertEqual(replay.last?["runningAppsChanged"] as? Bool, true)
    XCTAssertEqual(replay.last?["runningAppCount"] as? Int, 2)
    let latest = try XCTUnwrap(replay.last?["quitToken"] as? String)
    XCTAssertNotEqual(changed, latest)
    XCTAssertEqual([a.requests,b.requests,relaunched.requests], [0,0,0])
    request(latest, [b, relaunched])
    request(latest, [b, relaunched])
    XCTAssertEqual([a.requests,b.requests,relaunched.requests], [0,1,1])
    XCTAssertEqual(Set(desktop.operation.quitPreparation.requests.keys), [b,relaunched])
    XCTAssertEqual(desktop.webRecovery.pendingEvent?["quitStatus"] as? String, "requested")
    XCTAssertEqual(desktop.webRecovery.pendingEvent?["runningApps"] as? [String], [])
    XCTAssertNil(desktop.webRecovery.pendingEvent?["quitToken"])
    XCTAssertNil(desktop.webRecovery.pendingEvent?["runningAppsChanged"])
    XCTAssertEqual(desktop.webRecovery.pendingEvent?["retryUpdateToken"] as? String, plan.token)

    a.acceptsQuit = false
    _ = desktop.operation.awaitAppQuit(plan, requestID: "check", apps: [a, b])
    request(try XCTUnwrap(desktop.operation.quitPreparation.prompt?.token), [a, b])
    XCTAssertEqual(desktop.webRecovery.pendingEvent?["quitStatus"] as? String, "manual")
    XCTAssertEqual(desktop.webRecovery.pendingEvent?["runningApps"] as? [String], ["Example"])
  }

  @MainActor func testAlreadyClosedAppsReplaceRunningListAcrossRecovery() throws {
    _ = NSApplication.shared
    let desktop = DesktopApp()
    let plan = UpgradePlan(selected: [], packages: [], excluded: [])
    let prompt = desktop.operation.awaitAppQuit(plan, requestID: "check", apps: [.current])
    desktop.webRecovery.remember(["kind": "error", "requestID": "check", "runningApps": ["Example"],
      "quitToken": prompt.token, "retryUpdateToken": plan.token])
    desktop.requestAppQuit(["requestID": "check", "token": plan.token, "quitToken": prompt.token]) { _ in [] }
    XCTAssertNil(desktop.operation.quitPreparation.prompt)
    XCTAssertTrue(desktop.operation.quitPreparation.requests.isEmpty)
    for _ in 0..<2 {
      desktop.webRecovery.beginRecovery()
      let events = desktop.webRecovery.replayEvents(plan: desktop.operation.plan, requestID: "check")
      XCTAssertEqual(events.compactMap { $0["kind"] as? String }, ["checking", "appQuitRequested"])
      XCTAssertEqual(events.last?["quitStatus"] as? String, "closed")
      XCTAssertEqual(events.last?["runningApps"] as? [String], [])
      XCTAssertNil(events.last?["quitToken"])
      XCTAssertEqual(events.last?["retryUpdateToken"] as? String, plan.token)
      desktop.webRecovery.finishRecovery(retainingErrorFor: "check")
    }
  }

  func testReopenTargetsExpireOnCancelAndOnlySuccessfulLaunchConsumesResultAction() throws {
    _ = NSApplication.shared
    let workspace = try CoreWorkspace(), app = DesktopApp(output: workspace.url("inventory.json"))
    _ = app.operation.beginPreparation(requestID: "quit")
    app.operation.publishPlan(plan, requestID: "quit")
    app.operation.quitPreparation.record(.current, target: QuitCaskApp(
      packageID: "cask:fixture", path: workspace.url("Fixture.app").path, bundleID: "test.fixture"))
    app.handleUpdate(["action": "cancel", "requestID": "quit"])
    XCTAssertTrue(app.operation.quitPreparation.requests.isEmpty)

    var web = WebRecoveryState()
    web.remember(["kind": "result", "requestID": "latest", "reopenApps": ["one": ["name": "Fixture"]]])
    web.remember(["kind": "reopenFinished", "resultID": "obsolete", "token": "one"])
    web.remember(["kind": "reopenFinished", "resultID": "latest", "token": "one", "message": "Unavailable"])
    XCTAssertNotNil((web.lastResult?["reopenApps"] as? [String: Record])?["one"])
    web.remember(["kind": "reopenFinished", "resultID": "latest", "token": "one"])
    let replay = try XCTUnwrap(web.replayEvents(plan: nil, requestID: nil).first)
    XCTAssertTrue(try XCTUnwrap(replay["reopenApps"] as? [String: Record]).isEmpty)
  }
}
