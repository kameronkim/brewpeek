import Foundation
import MenuBarKit
import ServiceManagement

struct LoginItem {
  let status: () -> LoginStatus
  let register: () throws -> Void
  let unregister: () throws -> Void
  let openSettings: () -> Void

  static func system(_ bundle: MenuBundle?) -> Self {
    guard #available(macOS 13, *), let bundle else {
      return Self(status: { .unavailable }, register: {}, unregister: {}, openSettings: {})
    }
    let service = SMAppService.loginItem(identifier: bundle.helperID)
    return Self(status: { mappedStatus(service.status) },
      register: { try service.register() }, unregister: { try service.unregister() },
      openSettings: { SMAppService.openSystemSettingsLoginItems() })
  }

  @available(macOS 13, *)
  static func mappedStatus(_ status: SMAppService.Status) -> LoginStatus {
    switch status {
    case .enabled: return .enabled
    case .requiresApproval: return .approval
    // A verified, embedded item may not have a service record until its first registration.
    case .notFound, .notRegistered: return .off
    @unknown default: return .unavailable
    }
  }

  /// A delayed menu action names its intended state. It must never invert a newer choice.
  func set(_ enabled: Bool) throws {
    let current = status()
    if enabled {
      guard current != .unavailable else { throw CocoaError(.featureUnsupported) }
      if current == .off {
        do { try register() }
        catch { if status() != .approval { throw error } }
      }
      if status() == .approval { openSettings() }
    } else if current.registered {
      try unregister()
    }
  }

  // Older installations have no marker when the user disabled the menu bar.
  // Only initialize a new data directory, before the first inventory refresh.
  func prepareFirstLaunch(_ files: MenuBar) throws -> Bool {
    guard !FileManager.default.fileExists(atPath: files.directory.path) else { return false }
    try files.setEnabled(true)
    return status() == .off
  }

  func disableMenu(_ files: MenuBar) throws {
    try set(false)
    try files.setEnabled(false)
  }

  func removingApp(_ remove: () throws -> Void) throws {
    let previous = status()
    try set(false)
    do { try remove() }
    catch {
      if previous.registered {
        let failure = error
        do { try register() }
        catch {
          throw InventoryError(message: failure.localizedDescription + "\n" + error.localizedDescription)
        }
      }
      throw error
    }
  }
}
