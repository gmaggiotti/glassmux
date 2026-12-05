import Testing

@testable import GlassmuxCore

struct CommandPathTests {
    @Test func prependsAndKeepsOrder() {
        #expect(CommandPath.prepending("/app/bin", to: "/usr/bin:/bin") == "/app/bin:/usr/bin:/bin")
    }

    @Test func movesAnExistingCopyToTheFront() {
        #expect(CommandPath.prepending("/app/bin", to: "/usr/bin:/app/bin:/bin") == "/app/bin:/usr/bin:/bin")
    }

    @Test func handlesMissingOrEmptyPath() {
        #expect(CommandPath.prepending("/app/bin", to: nil) == "/app/bin")
        #expect(CommandPath.prepending("/app/bin", to: ":/usr/bin:") == "/app/bin:/usr/bin")
    }
}
