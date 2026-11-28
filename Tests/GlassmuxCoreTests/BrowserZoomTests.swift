import Testing

@testable import GlassmuxCore

struct BrowserZoomTests {
    @Test func stepsThroughLevels() {
        #expect(BrowserZoom.zoomIn(from: 1) == 1.1)
        #expect(BrowserZoom.zoomOut(from: 1) == 0.9)
        #expect(BrowserZoom.zoomIn(from: 0.67) == 0.75)
    }

    @Test func stopsAtTheEnds() {
        #expect(BrowserZoom.zoomIn(from: 3) == 3)
        #expect(BrowserZoom.zoomOut(from: 0.5) == 0.5)
    }

    @Test func snapsAnOffLevelZoomToTheNextStep() {
        #expect(BrowserZoom.zoomIn(from: 1.05) == 1.1)
        #expect(BrowserZoom.zoomOut(from: 1.05) == 1)
    }
}
