import Darwin
import Foundation

enum CaskApps {
  /// Map Launch Services categories into the inventory's shared filter labels.
  static func category(for identifier: String?) -> String? {
    let prefix = "public.app-category."
    guard let identifier, identifier.hasPrefix(prefix) else { return nil }
    let kind = identifier.dropFirst(prefix.count)
    switch kind {
    case "developer-tools": return "Development"
    case "utilities": return "Utility"
    case "video", "music", "photography": return "Media"
    case "graphics-design": return "Graphics & Design"
    case "healthcare-fitness": return "Health & Fitness"
    case "social-networking": return "Social Networking"
    case "games", "action-games", "adventure-games", "arcade-games", "board-games", "card-games",
      "casino-games", "dice-games", "educational-games", "family-games", "kids-games",
      "music-games", "puzzle-games", "racing-games", "role-playing-games", "simulation-games",
      "sports-games", "strategy-games", "trivia-games", "word-games":
      return "Games"
    case "books", "business", "education", "entertainment", "finance", "lifestyle", "medical",
      "news", "productivity", "reference", "sports", "travel", "weather":
      return kind.capitalized
    default: return nil
    }
  }

  private static func target(_ artifact: Record) -> String? {
    guard let arguments = artifact["app"] as? [Any], let source = arguments.first as? String,
      !source.isEmpty
    else { return nil }
    if let resolved = artifact["target"] as? String, !resolved.isEmpty { return resolved }
    if let renamed = arguments.dropFirst().compactMap({ ($0 as? Record)?["target"] as? String })
      .first, !renamed.isEmpty
    {
      return renamed
    }
    return (source as NSString).lastPathComponent
  }
  static func needsAppDirectory(_ cask: Record) -> Bool {
    (cask["artifacts"] as? [Record] ?? []).compactMap(target).contains {
      !$0.hasPrefix("/") && !$0.hasPrefix("~")
    }
  }
  private static func appDirectory(_ cask: Record, caskroom: String?) -> String {
    guard let caskroom, let token = cask["token"] as? String,
      token.range(of: #"^[a-zA-Z0-9][a-zA-Z0-9@+_.-]*$"#, options: .regularExpression) != nil,
      let data = try? Data(
        contentsOf: URL(fileURLWithPath: caskroom)
          .appendingPathComponent(token).appendingPathComponent(".metadata/config.json")),
      let config = (try? JSONSerialization.jsonObject(with: data)) as? Record
    else { return "/Applications" }
    for layer in ["explicit", "env", "default"] {
      if let directory = (config[layer] as? Record)?["appdir"] as? String, !directory.isEmpty {
        let expanded = (directory as NSString).expandingTildeInPath
        if expanded.hasPrefix("/") { return expanded }
      }
    }
    return "/Applications"
  }
  static func paths(_ cask: Record, caskroom: String? = nil) -> [String] {
    let targets = (cask["artifacts"] as? [Record] ?? []).compactMap(target)
    var directory: String?
    var seen = Set<String>()
    return targets.compactMap { target in
      let expanded = (target as NSString).expandingTildeInPath
      let url: URL
      if expanded.hasPrefix("/") {
        url = URL(fileURLWithPath: expanded)
      } else {
        if directory == nil { directory = appDirectory(cask, caskroom: caskroom) }
        url = URL(fileURLWithPath: directory!).appendingPathComponent(expanded)
      }
      let path = url.standardizedFileURL.path
      return seen.insert(path).inserted ? path : nil
    }
  }
  static func matches(_ path: String, running url: URL) -> Bool {
    guard path.hasPrefix("/"), url.isFileURL else { return false }
    let installed = URL(fileURLWithPath: path).standardizedFileURL.resolvingSymlinksInPath()
    let running = url.standardizedFileURL.resolvingSymlinksInPath()
    if installed == running { return true }
    // File identity also handles equivalent spellings on case-insensitive volumes.
    var expected = stat()
    var actual = stat()
    guard stat(installed.path, &expected) == 0, stat(running.path, &actual) == 0 else {
      return false
    }
    return expected.st_dev == actual.st_dev && expected.st_ino == actual.st_ino
  }
}
