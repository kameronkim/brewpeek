import Cocoa
import Sparkle

private extension AppRelease {
  init(item: SUAppcastItem) {
    self.init(version: item.displayVersionString, build: item.versionString,
      downloadable: !item.isInformationOnlyUpdate && item.fileURL != nil)
  }
}

/// Keep Sparkle's download, cancellation and error windows. One explicit approval covers
/// downloading this exact build and relaunching it when the verified installer is ready.
@MainActor
final class AppInstallDriver: SPUStandardUserDriver {
  var requested: AppRelease?
  private var accepted = false

  override func showUpdateFound(with appcastItem: SUAppcastItem, state: SPUUserUpdateState,
    reply: @escaping (SPUUserUpdateChoice) -> Void) {
    // The standard offer normally closes its checking window. Our button replaces that offer.
    super.dismissUpdateInstallation()
    let found = AppRelease(item: appcastItem)
    accepted = appcastItem.signingValidationStatus == .succeeded && found.downloadable && found == requested
    reply(accepted ? .install : .dismiss)
  }

  override func showReady(toInstallAndRelaunch reply: @escaping (SPUUserUpdateChoice) -> Void) {
    reply(accepted && requested != nil ? .install : .dismiss)
  }

  func reset() {
    accepted = false
    requested = nil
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
  private var installCompletion: (() -> Void)?
  private var candidate: AppRelease?

  init(bundle: Bundle = .main) { self.bundle = bundle }

  private(set) lazy var installationConfigured: Bool = {
    guard let key = bundle.object(forInfoDictionaryKey: "SUPublicEDKey") as? String,
      Data(base64Encoded: key)?.count == 32 else { return false }
    return bundle.object(forInfoDictionaryKey: "SURequireSignedFeed") as? Bool == true &&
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
    candidate = nil
    updater.checkForUpdateInformation()
  }

  func install(_ release: AppRelease, completed: @escaping () -> Void) throws {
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
    if item.signingValidationStatus != .succeeded {
      throw NSError(domain: "BrewPeek.AppUpdate", code: 2, userInfo: [
        NSLocalizedDescriptionKey: NSLocalizedString("The update feed signature could not be verified.", comment: "")
      ])
    }
    if AppRelease(item: item) != driver.requested {
      throw NSError(domain: "BrewPeek.AppUpdate", code: 1, userInfo: [
        NSLocalizedDescriptionKey: NSLocalizedString("The available update changed. Check for updates again.", comment: "")
      ])
    }
  }

  func updater(_ updater: SPUUpdater, didFindValidUpdate item: SUAppcastItem) {
    candidate = AppRelease(item: item)
  }

  func updater(_ updater: SPUUpdater, didFinishUpdateCycleFor updateCheck: SPUUpdateCheck, error: Error?) {
    if updateCheck == .updates {
      let completed = installCompletion
      installCompletion = nil
      driver.reset()
      completed?()
    } else if updateCheck == .updateInformation {
      let callback = checkCompletion
      checkCompletion = nil
      if let error = error as NSError? {
        callback?(error.domain == SUSparkleErrorDomain && error.code == SUError.noUpdateError.rawValue
          ? .current : .unavailable)
      } else {
        callback?(candidate.map(AppUpdateResult.available) ?? .unavailable)
      }
    }
  }
}
