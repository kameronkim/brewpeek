import Foundation
import Sparkle

enum AppUpdateResult: Equatable {
  case available(String)
  case current
  case unavailable

  var availableVersion: String? {
    if case .available(let version) = self { return version }
    return nil
  }
}

@MainActor
final class AppUpdateCheck {
  typealias Probe = (@escaping (AppUpdateResult) -> Void) -> Void
  private let preferences: UserDefaults
  private let installedBuild: String
  private let probe: Probe
  private let cacheKey = "appVersionCheck"
  private(set) var availableVersion: String?
  private var checking = false
  private var manualRequested = false

  init(preferences: UserDefaults, installedBuild: String, probe: @escaping Probe) {
    self.preferences = preferences
    self.installedBuild = installedBuild
    self.probe = probe
  }

  func check(manual: Bool, completed: @escaping (AppUpdateResult, Bool) -> Void) {
    if checking {
      manualRequested = manualRequested || manual
      return
    }
    if !manual, let cached = preferences.dictionary(forKey: cacheKey),
      cached["installedBuild"] as? String == installedBuild,
      let checked = cached["checked"] as? Date,
      (0..<86400).contains(Date().timeIntervalSince(checked))
    {
      availableVersion = cached["availableVersion"] as? String
      completed(availableVersion.map(AppUpdateResult.available) ?? .current, false)
      return
    }
    checking = true
    manualRequested = manual
    probe { [weak self] result in
      guard let self else { return }
      let notify = self.manualRequested
      self.checking = false
      self.manualRequested = false
      self.availableVersion = result.availableVersion
      if result == .unavailable {
        self.preferences.removeObject(forKey: self.cacheKey)
      } else {
        var saved: [String: Any] = ["checked": Date(), "installedBuild": self.installedBuild]
        saved["availableVersion"] = result.availableVersion
        self.preferences.set(saved, forKey: self.cacheKey)
      }
      completed(result, notify)
    }
  }
}

/// Sparkle selects the newest applicable build from the same appcast used for installation.
@MainActor
final class SparkleVersionProbe: NSObject, SPUUpdaterDelegate {
  private let bundle: Bundle
  private lazy var updater = SPUUpdater(
    hostBundle: bundle, applicationBundle: bundle,
    userDriver: SPUStandardUserDriver(hostBundle: bundle, delegate: nil), delegate: self)
  private var started = false
  private var completion: ((AppUpdateResult) -> Void)?
  private var candidate: String?

  init(bundle: Bundle = .main) { self.bundle = bundle }

  func check(_ completion: @escaping (AppUpdateResult) -> Void) {
    do {
      if !started {
        try updater.start()
        started = true
      }
    } catch {
      completion(.unavailable)
      return
    }
    self.completion = completion
    candidate = nil
    updater.checkForUpdateInformation()
  }

  func updater(_ updater: SPUUpdater, mayPerform updateCheck: SPUUpdateCheck) throws {
    guard updateCheck == .updateInformation else { throw CocoaError(.userCancelled) }
  }

  func updater(_ updater: SPUUpdater, didFindValidUpdate item: SUAppcastItem) {
    candidate = item.displayVersionString
  }

  func updater(_ updater: SPUUpdater, didFinishUpdateCycleFor updateCheck: SPUUpdateCheck, error: Error?) {
    guard updateCheck == .updateInformation else { return }
    let callback = completion
    completion = nil
    if let error = error as NSError? {
      callback?(error.domain == SUSparkleErrorDomain && error.code == SUError.noUpdateError.rawValue
        ? .current : .unavailable)
    } else {
      callback?(candidate.map(AppUpdateResult.available) ?? .unavailable)
    }
  }
}
