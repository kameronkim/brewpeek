import Foundation

struct AppRelease: Equatable, Codable {
  let version: String
  let build: String
  let downloadable: Bool
}

enum AppUpdateResult: Equatable {
  case available(AppRelease)
  case current
  case pendingUpdate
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
  private let cacheKey: () -> String
  private(set) var offerKey: String?
  private let installedBuild: String
  private let probe: Probe
  private(set) var offerID: String?
  private var offeredRelease: AppRelease? {
    didSet {
      if oldValue != offeredRelease { offerID = offeredRelease == nil ? nil : UUID().uuidString }
    }
  }
  var release: AppRelease? {
    guard let offeredRelease, offerKey == cacheKey() else { return nil }
    return offeredRelease
  }
  private(set) var checking = false
  private(set) var retryOnRefresh = false
  private var manualRequested = false

  init(preferences: UserDefaults, installedBuild: String, cacheKey: @escaping () -> String, probe: @escaping Probe) {
    self.preferences = preferences
    self.cacheKey = cacheKey
    self.installedBuild = installedBuild
    self.probe = probe
  }

  func invalidateOffer() {
    if let offerKey { preferences.removeObject(forKey: offerKey) }
    offeredRelease = nil
    offerKey = nil
  }

  func check(manual: Bool, completed: @escaping (AppUpdateResult, Bool) -> Void) {
    if checking {
      manualRequested = manualRequested || manual
      return
    }
    let key = cacheKey()
    if offerKey != key { offeredRelease = nil }
    offerKey = key
    // A recent offer is a preview only. Always ask Sparkle before enabling installation.
    if !manual, let cached = preferences.dictionary(forKey: key),
      cached["installedBuild"] as? String == installedBuild,
      let checked = cached["checked"] as? Date,
      (0..<86400).contains(Date().timeIntervalSince(checked)),
      let data = cached["checkedRelease"] as? Data
    {
      offeredRelease = try? PropertyListDecoder().decode(AppRelease.self, from: data)
    }
    retryOnRefresh = false
    checking = true
    manualRequested = manual
    probe { [weak self] result in
      guard let self else { return }
      let notify = self.manualRequested
      self.checking = false
      self.manualRequested = false
      guard self.cacheKey() == key else {
        self.retryOnRefresh = true
        self.offeredRelease = nil
        completed(.unavailable, notify)
        return
      }
      self.retryOnRefresh = result == .unavailable
      self.offeredRelease = result.release
      if let release = result.release, let data = try? PropertyListEncoder().encode(release) {
        self.preferences.set([
          "checked": Date(), "installedBuild": self.installedBuild, "checkedRelease": data,
        ], forKey: key)
      } else {
        self.preferences.removeObject(forKey: key)
      }
      completed(result, notify)
    }
  }
}
