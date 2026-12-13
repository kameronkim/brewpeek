import Cocoa
import XCTest
@testable import BrewPeek

/// No package commands are started by these state transitions.
final class DesktopStateTests: XCTestCase {
  private var plan: PackageOperationPlan { .update(UpgradePlan(selected: [], packages: [], excluded: [])) }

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

  func testPreparationOwnershipCancellationAndCompletionReset() {
    var state = PackageOperationState()
    let first = state.beginPreparation(requestID: "first", rechecking: false)
    XCTAssertEqual(state.phase,.preparing); XCTAssertTrue(state.isPreparing); XCTAssertFalse(state.isExecuting)
    state.plan = plan; state.quitPrompt = .init(apps: [.current])
    let second = state.beginPreparation(requestID: "second", rechecking: true)
    XCTAssertFalse(first === second); XCTAssertEqual(state.phase,.rechecking); XCTAssertTrue(state.isExecuting)
    XCTAssertNil(state.plan); XCTAssertNil(state.quitPrompt); XCTAssertNil(state.cancelledRequestID)
    XCTAssertEqual(state.finishPreparation("first"),.obsolete)
    XCTAssertFalse(state.complete("first")); XCTAssertTrue(state.control === second); XCTAssertEqual(state.requestID,"second")
    state.cancelledRequestID = "second"
    XCTAssertFalse(state.ownsPreparation("second")); XCTAssertEqual(state.finishPreparation("second"),.cancelled)
    XCTAssertNil(state.requestID); XCTAssertNil(state.control); XCTAssertFalse(state.hasPlan); XCTAssertEqual(state.phase,.idle)
    _ = state.beginPreparation(requestID:"third",rechecking:false)
    XCTAssertEqual(state.finishPreparation("third"),.ready); XCTAssertEqual(state.requestID,"third")
    state.phase = .running; state.quitPrompt = .init(apps: [.current]); state.plan = plan
    XCTAssertTrue(state.complete("third"))
    XCTAssertEqual(state.phase,.idle); XCTAssertNil(state.requestID); XCTAssertNil(state.cancelledRequestID)
    XCTAssertNil(state.control); XCTAssertNil(state.quitPrompt); XCTAssertFalse(state.hasPlan)
  }

  func testRecoveryRetainsOnlyDisplayResultsAndReplaysErrorBeforePlan() {
    var web = WebRecoveryState(); web.keys = ["formula:fixture"]
    web.remember(["kind":"result","packages":[],"snapshot":["large":"inventory"],"recoveryID":"saved","pendingCleanup":true,"recovered":true])
    XCTAssertNil(web.lastResult?["snapshot"])
    web.remember(["kind":"cleanupDiscarded"])
    for key in ["recoveryID","pendingCleanup","recovered"] { XCTAssertNil(web.lastResult?[key]) }
    web.remember(["kind":"checking","operation":"uninstall"])
    web.remember(["kind":"error","message":"fixture failure"])
    let replay = web.replayEvents(plan:plan,requestID:"current")
    XCTAssertEqual(replay.compactMap { $0["kind"] as? String },["result","checking","error"])
    XCTAssertEqual(replay.last?["operation"] as? String,"uninstall")
    XCTAssertEqual(replay.last?["retryKeys"] as? [String],web.keys)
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
    app.webRecovery.keys = ["formula:fixture"]
    _ = app.beginPackagePreparation(requestID: "pending", operation: "update")
    XCTAssertTrue(app.finishPreparation("pending"))
    app.sendUpdate(["kind": "error", "requestID": "pending", "message": "Fixture failure"])
    for _ in 0..<2 {
      app.webRecovery.beginRecovery()
      let events = app.webRecovery.replayEvents(plan: app.operation.plan, requestID: app.operation.requestID)
      XCTAssertEqual(events.compactMap { $0["kind"] as? String }, ["checking", "error"])
      XCTAssertEqual(events.last?["requestID"] as? String, "pending")
      XCTAssertEqual(events.last?["retryKeys"] as? [String], ["formula:fixture"])
      app.webRecovery.finishRecovery(retainingErrorFor: app.operation.requestID)
    }
    app.handleUpdate(["action": "cancel"])
    XCTAssertNil(app.operation.requestID)
    XCTAssertTrue(app.webRecovery.replayEvents(plan: nil, requestID: nil).isEmpty)
  }

