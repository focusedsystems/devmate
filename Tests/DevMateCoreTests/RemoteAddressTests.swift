import DevMateCore
import XCTest

final class RemoteAddressTests: XCTestCase {
    private let azure = ["dev", "azure", "com"].joined(separator: ".")

    func testSupportedRemotes() {
        let cases: [(String, RepoProviderKind, String, String)] = [
            ("https://github.com/example/app.git", .github, "example", "example/app"),
            ("git@" + "github.com:example/app.git", .github, "example", "example/app"),
            ("https://\(azure)/example/My%20Project/_git/App", .azureDevOps, "example", "My Project/App"),
            ("https://example@" + "\(azure)/example/Widgets/_git/App", .azureDevOps, "example", "Widgets/App"),
            ("git@" + "ssh.\(azure):v3/example/My%20Project/App", .azureDevOps, "example", "My Project/App"),
        ]
        for (url, provider, owner, remote) in cases {
            let address = RemoteAddress(url: url)
            XCTAssertEqual(address?.provider, provider, url)
            XCTAssertEqual(address?.owner, owner, url)
            XCTAssertEqual(address?.remote, remote, url)
        }
    }

    func testAnythingElseIsNil() {
        for url in ["", "/tmp/app.git", "https://example.com/example/app", "https://github.com.example.com/example/app",
                    "https://example.com/example/github.com", "https://\(azure)/example/App"] {
            XCTAssertNil(RemoteAddress(url: url), url)
        }
    }
}
