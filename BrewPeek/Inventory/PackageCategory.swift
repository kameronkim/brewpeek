import Foundation

enum PackageCategory {
  struct Catalog: Decodable {
    struct Rule: Decodable {
      let category: String
      let terms: [String]
    }

    let revision: Int
    let formula: [String: [String]]
    let cask: [String: [String]]
    let caskPrefixes: [String: String]
    let keywords: [Rule]
  }

  private static let catalog = try? JSONDecoder().decode(Catalog.self, from: Data(PackageResources.PackageCategories_json))
  static var revision: Int { catalog?.revision ?? 0 }

  private static func index(_ groups: [String: [String]]) -> [String: String] {
    var lookup: [String: String] = [:]
    for (category, names) in groups {
      for name in names { lookup[name] = category }
    }
    return lookup
  }

  private static let formulae = index(catalog?.formula ?? [:])
  private static let casks = index(catalog?.cask ?? [:])

  // The JSON contains literal phrases in priority order, not regular expressions.
  private static let rules: [(category: String, pattern: NSRegularExpression)] = (catalog?.keywords ?? []).compactMap { rule in
    let words = rule.terms.map(NSRegularExpression.escapedPattern).joined(separator: "|")
    guard !words.isEmpty,
      let pattern = try? NSRegularExpression(pattern: #"\b(?:\#(words))\b"#, options: .caseInsensitive)
    else { return nil }
    return (rule.category, pattern)
  }

  static func resolve(_ identity: HomebrewPackageName, description: String?, appCategory: String? = nil) -> String {
    if identity.isOfficial, let category = explicitCategory(identity) { return category }
    if let appCategory, appCategory != "Other" { return appCategory }
    guard let description, !description.isEmpty else { return "Other" }

    let range = NSRange(description.startIndex..., in: description)
    return rules.first { $0.pattern.firstMatch(in: description, range: range) != nil }?.category ?? "Other"
  }

  private static func explicitCategory(_ identity: HomebrewPackageName) -> String? {
    let token = identity.token
    let lookup = identity.type == "cask" ? casks : formulae
    if let exact = lookup[token] { return exact }
    if token.contains("@"), let version = token.range(of: #"@[0-9]+(?:\.[0-9]+)*$"#, options: .regularExpression),
      let base = lookup[String(token[..<version.lowerBound])] { return base }
    guard identity.type == "cask" else { return nil }
    return catalog?.caskPrefixes.first { token.hasPrefix($0.key) }?.value
  }
}
