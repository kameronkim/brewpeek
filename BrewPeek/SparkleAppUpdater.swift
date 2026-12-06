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
  var requested: AppRelease?
  private var accepted = false
  private(set) var offerAction: AppInstallOfferAction = .keep

  func validate(_ found: AppRelease, signatureVerified: Bool) throws {
    guard signatureVerified else {
      offerAction = .discard
      throw NSError(domain: "BrewPeek.AppUpdate", code: 2, userInfo: [
        NSLocalizedDescriptionKey: NSLocalizedString("The update feed signature could not be verified.", comment: "")
      ])
    }
    guard let requested, requested.downloadable else { throw CocoaError(.userCancelled) }
    guard found == requested else {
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
    accepted = (try? validate(found, signatureVerified: appcastItem.signingValidationStatus == .succeeded)) != nil
    reply(accepted ? .install : .dismiss)
  }

  override func showReady(toInstallAndRelaunch reply: @escaping (SPUUserUpdateChoice) -> Void) {
    reply(accepted && requested != nil ? .install : .dismiss)
  }

  func reset() {
    accepted = false
    requested = nil
    offerAction = .keep
  }
}

@MainActor
final class SparkleAppUpdater: NSObject, SPUUpdaterDelegate {
  private let bundle: Bundle
  private lazy var driver = AppInstallDriver(hostBundle: bundle, delegate: nil)
  private lazy var updater = SPUUpdater(hostBundle: bundle, applicationBundle: bundle,
    userDriver: driver, delegate: self)
  private var started = false
  private var checkCompletion: ((AppUpdateResult) -> Void)?
  private var installCompletion: ((AppInstallOfferAction) -> Void)?
  private var discoveryResult: AppUpdateResult = .unavailable

  init(bundle: Bundle = .main) { self.bundle = bundle }

  private var requiresSignedFeed: Bool {
    bundle.object(forInfoDictionaryKey: "SURequireSignedFeed") as? Bool == true
  }

  var cacheKey: String {
    let fields = [updater.feedURL?.absoluteString ?? "",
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

  private func start() throws {
    guard !started else { return }
    try updater.start()
    started = true
  }

  func check(_ completed: @escaping (AppUpdateResult) -> Void) {
    do { try start() } catch { completed(.unavailable); return }
    guard checkCompletion == nil, installCompletion == nil, !updater.sessionInProgress else { completed(.unavailable); return }
    checkCompletion = completed
    discoveryResult = .unavailable
    updater.checkForUpdateInformation()
  }

  func install(_ release: AppRelease, completed: @escaping (AppInstallOfferAction) -> Void) throws {
    guard installationConfigured, release.downloadable, checkCompletion == nil,
      installCompletion == nil else { throw CocoaError(.featureUnsupported) }
    try start()
    guard updater.canCheckForUpdates else { throw CocoaError(.featureUnsupported) }
    driver.requested = release
    installCompletion = completed
    updater.checkForUpdates()
  }

  func updater(_ updater: SPUUpdater, mayPerform updateCheck: SPUUpdateCheck) throws {
    if updateCheck == .updateInformation, checkCompletion != nil { return }
    if updateCheck == .updates, driver.requested != nil { return }
    throw CocoaError(.userCancelled)
  }

  func updater(_ updater: SPUUpdater, shouldProceedWithUpdate item: SUAppcastItem,
    updateCheck: SPUUpdateCheck) throws {
    guard updateCheck == .updates else { return }
    try driver.validate(AppRelease(item: item), signatureVerified: item.signingValidationStatus == .succeeded)
  }

  func updater(_ updater: SPUUpdater, didFindValidUpdate item: SUAppcastItem) {
    discoveryResult = AppUpdateResult(discovered: AppRelease(item: item),
      signingStatus: item.signingValidationStatus, requiresSignedFeed: requiresSignedFeed)
  }

  func updater(_ updater: SPUUpdater, didFinishUpdateCycleFor updateCheck: SPUUpdateCheck, error: Error?) {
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
      if error != nil {
        callback?(noUpdate ? .current : .unavailable)
      } else {
        callback?(discoveryResult)
      }
    }
  }
}
