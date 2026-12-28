import AppKit

/// The containing app queries Service Management. The helper never infers approval from a preference.
package enum LoginStatus: Int32 {
  case unavailable = 10, off, approval, enabled

  package var registered: Bool { self == .approval || self == .enabled }

  package func display(in item: NSMenuItem) {
    item.title = NSLocalizedString(
      self == .approval ? "Launch at Login (Approval Required)…" : "Launch at Login", comment: "")
    item.state = self == .approval ? .mixed : self == .enabled ? .on : .off
    item.toolTip = self == .unavailable
      ? NSLocalizedString("Requires macOS 13 or later and an available login item.", comment: "") : nil
  }
}
