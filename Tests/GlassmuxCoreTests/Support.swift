import Foundation

@testable import GlassmuxCore

/// A temporary directory removed when the test is done with it.
final class TempDir {
    let url: URL

    init() throws {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("glassmux-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        // Resolve /var → /private/var so paths compare equal to git's output.
        url = base.resolvingSymlinksInPath()
    }

    deinit {
        try? FileManager.default.removeItem(at: url)
    }

    func sub(_ name: String) throws -> URL {
        let dir = url.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    /// Paths rooted here, so tests never touch the real ~/.glassmux.
    var paths: Paths {
        Paths(environment: ["GLASSMUX_HOME": url.appendingPathComponent("home").path])
    }
}

/// Run git with a fixed identity, so tests don't depend on the user's config.
@discardableResult
func git(_ dir: URL, _ args: String...) throws -> String {
    try Git.run(
        dir,
        [
            "-c", "user.name=glassmux-test", "-c", "user.email=test@example.invalid",
            "-c", "commit.gpgsign=false", "-c", "init.defaultBranch=main",
        ] + args)
}

/// A repository with one commit.
func makeRepo(in tmp: TempDir, name: String = "repo") throws -> URL {
    let repo = try tmp.sub(name)
    try git(repo, "init", "-q")
    try "hello\n".write(to: repo.appendingPathComponent("README"), atomically: true, encoding: .utf8)
    try git(repo, "add", "README")
    try git(repo, "commit", "-q", "-m", "first")
    return repo
}
