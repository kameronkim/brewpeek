import Foundation

struct AppRelease: Equatable, Codable {
  let version: String
  let build: String
  let downloadable: Bool
}

enum AppUpdateResult: Equatable {
  case available(AppRelease)
  case current
  case unavailable

  var release: AppRelease? {
    if case .available(let release) = self { return release }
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
  private(set) var release: AppRelease?
  private(set) var checking = false
  private var manualRequested = false

  init(preferences: UserDefaults, installedBuild: String, probe: @escaping Probe) {
    self.preferences = preferences
    self.installedBuild = installedBuild
    self.probe = probe
  }

  func invalidateOffer() {
    release = nil
    preferences.removeObject(forKey: cacheKey)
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
      if let data = cached["checkedRelease"] as? Data,
        let cachedRelease = try? PropertyListDecoder().decode(AppRelease.self, from: data) {
        release = cachedRelease
        completed(.available(cachedRelease), false)
        return
      }
      // Older offers predate the feed-signing check. Only reuse a cached negative in their absence.
      if cached["checkedRelease"] == nil && cached["release"] == nil && cached["availableVersion"] == nil {
        release = nil
        completed(.current, false)
        return
      }
    }
    checking = true
    manualRequested = manual
    probe { [weak self] result in
      guard let self else { return }
      let notify = self.manualRequested
      self.checking = false
      self.manualRequested = false
      self.release = result.release
      if result == .unavailable {
        self.preferences.removeObject(forKey: self.cacheKey)
      } else {
        var saved: [String: Any] = ["checked": Date(), "installedBuild": self.installedBuild]
        if let release = result.release {
          saved["checkedRelease"] = try? PropertyListEncoder().encode(release)
        }
        self.preferences.set(saved, forKey: self.cacheKey)
      }
      completed(result, notify)
    }
  }
}
