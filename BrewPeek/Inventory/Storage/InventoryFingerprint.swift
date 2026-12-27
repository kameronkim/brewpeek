import CryptoKit
import Darwin
import Foundation

/// File metadata shared by size measurements and the short-lived launch cache.
enum InventoryFingerprint {
  enum FileKind { case missing, directory, symbolicLink, other }

  struct FileState {
    private let info: stat?
    let kind: FileKind

    init?(_ path: String, allowMissing: Bool = false) {
      var value = stat()
      guard lstat(path, &value) == 0 else {
        guard allowMissing, errno == ENOENT else { return nil }
        info = nil
        kind = .missing
        return
      }

      info = value
      switch value.st_mode & S_IFMT {
      case S_IFDIR: kind = .directory
      case S_IFLNK: kind = .symbolicLink
      default: kind = .other
      }
    }

    /// Keep the field order and missing-path marker stable for saved fingerprints.
    var fields: [Int64] {
      guard let info else { return [] }
      return [
        Int64(info.st_dev), Int64(bitPattern: info.st_ino), Int64(info.st_mode),
        info.st_size, Int64(info.st_mtimespec.tv_sec), Int64(info.st_mtimespec.tv_nsec),
        Int64(info.st_ctimespec.tv_sec), Int64(info.st_ctimespec.tv_nsec),
      ]
    }
  }

  private static let hexDigits = Array("0123456789abcdef".utf8)

  static func digest(_ object: Any) -> String? {
    guard let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
    else { return nil }
    var bytes: [UInt8] = []
    bytes.reserveCapacity(64)
    for byte in SHA256.hash(data: data) {
      bytes.append(hexDigits[Int(byte >> 4)])
      bytes.append(hexDigits[Int(byte & 0x0f)])
    }
    return String(decoding: bytes, as: UTF8.self)
  }
}
