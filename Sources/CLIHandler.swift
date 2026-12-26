import Foundation

extension Notification.Name {
  static let externalDownloadAdded = Notification.Name("dev.abdus.tricklebar.externalDownloadAdded")
}

enum CLIHandler {
  private static let shortValueOptions: [String: String] = [
    "-d": "dir",
    "-o": "out",
    "-s": "split",
    "-x": "max-connection-per-server",
    "-k": "min-split-size",
    "-U": "user-agent",
  ]

  private static let longValueOptions: Set<String> = [
    "dir", "out", "split", "max-connection-per-server", "min-split-size",
    "referer", "user-agent", "http-user", "http-passwd",
    "all-proxy", "all-proxy-user", "all-proxy-passwd",
    "max-download-limit", "max-upload-limit",
  ]

  static func shouldRunAsCLI() -> Bool {
    let args = CommandLine.arguments.dropFirst()
    return args.contains { a in
      a == "-h" || a == "--help" || a == "-v" || a == "--version"
        || a == "-i" || a == "--input-file" || a.hasPrefix("--input-file=")
        || a == "-Z" || a == "--force-sequential"
        || hasURLScheme(a)
    }
  }

  static func run() {
    let args = Array(CommandLine.arguments.dropFirst())

    if args.contains("-h") || args.contains("--help") {
      printHelp()
      return
    }
    if args.contains("-v") || args.contains("--version") {
      let version =
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
        ?? "development"
      print("tricklebar \(version)")
      return
    }

    guard let cfg = Aria2Daemon.readConfig() else {
      fputs("tricklebar: no running daemon — open TrickleBar.app first\n", stderr)
      exit(1)
    }

    let rpc = Aria2RPC(port: cfg.port, secret: cfg.secret)

    var urls: [String] = []
    var options: [String: Any] = [:]
    var headers: [String] = []
    var globalOptions: [String: Any] = [:]
    var inputFile: String?

    var i = 0
    while i < args.count {
      let arg = args[i]
      func next() -> String? {
        i += 1
        return i < args.count ? args[i] : nil
      }

      if let key = shortValueOptions[arg] {
        if let v = next() { options[key] = v }
      } else {
        switch arg {
        case "-h", "--help", "-v", "--version", "-Z", "--force-sequential": break
        case "-c", "--continue": options["continue"] = "true"
        case "--pause": options["pause"] = "true"
        case "-i", "--input-file": if let v = next() { inputFile = v }
        case "-j": if let v = next() { globalOptions["max-concurrent-downloads"] = v }
        default:
          if arg.hasPrefix("--"), let eq = arg.firstIndex(of: "=") {
            let key = String(arg[arg.index(arg.startIndex, offsetBy: 2)..<eq])
            let val = String(arg[arg.index(after: eq)...])
            if key == "header" {
              headers.append(val)
            } else if key == "input-file" {
              inputFile = val
            } else if key == "max-concurrent-downloads" {
              globalOptions[key] = val
            } else if longValueOptions.contains(key) {
              options[key] = val
            } else {
              fputs("tricklebar: unknown option '\(arg)' (ignored)\n", stderr)
            }
          } else if hasURLScheme(arg) || !arg.hasPrefix("-") {
            urls.append(arg)
          } else {
            fputs("tricklebar: unknown option '\(arg)' (ignored)\n", stderr)
          }
        }
      }
      i += 1
    }

    if !headers.isEmpty { options["header"] = headers }

    if let f = inputFile {
      let path = (f as NSString).expandingTildeInPath
      if let content = try? String(contentsOfFile: path, encoding: .utf8) {
        urls.append(
          contentsOf: content.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && !$0.hasPrefix("#") }
        )
      } else {
        fputs("tricklebar: cannot read input file '\(f)'\n", stderr)
      }
    }

    guard !urls.isEmpty else {
      fputs("tricklebar: no URLs provided\nUsage: tricklebar [options] URL...\n       tricklebar --help\n", stderr)
      exit(1)
    }

    if !globalOptions.isEmpty {
      _ = try? rpc.callSync(method: "aria2.changeGlobalOption", params: [globalOptions])
    }

    var exitCode: Int32 = 0
    for url in urls {
      do {
        print(try rpc.addUriSync(urls: [url], options: options))
        DistributedNotificationCenter.default().post(name: .externalDownloadAdded, object: nil)
      } catch {
        fputs("tricklebar: failed to add \(url): \(error.localizedDescription)\n", stderr)
        exitCode = 1
      }
    }
    exit(exitCode)
  }

  private static func hasURLScheme(_ arg: String) -> Bool {
    ["http://", "https://", "ftp://", "magnet:"].contains { arg.hasPrefix($0) }
  }

  private static func printHelp() {
    print(
      """
      tricklebar — aria2c-compatible download manager

      Usage:
        tricklebar [options] URL...     Add download(s) to running daemon
        tricklebar -i FILE              Read URLs from file
        open TrickleBar.app             Launch menu bar interface

      Options (subset of aria2c flags):
        -d, --dir=DIR                Download directory
        -o, --out=FILE               Output filename
        -s, --split=N                Connections per download
        -x, --max-connection-per-server=N
        -k, --min-split-size=SIZE    e.g. 1M, 5M
        -c, --continue               Continue partial download
        -j, --max-concurrent-downloads=N
        -U, --user-agent=UA
            --referer=URL
            --header=HEADER          Repeatable
            --http-user=USER
            --http-passwd=PASSWD
            --all-proxy=PROXY        e.g. http://proxy:8080
            --max-download-limit=N   e.g. 500K, 2M
            --max-upload-limit=N
        -i, --input-file=FILE        One URL per line
        -Z, --force-sequential       (accepted, always sequential)
            --pause                  Add download in paused state
        -h, --help
        -v, --version
      """)
  }
}
