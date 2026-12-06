import Cocoa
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

/// Keep Sparkle's download, cancellation and error windows. One explicit approval covers
/// downloading this exact build and relaunching it when the verified installer is ready.
@MainActor
final class AppInstallDriver: SPUStandardUserDriver {
  var requested: AppRelease?
  private var accepted = false
  private(set) var offerChanged = false

  func validate(_ found: AppRelease, signatureVerified: Bool) throws {
    guard signatureVerified else {
      throw NSError(domain: "BrewPeek.AppUpdate", code: 2, userInfo: [
        NSLocalizedDescriptionKey: NSLocalizedString("The update feed signature could not be verified.", comment: "")
      ])
    }
    guard let requested, requested.downloadable else { throw CocoaError(.userCancelled) }
    guard found == requested else {
      offerChanged = true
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
    offerChanged = false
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
  private var installCompletion: ((_ offerChanged: Bool) -> Void)?
  private var discoveryResult: AppUpdateResult = .unavailable

  init(bundle: Bundle = .main) { self.bundle = bundle }

  private var requiresSignedFeed: Bool {
    bundle.object(forInfoDictionaryKey: "SURequireSignedFeed") as? Bool == true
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

  func install(_ release: AppRelease, completed: @escaping (_ offerChanged: Bool) -> Void) throws {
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
      let offerChanged = driver.offerChanged || noUpdate
      driver.reset()
      completed?(offerChanged)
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
