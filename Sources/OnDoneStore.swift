import Darwin
import Foundation

// Tracks callbacks across app launches and shares them with URL-forwarding instances.
final class OnDoneStore {
  let file: URL

  private struct Entry: Codable, Equatable {
    let script: String
    var delivered = false
  }

  private struct FileStamp: Equatable {
    let ino: UInt64
    let size: Int64
    let mtimeSec: Int
    let mtimeNsec: Int
  }

  private let cacheLock = NSLock()
  private var cachedStamp: FileStamp?
  private var cachedHasPending = true

  init(file: URL) {
    self.file = file
  }

  func register(gid: String, script: String) {
    withEntries { $0[gid] = Entry(script: script) }
  }

  func script(for gid: String) -> String? {
    withEntries { $0[gid]?.script } ?? nil
  }

  func remove(gid: String) {
    withEntries { $0.removeValue(forKey: gid) }
  }

  func takeDue(for downloads: [Download]) -> [(Download, String)] {
    let finished = downloads.filter { $0.status == .complete || $0.status == .error }
    guard !finished.isEmpty, let stamp = currentStamp() else { return [] }

    cacheLock.lock()
    let skipRead = (cachedStamp == stamp && !cachedHasPending)
    cacheLock.unlock()
    if skipRead { return [] }

    return withEntries { entries in
      finished.compactMap { download in
        guard let entry = entries[download.gid], !entry.delivered else { return nil }
        if download.status == .error {
          // Keep the script for Retry, but never deliver twice for this GID.
          entries[download.gid]?.delivered = true
        } else {
          entries.removeValue(forKey: download.gid)
        }
        return (download, entry.script)
      }
    } ?? []
  }

  private func currentStamp() -> FileStamp? {
    var st = stat()
    guard stat(file.path, &st) == 0 else { return nil }
    return FileStamp(
      ino: st.st_ino,
      size: st.st_size,
      mtimeSec: st.st_mtimespec.tv_sec,
      mtimeNsec: st.st_mtimespec.tv_nsec
    )
  }

  @discardableResult
  private func withEntries<T>(_ body: (inout [String: Entry]) -> T) -> T? {
    // Lock a separate file: atomically replacing the JSON must not replace the locked inode.
    let fd = open(file.appendingPathExtension("lock").path, O_RDWR | O_CREAT, 0o600)
    guard fd >= 0 else { return nil }
    defer { close(fd) }
    guard flock(fd, LOCK_EX) == 0 else { return nil }

    do {
      let original: [String: Entry]
      if FileManager.default.fileExists(atPath: file.path) {
        let data = try Data(contentsOf: file)
        let decoder = JSONDecoder()
        if let entries = try? decoder.decode([String: Entry].self, from: data) {
          original = entries
        } else {
          // Older versions stored pending callbacks as plain GID -> script mappings.
          original = try decoder.decode([String: String].self, from: data)
            .mapValues { Entry(script: $0) }
        }
      } else {
        original = [:]
      }
      var entries = original
      let result = body(&entries)
      if entries != original {
        try JSONEncoder().encode(entries).write(to: file, options: .atomic)
      }
      let stamp = currentStamp()
      let hasPending = entries.values.contains { !$0.delivered }
      cacheLock.lock()
      cachedStamp = stamp
      cachedHasPending = hasPending
      cacheLock.unlock()
      return result
    } catch {
      fputs("tricklebar: could not update on_done callbacks: \(error.localizedDescription)\n", stderr)
      return nil
    }
  }
}
