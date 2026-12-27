import Darwin
import Foundation

enum CaskApps {
  /// Map Launch Services categories into the inventory's shared filter labels.
  static let categoriesByKind: [String: String] = {
    var categories = [
      "developer-tools": "Development", "utilities": "Utility",
      "video": "Media", "music": "Media", "photography": "Media",
      "graphics-design": "Graphics & Design", "healthcare-fitness": "Health & Fitness",
      "social-networking": "Social Networking",
    ]
    for kind in ["games", "action-games", "adventure-games", "arcade-games", "board-games", "card-games",
      "casino-games", "dice-games", "educational-games", "family-games", "kids-games",
      "music-games", "puzzle-games", "racing-games", "role-playing-games", "simulation-games",
      "sports-games", "strategy-games", "trivia-games", "word-games"] {
      categories[kind] = "Games"
    }
    for kind in ["books", "business", "education", "entertainment", "finance", "lifestyle", "medical",
      "news", "productivity", "reference", "sports", "travel", "weather"] {
      categories[kind] = kind.capitalized
    }
    return categories
  }()

  static func category(for identifier: String?) -> String? {
    let prefix = "public.app-category."
    guard let identifier, identifier.hasPrefix(prefix) else { return nil }
    return categoriesByKind[String(identifier.dropFirst(prefix.count))]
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
  /// File identity is valid only for this check; rebuild it when the user retries.
  struct AppIdentity {
    private let resolved: URL
    private let file: (device: dev_t, inode: ino_t)?

    init?(_ url: URL) {
      guard url.isFileURL else { return nil }
      resolved = url.standardizedFileURL.resolvingSymlinksInPath()
      var info = stat()
      file = stat(resolved.path, &info) == 0 ? (info.st_dev, info.st_ino) : nil
    }

    init?(path: String) {
      guard path.hasPrefix("/") else { return nil }
      self.init(URL(fileURLWithPath: path))
    }

    func matches(_ other: Self) -> Bool {
      if resolved == other.resolved { return true }
      guard let file, let otherFile = other.file else { return false }
      return file == otherFile
    }
  }
}
