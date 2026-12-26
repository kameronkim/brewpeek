import AppKit
import MenuBarKit

/// The helper owns one deadline. The visible application gets first refusal on every check.
final class PackageMonitor: NSObject {
  private let files: MenuBar
  private let bundle: MenuBundle
  private var timer: Timer?
  private var worker: Process?
  private var waitingForApp = false
  private var retryAfter: Date?
  private var stopping = false
  var didChange: (() -> Void)?
  var checking: Bool { worker != nil || waitingForApp }
  var postponed: Bool { retryAfter != nil }
  private(set) var result = PackageCheck()

  init(files: MenuBar, bundle: MenuBundle) {
    self.files = files
    self.bundle = bundle
    super.init()
    NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(reschedule),
      name: NSWorkspace.didWakeNotification, object: nil)
    NotificationCenter.default.addObserver(self, selector: #selector(reschedule),
      name: .NSSystemClockDidChange, object: nil)
  }

  func readResult() {
    guard !stopping else { return }
    let previous = result
    result = files.read()
    if waitingForApp {
      waitingForApp = false
      retryAfter = previous == result ? Date().addingTimeInterval(PackageCheck.deferBusy) : nil
    } else if previous != result { retryAfter = nil }
    didChange?()
    reschedule()
  }

  @objc private func reschedule() {
    guard !stopping, !checking else { return }
    guard files.canLaunch else { NSApp.terminate(nil); return }
    let due = result.nextCheck(now: Date(), deferredUntil: retryAfter)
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
    retryAfter = nil
    do {
      if bundle.runningApp != nil {
        waitingForApp = true
        schedule(at: Date().addingTimeInterval(195)) { $0.readResult() }
        try files.requestCheck()
      } else {
        let process = MenuCommand.check.process(in: bundle)
        process.terminationHandler = { [weak self, result] task in
          DispatchQueue.main.async { self?.finished(task, startingWith: result) }
        }
        try process.run()
        worker = process
      }
      didChange?()
    } catch {
      waitingForApp = false
      retryAfter = Date().addingTimeInterval(PackageCheck.deferBusy)
      files.markFailed()
      readResult()
    }
  }

  private func finished(_ task: Process, startingWith initial: PackageCheck) {
    guard worker === task else { return }
    worker = nil
    if stopping { NSApp.reply(toApplicationShouldTerminate: true); return }
    if task.terminationReason == .exit && task.terminationStatus == MenuCommand.deferred {
      retryAfter = Date().addingTimeInterval(PackageCheck.deferBusy)
    } else if task.terminationStatus != 0, files.read() == initial {
      retryAfter = Date().addingTimeInterval(PackageCheck.deferBusy)
      files.markFailed()
    }
    readResult()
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
