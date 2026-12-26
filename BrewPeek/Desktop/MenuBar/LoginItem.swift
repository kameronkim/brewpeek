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
    return Self(status: {
      switch service.status {
      case .enabled: return .enabled
      case .requiresApproval: return .approval
      case .notRegistered: return .off
      default: return .unavailable
      }
    }, register: { try service.register() }, unregister: { try service.unregister() },
      openSettings: { SMAppService.openSystemSettingsLoginItems() })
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

  func disableMenu(_ files: MenuBar) throws {
    try set(false)
    try files.setEnabled(false)
  }
}
