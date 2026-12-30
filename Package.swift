// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "DevMate",
    platforms: [.macOS("27.0")],
    products: [
        // Models, provider capabilities, the repo registry and lane safety.
        .library(name: "DevMateCore", targets: ["DevMateCore"]),
        // Local Git operations.
        .library(name: "DevMateGit", targets: ["DevMateGit"]),
        // The GitHub provider, over the `gh` command.
        .library(name: "DevMateGitHub", targets: ["DevMateGitHub"]),
        // The Azure DevOps provider.
        .library(name: "DevMateAzure", targets: ["DevMateAzure"]),
        // A read-only provider for a Gitea or Forgejo server.
        .library(name: "DevMateGitea", targets: ["DevMateGitea"]),
        // The Development and Projects views.
        .library(name: "DevMateUI", targets: ["DevMateUI"]),
        // Reports linked worktrees, and removes finished ones when asked.
        .executable(name: "devmate-worktrees", targets: ["devmate-worktrees"]),
    ],
    dependencies: [
        // Issue bodies and comments.
        .package(url: "https://github.com/gonzalezreal/swift-markdown-ui", from: "2.4.0"),
    ],
    targets: [
        .target(name: "DevMateCore"),
        .target(name: "DevMateGit", dependencies: ["DevMateCore"]),
        .target(name: "DevMateGitHub", dependencies: ["DevMateCore"]),
        .target(name: "DevMateAzure", dependencies: ["DevMateCore"]),
        .target(name: "DevMateGitea", dependencies: ["DevMateCore"]),
        .target(
            name: "DevMateUI",
            dependencies: ["DevMateCore", "DevMateGit", .product(name: "MarkdownUI", package: "swift-markdown-ui")]
        ),
        .executableTarget(
            name: "devmate-worktrees",
            dependencies: ["DevMateCore", "DevMateGit", "DevMateGitHub", "DevMateAzure"]
        ),
        .testTarget(
            name: "DevMateCoreTests",
            dependencies: ["DevMateCore"],
            resources: [.copy("Fixtures")]
        ),
        .executableTarget(name: "ChangesInspectorSnapshot", dependencies: ["DevMateCore", "DevMateGit", "DevMateUI"]),
        .executableTarget(name: "ProjectsSnapshot", dependencies: ["DevMateCore", "DevMateUI"]),
        .executableTarget(name: "RunDetailSnapshot", dependencies: ["DevMateCore", "DevMateUI"]),
        .testTarget(name: "DevMateGitTests", dependencies: ["DevMateCore", "DevMateGit"]),
        .testTarget(name: "DevMateGitHubTests", dependencies: ["DevMateCore", "DevMateGitHub"]),
        .testTarget(name: "DevMateAzureTests", dependencies: ["DevMateCore", "DevMateAzure"]),
        .testTarget(name: "DevMateGiteaTests", dependencies: ["DevMateCore", "DevMateGitea"]),
        .testTarget(name: "DevMateUITests", dependencies: ["DevMateCore", "DevMateGit", "DevMateUI"]),
    ],
    swiftLanguageModes: [.v6]
)
