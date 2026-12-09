import XCTest
@testable import DevMateCore

final class RepoDiscoveryTests: XCTestCase {
    func testRemotesNameTheirHostAndRepository() {
        let cases: [(String, RepoProviderKind, String)] = [
            ("https://github.com/example/app.git", .github, "example/app"),
            ("git" + "@" + "github.com:example/app.git", .github, "example/app"),
            ("ssh://git" + "@" + "github.com/example/app", .github, "example/app"),
            ("https://example" + "@" + "code.azure.com/org/Project/_git/Repo", .azureDevOps, "Project/Repo"),
            ("git" + "@" + "ssh.code.azure.com:v3/org/Project/Repo", .azureDevOps, "Project/Repo"),
            ("https://org.visualstudio.com/Project/_git/Repo", .azureDevOps, "Project/Repo"),
            ("git" + "@" + "git.example.invalid:team/tool.git", .local, "team/tool"),
        ]
        for (address, provider, name) in cases {
            XCTAssertEqual(RepoDiscovery.parse(remote: address), RepoDiscovery.Remote(provider: provider, name: name), address)
        }
        XCTAssertNil(RepoDiscovery.parse(remote: ""))
        XCTAssertNil(RepoDiscovery.parse(remote: "not a remote"))
        XCTAssertNil(RepoDiscovery.parse(remote: "https://github.com/example"))
        XCTAssertNil(RepoDiscovery.parse(remote: "https://code.azure.com/org"))
    }

    func testScanFindsCloneRootsAndSkipsKnownAndNested() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("discover-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: root) }
        func make(_ path: String) throws {
            try fm.createDirectory(at: root.appendingPathComponent(path), withIntermediateDirectories: true)
        }
        try make("a/.git")
        try make("a/inner/.git")
        try make("group/b/.git")
        try make("group/known/.git")
        try make("group/node_modules/c/.git")
        try make(".hidden/d/.git")
        try make("deep/1/2/3/e/.git")
        let known = root.appendingPathComponent("group/known").path
        let found = RepoDiscovery.clones(under: [root.path], known: [known]).map { String($0.dropFirst(root.path.count)) }
        XCTAssertEqual(Set(found), ["/a", "/group/b"])
    }
}
