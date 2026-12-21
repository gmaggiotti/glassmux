import Foundation
import Testing

@testable import GlassmuxCore

struct AppSettingsTests {
    @Test func roundTrips() throws {
        let tmp = try TempDir()
        let url = tmp.url.appendingPathComponent("config/glassmux/settings.json")
        try AppSettings(appearance: .light).save(to: url)
        #expect(AppSettings.load(from: url).appearance == .light)
    }

    @Test func missingOrBrokenFilesGiveDefaults() throws {
        let tmp = try TempDir()
        let url = tmp.url.appendingPathComponent("settings.json")
        #expect(AppSettings.load(from: url) == AppSettings())
        try "{ not json".write(to: url, atomically: true, encoding: .utf8)
        #expect(AppSettings.load(from: url) == AppSettings())
    }

    @Test func ignoresUnknownKeysAndValues() throws {
        let tmp = try TempDir()
        let url = tmp.url.appendingPathComponent("settings.json")
        try #"{"appearance":"dark","future":1}"#.write(to: url, atomically: true, encoding: .utf8)
        #expect(AppSettings.load(from: url).appearance == .dark)
    }
}
