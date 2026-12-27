import Cocoa

enum PackageOperationPhase {
  case idle
  case preparing
  case rechecking
  case running
  case trusting
  case discarding

  var isPreparing: Bool { self == .preparing || self == .rechecking }
  var isMutatingHomebrew: Bool { self == .running || self == .trusting }
  var isExecuting: Bool { self == .rechecking || isMutatingHomebrew }
}

enum PackageOperationPlan {
  case update(UpgradePlan)
  case trust(UpgradeTrustPlan)
  case uninstall(PackageRemovalPlan)
  case cleanup(CleanupPlan)
  case discard(id: String, token: String)
  case versions(VersionCleanupPlan)

  var token: String {
    switch self {
    case .update(let plan): return plan.token
    case .trust(let plan): return plan.token
    case .uninstall(let plan): return plan.token
    case .cleanup(let plan): return plan.token
    case .discard(_, let token): return token
    case .versions(let plan): return plan.token
    }
  }

  var record: Record {
    switch self {
    case .update(let plan): return plan.record
    case .trust(let plan): return plan.record
    case .uninstall(let plan): return plan.record
    case .cleanup(let plan): return plan.record
    case .discard(let id, let token):
      return ["operation": "cleanup-discard", "recoveryID": id, "token": token]
    case .versions(let plan): return plan.record
    }
  }
}

/// Owns one native request, including the gaps while a user reviews a plan.
/// Workers return to the main queue before changing state or publishing a result.
final class PackageOperationCoordinator {
  struct QuitPrompt {
    let token = UUID().uuidString
    let apps: Set<NSRunningApplication>
  }

  private let output: URL
  private let availabilityChanged: () -> Void
  let sendUpdate: (Record) -> Void

  init(output: URL, availabilityChanged: @escaping () -> Void, sendUpdate: @escaping (Record) -> Void) {
    self.output = output
    self.availabilityChanged = availabilityChanged
    self.sendUpdate = sendUpdate
  }

  private(set) var queue = UpdateQueue() {
    didSet {
      if oldValue.pending.isEmpty != queue.pending.isEmpty { availabilityChanged() }
    }
  }

  private(set) var phase: PackageOperationPhase = .idle
  private(set) var requestID: String? {
    didSet { if (oldValue == nil) != (requestID == nil) { availabilityChanged() } }
  }
  private var cancelledRequestID: String?
  private(set) var control: UpgradePreparation?
  private(set) var plan: PackageOperationPlan?
  private(set) var quitPrompt: QuitPrompt?
  private(set) var quitRequests: [NSRunningApplication: QuitCaskApp] = [:]
  private(set) var updateQuit: UpdateQuit?

  var isPreparing: Bool { phase.isPreparing }
  var isExecuting: Bool { phase.isExecuting }
  var hasPlan: Bool { plan != nil }
  var hasRequest: Bool { requestID != nil }
  var hasQueuedUpdates: Bool { !queue.pending.isEmpty }

  func reconcileQueue(with snapshot: Record) {
    guard !hasRequest else { return }
    queue.observe(snapshot)
  }

  func discardQueueForQuit() -> Bool {
    guard !hasRequest else { return false }
    queue.discardPending()
    return true
  }

  func changeQueue(_ request: Record, adding: Bool, canReview: Bool) {
    let owner = request["owner"] as? String
    let updating = phase == .running && requestID == owner && updateQuit?.isReopening == false
    let reviewing = owner == nil && !hasRequest && hasQueuedUpdates

    if adding {
      let mayAdd = updating && updateQuit?.reopenBeforeQuit == nil
        || reviewing && canReview
      if mayAdd {
        if let keys = request["keys"] as? [String] {
          for key in keys { queue.enqueue(key) }
        } else if let key = request["key"] as? String {
          queue.enqueue(key)
        }
      }
    } else if (updating || reviewing), let key = request["key"] as? String {
      queue.remove(key)
    }
    sendUpdate(["kind": "queueChanged", "queue": queue.record])
  }

  func approvedPlan(token: String?) -> PackageOperationPlan? {
    guard phase == .idle, control == nil, let plan, plan.token == token else { return nil }
    return plan
  }

  func cancel(requestID id: String, allowDismissal: Bool) {
    // The worker may have finished while the page was sending Cancel.
    // Acknowledge without resetting a concurrent recovery inspection.
    guard hasRequest else {
      sendUpdate(["kind": "cancelled", "requestID": id])
      return
    }
    guard requestID == id else { return }
    if isPreparing {
      // Do not admit a new job until the worker acknowledges cancellation.
      cancelledRequestID = requestID
      quitRequests.removeAll()
      control?.cancel()
    } else if allowDismissal && phase == .idle && control == nil {
      reset()
      sendUpdate(["kind": "cancelled", "requestID": id])
    }
  }

  func dismissPendingRequest() {
    guard phase == .idle, control == nil else { return }
    reset()
  }

  private func reset() {
    phase = .idle
    cancelledRequestID = nil
    plan = nil
    control = nil
    quitPrompt = nil
    quitRequests.removeAll()
    updateQuit = nil
    requestID = nil
  }

  /// Register read-only work before notifying the web UI, on the main queue.
  func beginPreparation(
    requestID: String, rechecking: Bool = false,
    operation: String? = nil, message: String? = nil
  ) -> UpgradePreparation? {
    guard phase == .idle, control == nil else { return nil }
    phase = rechecking ? .rechecking : .preparing
    cancelledRequestID = nil
    quitPrompt = nil
    plan = nil
    let control = UpgradePreparation()
    self.control = control
    self.requestID = requestID
    var event: Record = ["kind": "checking", "requestID": requestID]
    if let operation { event["operation"] = operation }
    if let message { event["message"] = message }
    sendUpdate(event)
    return control
  }

