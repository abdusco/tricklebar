import Foundation

// swiftc Sources/Models.swift Sources/OnDoneStore.swift Tests/OnDoneStoreTests.swift -o /tmp/tricklebar-hook-tests
@main
struct OnDoneStoreTests {
  static func main() throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    let file = dir.appendingPathComponent("on_done.json")
    let store = OnDoneStore(file: file)
    let script = "/tmp/done script.sh"
    try JSONEncoder().encode(["original": script]).write(to: file)

    let failed = download(gid: "original", status: .error)
    precondition(store.takeDue(for: [failed]).map { $0.1 } == [script])

    // Reopen the store as another app launch would: the original attempt must
    // not deliver again, but Retry must still be able to register its script.
    let reopened = OnDoneStore(file: file)
    precondition(reopened.takeDue(for: [failed]).isEmpty)
    guard let retryScript = reopened.script(for: failed.gid) else {
      fatalError("Lost the callback for a failed download")
    }
    reopened.register(gid: "retry", script: retryScript)
    reopened.remove(gid: failed.gid)
    precondition(store.script(for: failed.gid) == nil)

    let complete = download(gid: "retry", status: .complete)
    precondition(store.takeDue(for: [complete]).map { $0.1 } == [script])
    precondition(store.takeDue(for: [complete]).isEmpty)
    precondition(store.script(for: complete.gid) == nil)
    print("Passed callback retention and retry cases.")
  }

  private static func download(gid: String, status: DownloadStatus) -> Download {
    Download(
      gid: gid, status: status, totalLength: 0, completedLength: 0, downloadSpeed: 0,
      dir: "", files: [], errorCode: nil, errorMessage: nil, torrentName: nil)
  }
}
