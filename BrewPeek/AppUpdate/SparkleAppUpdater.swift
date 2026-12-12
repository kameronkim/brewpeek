import Cocoa
import CryptoKit
import Sparkle

private extension AppRelease {
  init(item: SUAppcastItem) {
    self.init(version: item.displayVersionString, build: item.versionString,
      downloadable: !item.isInformationOnlyUpdate && item.fileURL != nil)
  }
}

extension AppUpdateResult {
  init(discovered release: AppRelease, signingStatus: SPUAppcastSigningValidationStatus, requiresSignedFeed: Bool) {
    // Sparkle can still report an item after a feed signature failure.
    if signingStatus == .succeeded || (signingStatus == .skipped && !requiresSignedFeed) {
      self = .available(release)
    } else {
      self = .unavailable
    }
  }
}

enum AppInstallOfferAction {
  case keep, discard, recheck

  static func forCompletion(error: NSError?, driverAction: Self) -> Self {
    if driverAction != .keep { return driverAction }
    guard let error, error.domain == SUSparkleErrorDomain else { return .keep }
    if error.code == SUError.noUpdateError.rawValue { return .recheck }
    // Sparkle wraps feed signature failures in an appcast parse error.
    if error.code == SUError.appcastParseError.rawValue,
      let cause = error.userInfo[NSUnderlyingErrorKey] as? NSError,
      cause.domain == SUSparkleErrorDomain, cause.code == SUError.validationError.rawValue {
      return .discard
    }
    return .keep
  }
}

/// Keep Sparkle's download, cancellation and error windows. One explicit approval covers
/// downloading this exact build and relaunching it when the verified installer is ready.
@MainActor
final class AppInstallDriver: SPUStandardUserDriver {
  var requested: (release: AppRelease, feedURL: URL)?
  var beforeRelaunch: ((@escaping () -> Void) -> Void)?
  private var accepted = false
  private(set) var offerAction: AppInstallOfferAction = .keep

  func validate(_ found: AppRelease, signatureVerified: Bool) throws {
    guard signatureVerified else {
      offerAction = .discard
      throw NSError(domain: "BrewPeek.AppUpdate", code: 2, userInfo: [
        NSLocalizedDescriptionKey: NSLocalizedString("The update feed signature could not be verified.", comment: "")
      ])
    }
    guard let requested, requested.release.downloadable else { throw CocoaError(.userCancelled) }
    guard found == requested.release else {
      offerAction = .recheck
      throw NSError(domain: "BrewPeek.AppUpdate", code: 1, userInfo: [
        NSLocalizedDescriptionKey: NSLocalizedString("The available update changed. BrewPeek will check again.", comment: "")
      ])
    }
  }

  override func showUpdateFound(with appcastItem: SUAppcastItem, state: SPUUserUpdateState,
    reply: @escaping (SPUUserUpdateChoice) -> Void) {
    // The standard offer normally closes its checking window. Our button replaces that offer.
    super.dismissUpdateInstallation()
    let found = AppRelease(item: appcastItem)
    accepted = offerAction == .keep && (try? validate(found, signatureVerified: appcastItem.signingValidationStatus == .succeeded)) != nil
    reply(accepted ? .install : .dismiss)
  }

  override func showReady(toInstallAndRelaunch reply: @escaping (SPUUserUpdateChoice) -> Void) {
    guard accepted, let requested else { reply(.dismiss); return }
    guard let beforeRelaunch else { reply(.install); return }
    beforeRelaunch { [weak self] in
      reply(self?.accepted == true && self?.requested?.release == requested.release ? .install : .dismiss)
    }
  }

  func rejectResumedOffer() {
    offerAction = .recheck
  }

  func reset() {
    accepted = false
    beforeRelaunch = nil
    requested = nil
    offerAction = .keep
  }
}

@MainActor
final class SparkleAppUpdater: NSObject, SPUUpdaterDelegate {
  private let bundle: Bundle
  private(set) lazy var driver = AppInstallDriver(hostBundle: bundle, delegate: nil)
  private lazy var updater = makeUpdater()
  private var startedFeed: URL?
  private var probeFeed: URL?

  private func makeUpdater() -> SPUUpdater {
    SPUUpdater(hostBundle: bundle, applicationBundle: bundle, userDriver: driver, delegate: self)
  }
  private var checkCompletion: ((AppUpdateResult) -> Void)?
  private var installCompletion: ((AppInstallOfferAction) -> Void)?
  private(set) var discoveryResult: AppUpdateResult = .unavailable

  private let preferences: UserDefaults
  private var freshItem: SUAppcastItem?

  init(bundle: Bundle = .main, preferences: UserDefaults = .standard) {
    self.bundle = bundle
    self.preferences = preferences
  }

  private var requiresSignedFeed: Bool {
    bundle.object(forInfoDictionaryKey: "SURequireSignedFeed") as? Bool == true
  }

  var cacheKey: String {
    cacheKey(for: updater.feedURL)
  }

  private func cacheKey(for feedURL: URL?) -> String {
    let fields = [feedURL?.absoluteString ?? "",
      bundle.object(forInfoDictionaryKey: "SUPublicEDKey") as? String ?? "",
      String(requiresSignedFeed),
      String(bundle.object(forInfoDictionaryKey: "SUVerifyUpdateBeforeExtraction") as? Bool == true)]
    let identity = fields.map { "\($0.utf8.count):\($0)" }.joined()
    let digest = Data(SHA256.hash(data: Data(identity.utf8))).base64EncodedString()
    return "appVersionCheck." + digest
  }

