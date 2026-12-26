import Darwin
import Foundation

/// An advisory lock on the opt-in file expires automatically if the updating app exits.
package final class MenuPause {
  private let descriptor: Int32

  package init(files: MenuBar) throws {
    let fd = open(files.enabledFile.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
    guard fd >= 0 else { throw POSIXError(.ENOENT) }
    guard flock(fd, LOCK_EX | LOCK_NB) == 0 else {
      close(fd)
      throw POSIXError(.EBUSY)
    }
    descriptor = fd
  }

  deinit { close(descriptor) }
}

extension MenuBar {
  package var canLaunch: Bool {
    guard enabled else { return false }
    let fd = open(enabledFile.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
    guard fd >= 0 else { return false }
    defer { close(fd) }
    return flock(fd, LOCK_SH | LOCK_NB) == 0
  }
}
