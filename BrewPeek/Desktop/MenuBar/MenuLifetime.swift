import AppKit
import MenuBarKit

/// Wait for both an outstanding Launch Services request and the previous helper before replacement.
final class MenuLifetime {
  let files: MenuBar
  let bundle: MenuBundle?
  private var pause: MenuPause?
  private var launching = false
  private(set) var stopping = false

  init(files: MenuBar, bundle: MenuBundle? = MenuBundle(app: Bundle.main.bundleURL)) {
    self.files = files
    self.bundle = bundle
  }

  var running: Bool { launching || bundle?.runningHelper != nil }

  func start(onError: @escaping (Error) -> Void) {
    guard let bundle, !stopping, !running, files.canLaunch else { return }
    launching = true
    bundle.open(bundle.helper, activate: false) { [weak self] error in
      guard let self else { return }
      self.launching = false
      if self.stopping || !self.files.canLaunch { self.stop() }
      else if let error { onError(error) }
    }
  }

  func stop() { _ = bundle?.runningHelper?.terminate() }

  func suspend(_ completion: @escaping (Bool) -> Void) {
    guard !stopping else { completion(false); return }
    do {
      if files.enabled { pause = try MenuPause(files: files) }
    } catch { completion(false); return }

    files.clearLoginRecovery()
    stopping = true
    stop()
    let deadline = ProcessInfo.processInfo.systemUptime + 5
    func waitForExit() {
      if !running {
        stopping = false
        completion(true)
      } else if ProcessInfo.processInfo.systemUptime >= deadline {
        resume()
        completion(false)
      } else {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05, execute: waitForExit)
      }
    }
    waitForExit()
  }

  func resume() {
    stopping = false
    pause = nil
  }
}