  /// The worker owns the lock; only its current request may publish a plan or failure.
  func preparePlan(
    requestID: String, operation: String,
    prepare: @escaping (UpgradePreparation, URL) throws -> PackageOperationPlan
  ) {
    guard let control = beginPreparation(requestID: requestID, operation: operation) else { return }
    let destination = output
    DispatchQueue.global(qos: .userInitiated).async {
      let result = Result { try HomebrewOperationLock.withLock(at: destination) { try prepare(control, destination) } }
      DispatchQueue.main.async {
        switch result {
        case .success(let plan):
          self.publishPlan(plan, requestID: requestID)
        case .failure(let error):
          if let required = error as? UpgradeTrustRequired {
            self.publishPlan(.trust(required.plan), requestID: requestID)
            return
          }
          guard self.finishPreparation(requestID) else { return }
          self.sendUpdate([
            "kind": "error", "message": error.localizedDescription, "requestID": requestID,
          ])
        }
      }
    }
  }

  /// Shared by initial preparation and changed-plan confirmation, on the main queue.
  func publishPlan(
    _ plan: PackageOperationPlan, requestID: String, changed: Bool = false
  ) {
    guard finishPreparation(requestID) else { return }
    self.plan = plan
    var event: Record = ["kind": "plan", "plan": plan.record, "requestID": requestID]
    if changed { event["changed"] = true }
    sendUpdate(event)
  }

  /// Preserve cancellation ownership and require confirmation again if the plan changed.
  func acceptRecheckedPlan(
    _ plan: PackageOperationPlan, unchanged: Bool, requestID: String
  ) -> Bool {
    guard canProceed(requestID) else { return false }
    guard unchanged else {
      publishPlan(plan, requestID: requestID, changed: true)
      return false
    }
    return true
  }

  func beginTrustWrite(_ id: String) -> Bool {
    guard finishPreparation(id) else { return false }
    phase = .trusting
    return true
  }

  /// An approved trust write resumes the same request without releasing the UI gate.
  func finishTrustWrite(_ id: String) -> Bool {
    guard requestID == id, phase == .trusting else { return false }
    phase = .idle
    return true
  }

  /// Ignore late callbacks, including those that arrive after execution has started.
  private func canProceed(_ id: String) -> Bool {
    guard requestID == id, isPreparing else { return false }
    guard cancelledRequestID != id else {
      reset()
      sendUpdate(["kind": "cancelled", "requestID": id])
      return false
    }
    return true
  }

  func finishPreparation(_ id: String) -> Bool {
    guard canProceed(id) else { return false }
    phase = .idle
    control = nil
    return true
  }

  func beginExecution(_ id: String, plan: Record, update: UpdateQuit? = nil) -> Bool {
    guard finishPreparation(id) else { return false }
    phase = .running
    updateQuit = update
    if update != nil { queue.started(plan["packages"] as? [Record] ?? []) }
    return true
  }

  /// Only the current owner can reconcile the queue or turn an execution failure into results.
  func complete(_ event: Record, requestID id: String, cleanupID: String? = nil) -> Record? {
    guard requestID == id, phase.isMutatingHomebrew || canProceed(id) else { return nil }
    let wasRunning = phase == .running
    reset()

    var completed = event
    completed["requestID"] = id
    guard wasRunning else { return completed }
    queue.finished(snapshot: completed["snapshot"] as? Record)
    guard event["kind"] as? String == "error" else { return completed }

    completed["kind"] = "result"
    completed["executionError"] = completed.removeValue(forKey: "message") ?? "Homebrew could not complete the operation."
    completed["packages"] = [Record]()
    if let cleanupID {
      completed["recoveryID"] = cleanupID
      completed["pendingCleanup"] = true
    }
    return completed
  }

  // Recovery inspects a saved task without replacing a pending confirmation.
  func beginRecoveryInspection() -> UpgradePreparation? {
    guard phase == .idle, control == nil else { return nil }
    let control = UpgradePreparation()
    self.control = control
    return control
  }

  func finishRecoveryInspection(_ owner: UpgradePreparation) -> Bool {
    guard phase == .idle, control === owner else { return false }
    control = nil
    return true
  }

  func beginDiscard(requestID: String) -> Bool {
    guard phase == .idle, case .discard? = plan, control == nil else { return false }
    plan = nil
    phase = .discarding
    self.requestID = requestID
    return true
  }

  func finishDiscard(_ id: String) -> Bool {
    guard requestID == id, phase == .discarding else { return false }
    reset()
    return true
  }

  func clearQuitRequests() { quitRequests.removeAll() }

  func awaitAppQuit(_ plan: UpgradePlan, requestID: String, apps: Set<NSRunningApplication>) -> QuitPrompt {
    let prompt = QuitPrompt(apps: apps)
    self.plan = .update(plan)
    quitPrompt = prompt
    self.requestID = requestID
    return prompt
  }

  func takeQuitPrompt(requestID: String, token: String?) -> QuitPrompt? {
    guard self.requestID == requestID, let prompt = quitPrompt, prompt.token == token else { return nil }
    quitPrompt = nil
    return prompt
  }

  func recordQuit(_ app: NSRunningApplication, target: QuitCaskApp) {
    quitRequests[app] = target
  }

  func setReopenBeforeQuit(_ choice: Bool?) {
    updateQuit?.reopenBeforeQuit = choice
  }

  func beginReopening() {
    updateQuit?.isReopening = true
  }
}