  func testNativeCancellationAcknowledgementStaleCallbacksAndRecoveryGate() throws {
    _ = NSApplication.shared
    let w = try CoreWorkspace(), app = DesktopApp(output:w.url("inventory.json"))
    _ = app.beginPackagePreparation(requestID:"cancelled")
    app.handleUpdate(["action":"cancel"])
    XCTAssertEqual(app.operation.cancelledRequestID,"cancelled"); XCTAssertTrue(app.busy)
    XCTAssertFalse(app.finishPreparation("cancelled")); XCTAssertFalse(app.busy); XCTAssertNil(app.operation.requestID)
    _ = app.beginPackagePreparation(requestID:"new")
    XCTAssertFalse(app.finishPreparation("old")); XCTAssertEqual(app.operation.requestID,"new"); XCTAssertTrue(app.busy)
    XCTAssertFalse(app.finishPackageOperation(["kind":"error"],requestID:"old"))
    XCTAssertEqual(app.operation.requestID,"new"); XCTAssertTrue(app.busy)
    XCTAssertTrue(app.beginPackageExecution(record:plan.record,requestID:"new"))
    XCTAssertTrue(app.operation.isExecuting); XCTAssertTrue(app.busy)
    XCTAssertTrue(app.finishPackageOperation(["kind":"result","packages":[]],requestID:"new"))
    XCTAssertFalse(app.busy); XCTAssertNil(app.operation.requestID); XCTAssertNotNil(app.webRecovery.lastResult)
    app.webRecovery.isRestoring = true; XCTAssertTrue(app.busy)
    app.webRecovery.finishRecovery(); XCTAssertFalse(app.busy)
    XCTAssertFalse(FileManager.default.fileExists(atPath:w.url("inventory.json").path))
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
    desktop.operation.requestID = "check"
    desktop.operation.plan = .update(plan)
    desktop.operation.quitPrompt = .init(apps: [a])
    func request(_ token: String, _ apps: [MockApp]) {
      desktop.requestAppQuit(["requestID":"check", "token":plan.token, "quitToken":token]) { _ in
        apps.map { ($0, "cask:" + $0.name, "/" + $0.name + ".app") }
      }
    }
    let first = try XCTUnwrap(desktop.operation.quitPrompt?.token)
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
    XCTAssertEqual(Set(desktop.operation.quitRequests.keys), [b,relaunched])
    XCTAssertEqual(desktop.webRecovery.pendingEvent?["quitStatus"] as? String, "requested")
    XCTAssertEqual(desktop.webRecovery.pendingEvent?["runningApps"] as? [String], [])
    XCTAssertNil(desktop.webRecovery.pendingEvent?["quitToken"])
    XCTAssertNil(desktop.webRecovery.pendingEvent?["runningAppsChanged"])
    XCTAssertEqual(desktop.webRecovery.pendingEvent?["retryUpdateToken"] as? String, plan.token)

    a.acceptsQuit = false
    desktop.operation.quitPrompt = .init(apps: [a, b])
    request(try XCTUnwrap(desktop.operation.quitPrompt?.token), [a, b])
    XCTAssertEqual(desktop.webRecovery.pendingEvent?["quitStatus"] as? String, "manual")
    XCTAssertEqual(desktop.webRecovery.pendingEvent?["runningApps"] as? [String], ["Example"])
  }

  @MainActor func testAlreadyClosedAppsReplaceRunningListAcrossRecovery() throws {
    _ = NSApplication.shared
    let desktop = DesktopApp()
    let plan = UpgradePlan(selected: [], packages: [], excluded: [])
    desktop.operation.plan = .update(plan)
    desktop.operation.requestID = "check"
    let prompt = PackageOperationState.QuitPrompt(apps: [.current])
    desktop.operation.quitPrompt = prompt
    desktop.webRecovery.remember(["kind": "error", "requestID": "check", "runningApps": ["Example"],
      "quitToken": prompt.token, "retryUpdateToken": plan.token])
    desktop.requestAppQuit(["requestID": "check", "token": plan.token, "quitToken": prompt.token]) { _ in [] }
    XCTAssertNil(desktop.operation.quitPrompt)
    XCTAssertTrue(desktop.operation.quitRequests.isEmpty)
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
    app.operation.quitRequests[.current] = QuitCaskApp(
      packageID: "cask:fixture", path: workspace.url("Fixture.app").path, bundleID: "test.fixture")
    app.handleUpdate(["action": "cancel"])
    XCTAssertTrue(app.operation.quitRequests.isEmpty)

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