  private(set) lazy var installationConfigured: Bool = {
    guard let key = bundle.object(forInfoDictionaryKey: "SUPublicEDKey") as? String,
      Data(base64Encoded: key)?.count == 32 else { return false }
    return requiresSignedFeed &&
      bundle.object(forInfoDictionaryKey: "SUVerifyUpdateBeforeExtraction") as? Bool == true
  }()

  private func start(for feed: URL) throws {
    guard startedFeed != feed else { return }
    // Sparkle retains deferred downloads on the updater instance, ahead of its next feed lookup.
    if startedFeed != nil {
      updater = makeUpdater()
      startedFeed = nil
    }
    try updater.start()
    startedFeed = feed
  }

  func check(_ completed: @escaping (AppUpdateResult) -> Void) {
    guard checkCompletion == nil, installCompletion == nil, !updater.sessionInProgress,
      let feed = updater.feedURL else { completed(.unavailable); return }
    do { try start(for: feed) } catch { completed(.unavailable); return }
    probeFeed = feed
    checkCompletion = completed
    discoveryResult = .unavailable
    updater.checkForUpdateInformation()
  }

  func install(_ release: AppRelease, offerKey: String, completed: @escaping (AppInstallOfferAction) -> Void) throws {
    guard installationConfigured, release.downloadable, checkCompletion == nil,
      installCompletion == nil, !updater.sessionInProgress else { throw CocoaError(.featureUnsupported) }
    guard let feedURL = updater.feedURL, cacheKey(for: feedURL) == offerKey else {
      completed(.recheck)
      return
    }
    try start(for: feedURL)
    guard updater.canCheckForUpdates else { throw CocoaError(.featureUnsupported) }
    driver.requested = (release, feedURL)
    installCompletion = completed
    updater.checkForUpdates()
  }

  func feedURLString(for updater: SPUUpdater) -> String? {
    (driver.requested?.feedURL ?? probeFeed)?.absoluteString
  }

  func updater(_ updater: SPUUpdater, mayPerform updateCheck: SPUUpdateCheck) throws {
    guard updater === self.updater else { throw CocoaError(.userCancelled) }
    if updateCheck == .updateInformation, checkCompletion != nil { return }
    if updateCheck == .updates, driver.requested != nil { return }
    throw CocoaError(.userCancelled)
  }

  func updater(_ updater: SPUUpdater, shouldProceedWithUpdate item: SUAppcastItem,
    updateCheck: SPUUpdateCheck) throws {
    if updateCheck == .updates {
      try driver.validate(AppRelease(item: item), signatureVerified: item.signingValidationStatus == .succeeded)
    }
    // Sparkle calls this for a freshly read feed and skips it when resuming.
    freshItem = item
  }

  func updater(_ updater: SPUUpdater, didFindValidUpdate item: SUAppcastItem) {
    let fresh = freshItem === item
    freshItem = nil
    if !fresh && !canResume(item) {
      if driver.requested != nil { driver.rejectResumedOffer() }
      discoveryResult = .pendingUpdate
      return
    }
    discoveryResult = AppUpdateResult(discovered: AppRelease(item: item),
      signingStatus: item.signingValidationStatus, requiresSignedFeed: requiresSignedFeed)
  }

  private func downloadRecord(for item: SUAppcastItem) -> [String: String]? {
    guard item.signingValidationStatus == .succeeded, let url = item.fileURL else { return nil }
    let enclosure = item.propertiesDictionary["enclosure"] as? [String: Any]
    return ["feed": cacheKey, "url": url.absoluteString, "build": item.versionString,
      "version": item.displayVersionString, "signature": enclosure?["sparkle:edSignature"] as? String ?? ""]
  }

  func updater(_ updater: SPUUpdater, didDownloadUpdate item: SUAppcastItem) {
    guard driver.requested != nil, let record = downloadRecord(for: item) else { return }
    preferences.set(record, forKey: "appUpdate.lastDownload")
  }

  private func canResume(_ item: SUAppcastItem) -> Bool {
    guard let record = downloadRecord(for: item) else { return false }
    return record == preferences.dictionary(forKey: "appUpdate.lastDownload") as? [String: String]
  }

  func updater(_ updater: SPUUpdater, didFinishUpdateCycleFor updateCheck: SPUUpdateCheck, error: Error?) {
    guard updater === self.updater else { return }
    freshItem = nil
    let error = error as NSError?
    let noUpdate = error.map { $0.domain == SUSparkleErrorDomain && $0.code == SUError.noUpdateError.rawValue } ?? false
    if updateCheck == .updates {
      let completed = installCompletion
      installCompletion = nil
      let action = AppInstallOfferAction.forCompletion(error: error, driverAction: driver.offerAction)
      driver.reset()
      completed?(action)
    } else if updateCheck == .updateInformation {
      let callback = checkCompletion
      checkCompletion = nil
      probeFeed = nil
      if discoveryResult == .pendingUpdate && error == nil {
        // Drop any in-memory deferred item before retrying; an external installer keeps ownership of its work.
        self.updater = makeUpdater()
        startedFeed = nil
      }
      if error != nil {
        callback?(noUpdate ? .current : .unavailable)
      } else {
        callback?(discoveryResult)
      }
    }
  }
}
