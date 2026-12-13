import Foundation

/// Keep the stored ID intact. Only comparisons collapse the official tap prefix.
struct HomebrewPackageName: Hashable {
  let type: String
  let fullName: String

  static let coreTap = "homebrew/core"
  static let caskTap = "homebrew/cask"
  var officialTap: String { type == "cask" ? Self.caskTap : Self.coreTap }
  var id: String { type + ":" + fullName }
  var token: String {
    guard let slash = fullName.lastIndex(of: "/") else { return fullName }
    return String(fullName[fullName.index(after: slash)...])
  }
  var tap: String { fullName.lastIndex(of: "/").map { String(fullName[..<$0]) } ?? officialTap }
  var qualifiedName: String { fullName.contains("/") ? fullName : officialTap + "/" + fullName }
  var isOfficial: Bool { tap == officialTap }
  var normalizedName: String {
    guard fullName.contains("/") else { return fullName }
    let prefix = officialTap + "/"
    return fullName.hasPrefix(prefix) ? String(fullName.dropFirst(prefix.count)) : fullName
  }

  // The spelling used by a snapshot is preserved by id. Indexes compare type and origin.
  static func == (lhs: Self, rhs: Self) -> Bool {
    lhs.type == rhs.type && lhs.normalizedName == rhs.normalizedName
  }

  func hash(into hasher: inout Hasher) {
    hasher.combine(type)
    hasher.combine(normalizedName)
  }

  func sharesTap(with other: Self) -> Bool { type == other.type && tap == other.tap }

  func matches(name: String, tap source: Any?) -> Bool {
    guard name == token else { return false }
    guard let source, !(source is NSNull) else { return true }
    return source as? String == tap
  }

  // Both embedded Homebrew scripts must resolve the same rack as the Swift plan.
  static let rubyFormulaQualifier = #"""
    qualified = ->(ref) { ref.include?("/") ? ref : "\#(coreTap)/#{ref}" }
    """#

  static func formula(_ name: String) -> Self { Self(type: "formula", fullName: name) }

  private static let part = "[a-zA-Z0-9][a-zA-Z0-9@+_.-]*"
  static let pattern = "\\A(?:\(part)/\(part)/)?\(part)\\z"
  static func isValid(_ name: String) -> Bool {
    name.range(of: pattern, options: .regularExpression) != nil
  }
}

extension HomebrewPackageName {
  /// A short name alone is not an official package when metadata identifies an external tap.
  init?(type: String, name: String, fullName: Any?, tap: Any?) {
    let reported: String
    if let fullName {
      guard let value = fullName as? String else { return nil }
      reported = value
    } else if let source = tap as? String, source != Self(type: type, fullName: name).officialTap {
      reported = source + "/" + name
    } else {
      reported = name
    }
    self.init(type: type, fullName: reported)
    guard Self.isValid(reported), matches(name: name, tap: tap) else { return nil }
  }

  init?(id: String) {
    let parts = id.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
    guard parts.count == 2, parts[0] == "formula" || parts[0] == "cask",
      Self.isValid(String(parts[1])) else { return nil }
    self.init(type: String(parts[0]), fullName: String(parts[1]))
  }
}
