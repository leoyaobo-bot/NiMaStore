import AppKit


struct PanelLayoutTests {
    static func testExpandedPanelFits1366x768() {
        let visible = NSRect(x: 0, y: 24, width: 1366, height: 720)
        let current = NSRect(x: 363, y: visible.maxY - 170 - 86, width: 640, height: 86)
        let result = clampedPanelFrame(current: current, desiredHeight: 608, visibleFrame: visible)
        XCTAssertGreaterThanOrEqual(result.minY, visible.minY + 16)
        XCTAssertLessThanOrEqual(result.maxY, visible.maxY - 16)
        XCTAssertEqual(result.height, 608)
    }
    static func testSmallScreenClampsAllEdges() {
        let visible = NSRect(x: -520, y: -100, width: 520, height: 480)
        let current = NSRect(x: -900, y: 200, width: 640, height: 86)
        let result = clampedPanelFrame(current: current, desiredHeight: 900, visibleFrame: visible)
        XCTAssertGreaterThanOrEqual(result.minX, visible.minX + 16)
        XCTAssertGreaterThanOrEqual(result.minY, visible.minY + 16)
        XCTAssertLessThanOrEqual(result.maxX, visible.maxX - 16)
        XCTAssertLessThanOrEqual(result.maxY, visible.maxY - 16)
        XCTAssertEqual(result.height, 448)
    }
    static func testPreservesTopWhenExpansionFits() {
        let visible = NSRect(x: 0, y: 0, width: 1600, height: 1000)
        let current = NSRect(x: 400, y: 800, width: 640, height: 86)
        let result = clampedPanelFrame(current: current, desiredHeight: 608, visibleFrame: visible)
        XCTAssertEqual(result.maxY, current.maxY)
        XCTAssertEqual(result.minX, current.minX)
    }
    static func run() {
        testExpandedPanelFits1366x768()
        testSmallScreenClampsAllEdges()
        testPreservesTopWhenExpansionFits()
        print("PanelLayoutTests: 3 passed")
    }
}

private func XCTAssertGreaterThanOrEqual(_ a: CGFloat, _ b: CGFloat) { precondition(a >= b, "\(a) < \(b)") }
private func XCTAssertLessThanOrEqual(_ a: CGFloat, _ b: CGFloat) { precondition(a <= b, "\(a) > \(b)") }
private func XCTAssertEqual(_ a: CGFloat, _ b: CGFloat) { precondition(a == b, "\(a) != \(b)") }
