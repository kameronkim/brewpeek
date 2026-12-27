import AppKit
import MenuBarKit

/// The helper owns one deadline. The visible application gets first refusal on every check.
final class PackageMonitor: NSObject {
  private let files: MenuBar
  private let bundle: MenuBundle
  private var timer: Timer?
  private var worker: Process?
  private var waitingForApp = false
  private var state = PackageCheckSchedule()
  private var stopping = false
  var didChange: (() -> Void)?
  var checking: Bool { worker != nil || waitingForApp }
  var postponed: Bool { !checking && state.deferredUntil != nil }
  var result: PackageCheck { state.result }

  init(files: MenuBar, bundle: MenuBundle) {
    self.files = files
    self.bundle = bundle
    super.init()
    NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(reschedule),
      name: NSWorkspace.didWakeNotification, object: nil)
    NotificationCenter.default.addObserver(self, selector: #selector(reschedule),
      name: .NSSystemClockDidChange, object: nil)
  }

  func readResult(storageFailure: Bool = false) {
    // The worker may notify before its exit callback. Consume that result only once, at exit.
    guard !stopping, worker == nil else { return }
    let fallback: PackageCheckSchedule.Fallback
    if waitingForApp { fallback = storageFailure ? .failed : .busy }
    else { fallback = .none }
    waitingForApp = false
    receive(files.read(), fallback: fallback)
  }

  private func receive(_ check: PackageCheck, fallback: PackageCheckSchedule.Fallback) {
    state.receive(check, fallback: fallback)
    didChange?()
    reschedule()
  }

  @objc private func reschedule() {
    guard !stopping, !checking else { return }
    guard files.canLaunch else { NSApp.terminate(nil); return }
    let due = result.nextCheck(now: Date(), deferredUntil: state.deferredUntil)
    schedule(at: due) { $0.check() }
  }

  private func schedule(at date: Date, action: @escaping (PackageMonitor) -> Void) {
    timer?.invalidate()
    let next = Timer(fire: date, interval: 0, repeats: false) { [weak self] _ in
      if let self { action(self) }
    }
    next.tolerance = min(60, max(0, date.timeIntervalSinceNow / 10))
    RunLoop.main.add(next, forMode: .common)
    timer = next
  }

  func check() {
    guard !checking, !stopping else { return }
    guard files.canLaunch else { NSApp.terminate(nil); return }
    timer?.invalidate()
    do {
      if bundle.runningApp != nil {
        waitingForApp = true
        schedule(at: Date().addingTimeInterval(195)) { $0.readResult() }
        try files.requestCheck()
      } else {
        let process = MenuCommand.check.process(in: bundle)
        process.terminationHandler = { [weak self] task in
          DispatchQueue.main.async { self?.finished(task) }
        }
        try process.run()
        worker = process
      }
      didChange?()
    } catch {
      waitingForApp = false
      failed()
    }
  }

  private func failed() {
    files.markFailed()
    receive(files.read(), fallback: .failed)
  }

  private func finished(_ task: Process) {
    guard worker === task else { return }
    worker = nil
    if stopping { NSApp.reply(toApplicationShouldTerminate: true); return }
    let deferred = task.terminationReason == .exit && task.terminationStatus == MenuCommand.deferred
    let saved = files.read()
    if !deferred, task.terminationStatus != 0, saved == state.stored {
      failed()
    } else {
      // Even a successful command can fail to persist its result.
      receive(saved, fallback: deferred ? .busy : .failed)
    }
  }

  func stop() -> NSApplication.TerminateReply {
    guard !stopping else { return .terminateLater }
    stopping = true
    timer?.invalidate()
    guard let worker, worker.isRunning else { return .terminateNow }
    worker.terminate()
    return .terminateLater
  }
}
