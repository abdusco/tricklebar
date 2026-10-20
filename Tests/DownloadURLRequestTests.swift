import Foundation

// swiftc Sources/DownloadURLRequest.swift Tests/DownloadURLRequestTests.swift -o /tmp/tricklebar-url-tests
@main
struct DownloadURLRequestTests {
    static func main() {
        let cases: [(String, [String]?, [String: String], String?)] = [
            ("tricklebar://add-download?url=https%3A%2F%2Fexample.com%2Ffile.zip",
             ["https://example.com/file.zip"], [:], nil),
            ("tricklebar://add-download?url=https%3A%2F%2Fexample.com%2Ffile.zip%3Ftoken%3Da%2Bb%26other%3Dvalue&dir=%2Ftmp%2Fphotos%20%26%20more&out=album%20%231.zip&continue=true&on_done=%2Ftmp%2Fdone%20script.sh",
             ["https://example.com/file.zip?token=a+b&other=value"],
             ["dir": "/tmp/photos & more", "out": "album #1.zip", "continue": "true"],
             "/tmp/done script.sh"),
            ("tricklebar://add-download?url=first&url=&url=second&dir=&out=&continue=false&on_done=",
             ["first", "second"], ["continue": "false"], nil),
            ("tricklebar://add-download?url=file&unsupported=value", ["file"], [:], nil),
            ("tricklebar://add-download?url=", nil, [:], nil),
            ("tricklebar://add-download?dir=/tmp", nil, [:], nil),
            ("tricklebar://other?url=file", nil, [:], nil),
            ("https://add-download?url=file", nil, [:], nil),
        ]
        for (url, urls, options, onDone) in cases {
            let request = DownloadURLRequest(url: URL(string: url)!)
            precondition(request?.urls == urls, "Unexpected URLs for \(url)")
            if urls != nil {
                precondition(request?.options == options, "Unexpected options for \(url)")
                precondition(request?.onDone == onDone, "Unexpected callback for \(url)")
            }
        }
        print("Passed \(cases.count) download URL cases.")
    }
}
