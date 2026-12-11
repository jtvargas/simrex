import CoreGraphics
import SimRexCore
import Testing
@testable import SimRexDisplay

private func near(_ a: Double, _ b: Double) -> Bool { abs(a - b) < 1e-9 }
private func near(_ a: CGPoint, _ b: CGPoint) -> Bool { near(a.x, b.x) && near(a.y, b.y) }
private func near(_ a: UnitPoint, _ b: UnitPoint) -> Bool { near(a.x, b.x) && near(a.y, b.y) }

@Suite struct InterfaceMappingTests {
    @Test func interfacePointsLandWhereTheSimulatorTurnsThem() {
        let point = UnitPoint(x: 0.2, y: 0.7)
        #expect(near(DeviceOrientation.portrait.framebufferPoint(point), CGPoint(x: 0.2, y: 0.7)))
        #expect(near(DeviceOrientation.landscapeLeft.framebufferPoint(point), CGPoint(x: 0.7, y: 0.8)))
        #expect(near(DeviceOrientation.landscapeRight.framebufferPoint(point), CGPoint(x: 0.3, y: 0.2)))
        #expect(near(DeviceOrientation.portraitUpsideDown.framebufferPoint(point), CGPoint(x: 0.8, y: 0.3)))
    }

    @Test(arguments: DeviceOrientation.allCases)
    func framebufferPointsMapBack(orientation: DeviceOrientation) {
        let point = UnitPoint(x: 0.2, y: 0.7)
        #expect(near(orientation.interfacePoint(orientation.framebufferPoint(point)), point))
    }

    @Test(arguments: zip([DeviceOrientation.portrait, .landscapeLeft, .portraitUpsideDown, .landscapeRight], [UInt32(3), 4, 2, 1]))
    func onlyATouchStartingAtTheInterfaceBottomCarriesTheHomeEdge(orientation: DeviceOrientation, edge: UInt32) {
        #expect(HomeGesture.edge(forTouchStartingAt: UnitPoint(x: 0.5, y: 0.97), interface: orientation) == edge)
        #expect(HomeGesture.edge(forTouchStartingAt: UnitPoint(x: 0.5, y: 0.5), interface: orientation) == 0)
    }
}

@Suite struct ScreenFitTests {
    private let framebuffer = CGSize(width: 1206, height: 2622)

    @Test func portraitIsFittedByHeightAndCentredInAWideView() {
        let fit = ScreenFit(view: CGSize(width: 800, height: 874), framebuffer: framebuffer, orientation: .portrait)
        #expect(near(fit.screenRect.width, 402) && near(fit.screenRect.height, 874))
        #expect(near(fit.screenRect.minX, 199) && near(fit.screenRect.minY, 0))
        #expect(fit.layerBounds.size == fit.screenRect.size)
    }

    @Test func landscapeIsFittedByWidthAndKeepsTheLayerFramebufferShaped() {
        let fit = ScreenFit(view: CGSize(width: 874, height: 1000), framebuffer: framebuffer, orientation: .landscapeRight)
        #expect(near(fit.screenRect.width, 874) && near(fit.screenRect.height, 402))
        #expect(near(fit.screenRect.minX, 0) && near(fit.screenRect.minY, 299))
        #expect(near(fit.layerBounds.width, 402) && near(fit.layerBounds.height, 874))
    }

    @Test(arguments: [DeviceOrientation.portrait, .landscapeLeft, .landscapeRight])
    func viewPointsAndInterfacePointsAreInverses(orientation: DeviceOrientation) throws {
        let fit = ScreenFit(view: CGSize(width: 640, height: 700), framebuffer: framebuffer, orientation: orientation)
        let point = UnitPoint(x: 0.25, y: 0.8)
        let back = try #require(fit.interfacePoint(at: fit.viewPoint(for: point)))
        #expect(near(back, point))
    }

    @Test func pointsOutsideTheScreenRectAreNotOnTheScreen() {
        let portrait = ScreenFit(view: CGSize(width: 800, height: 874), framebuffer: framebuffer, orientation: .portrait)
        #expect(portrait.interfacePoint(at: CGPoint(x: 100, y: 400)) == nil)
        #expect(portrait.interfacePoint(at: CGPoint(x: 700, y: 400)) == nil)
        let landscape = ScreenFit(view: CGSize(width: 874, height: 1000), framebuffer: framebuffer, orientation: .landscapeLeft)
        #expect(landscape.interfacePoint(at: CGPoint(x: 400, y: 100)) == nil)
        #expect(landscape.interfacePoint(at: CGPoint(x: 400, y: 500)) != nil)
    }

    @Test func aMarkSitsAtItsFramebufferFractionOfTheTurnedLayer() {
        let fit = ScreenFit(view: CGSize(width: 874, height: 1000), framebuffer: framebuffer, orientation: .landscapeLeft)
        let place = fit.layerPoint(for: UnitPoint(x: 0.25, y: 0.2))
        #expect(near(place.x, 0.2 * 402) && near(place.y, 0.75 * 874))
    }
}

@Suite struct PaneLocatorTests {
    private static let paneOrigin = CGPoint(x: 1464, y: 46)
    private static let paneSize = CGSize(width: 1061, height: 1176)
    private static let layout = PaneLocator.Layout(windowSize: CGSize(width: 2530, height: 1260), paneSize: paneSize,
                                                   rect: CGRect(x: 0.5, y: 0, width: 0.5, height: 1))

    private static func report(_ locator: inout PaneLocator, at reported: CGPoint, pointer: CGPoint? = nil, time: Double,
                               from origin: CGPoint = paneOrigin) {
        let local = CGPoint(x: min(max(reported.x - origin.x, 0), paneSize.width), y: min(max(reported.y - origin.y, 0), paneSize.height))
        locator.reported(local: local, pointer: pointer ?? reported, time: time)
    }

    private static func look(_ locator: inout PaneLocator, pointer: CGPoint, time: Double) {
        guard let local = locator.restingReport(pointer: pointer, time: time) else { return }
        _ = locator.measure(CGPoint(x: pointer.x - local.x, y: pointer.y - local.y))
    }

    private static func locatedPane() -> PaneLocator {
        var locator = PaneLocator()
        locator.update(layout)
        report(&locator, at: CGPoint(x: 1700, y: 300), time: 0)
        look(&locator, pointer: CGPoint(x: 1700, y: 300), time: 0.1)
        return locator
    }

    @Test func aPointerRestingInThePaneFindsThePane() {
        #expect(Self.locatedPane().origin == Self.paneOrigin)
    }

    @Test func aPointerThatLeavesThePaneDoesNotMoveIt() {
        var locator = Self.locatedPane()
        var time = 1.0
        for x in stride(from: 1470.0, through: 370, by: -1) {
            Self.report(&locator, at: CGPoint(x: x, y: 300), time: time)
            Self.look(&locator, pointer: CGPoint(x: x, y: 300), time: time)
            time += 0.016
        }
        Self.look(&locator, pointer: CGPoint(x: 370, y: 300), time: time + 1)
        #expect(locator.origin == Self.paneOrigin)
    }

    @Test func aPointerThatComesBackAfterALongDragOutsideDoesNotMoveThePane() {
        var locator = Self.locatedPane()
        Self.report(&locator, at: CGPoint(x: 400, y: 300), time: 1)
        Self.look(&locator, pointer: CGPoint(x: 400, y: 300), time: 1.1)
        #expect(locator.origin == Self.paneOrigin)
    }

    @Test func aMovingPointerIsNotTrusted() {
        var locator = PaneLocator()
        locator.update(Self.layout)
        var time = 0.0
        for x in stride(from: 1600.0, through: 1700, by: 2) {
            Self.report(&locator, at: CGPoint(x: x, y: 300), pointer: CGPoint(x: x + 3, y: 300), time: time)
            Self.look(&locator, pointer: CGPoint(x: x + 3, y: 300), time: time)
            time += 0.016
        }
        #expect(locator.origin == nil)
    }

    @Test func aPointerThatMovedOnUnseenByTheTerminalIsNotTrusted() {
        var locator = PaneLocator()
        locator.update(Self.layout)
        Self.report(&locator, at: CGPoint(x: 1700, y: 300), time: 0)
        Self.look(&locator, pointer: CGPoint(x: 1740, y: 300), time: 0.5)
        #expect(locator.origin == nil)
    }

    @Test func aNewLayoutIsPredictedThenMeasuredAgain() {
        var locator = Self.locatedPane()
        var narrower = Self.layout
        narrower.windowSize.width -= 400
        narrower.paneSize.width -= 200
        locator.update(narrower)
        #expect(locator.origin == CGPoint(x: Self.paneOrigin.x - 200, y: Self.paneOrigin.y))
        #expect(!locator.isMeasured)
        let pointer = CGPoint(x: 1500, y: 300)
        Self.report(&locator, at: pointer, time: 5, from: CGPoint(x: Self.paneOrigin.x - 197, y: Self.paneOrigin.y))
        Self.look(&locator, pointer: pointer, time: 5.2)
        #expect(locator.origin == CGPoint(x: Self.paneOrigin.x - 197, y: Self.paneOrigin.y))
        #expect(locator.isMeasured)
    }

    @Test func chromeLearnedInOneLayoutPlacesThePaneInAnother() {
        var locator = Self.locatedPane()
        #expect(locator.chrome == PaneLocator.Chrome(top: 46, right: 5))
        locator.update(PaneLocator.Layout(windowSize: Self.layout.windowSize, paneSize: CGSize(width: 2122, height: 1176),
                                          rect: CGRect(x: 0, y: 0, width: 1, height: 1)))
        #expect(locator.origin == CGPoint(x: 403, y: 46))
    }

    @Test func savedChromePlacesThePaneBeforeThePointerMoves() {
        var locator = PaneLocator(chrome: PaneLocator.Chrome(top: 46, right: 5))
        #expect(locator.origin == nil)
        locator.update(Self.layout)
        #expect(locator.origin == Self.paneOrigin)
        #expect(!locator.isMeasured)
    }

    @Test func theSameLayoutAgainKeepsTheMeasurement() {
        var locator = Self.locatedPane()
        locator.update(Self.layout)
        #expect(locator.isMeasured)
    }

    @Test func reportsFromAMovingPointerDoNotMoveThePane() {
        var locator = Self.locatedPane()
        let pointer = CGPoint(x: 1708, y: 300)
        for x in [1700.0, 1703, 1706] {
            Self.report(&locator, at: CGPoint(x: x, y: 300), pointer: pointer, time: 1)
            Self.look(&locator, pointer: pointer, time: 1)
        }
        Self.look(&locator, pointer: pointer, time: 1.016)
        #expect(locator.origin == Self.paneOrigin)
    }

    @Test func aPaneAwayFromTheRightEdgeDoesNotReplaceTheExactRightChrome() throws {
        let exact = PaneLocator.Chrome(top: 37, right: 16)
        var locator = PaneLocator(chrome: exact)
        locator.update(PaneLocator.Layout(windowSize: CGSize(width: 2560, height: 1320), paneSize: CGSize(width: 1568, height: 1240),
                                          rect: CGRect(x: 0, y: 0, width: 0.62, height: 1)))
        let pointer = CGPoint(x: 408, y: 337)
        locator.reported(local: CGPoint(x: 400, y: 300), pointer: pointer, time: 0)
        let rested = locator.restingReport(pointer: pointer, time: 0.2)
        let local = try #require(rested)
        let accepted = locator.measure(CGPoint(x: pointer.x - local.x, y: pointer.y - local.y))
        #expect(accepted)
        let learned = try #require(locator.chrome)
        #expect(abs(learned.right - exact.right) > 5)
        #expect(locator.touchesTop && !locator.touchesRight)
        #expect(learned.replacing(exact, top: locator.touchesTop, right: locator.touchesRight) == exact)
        #expect(learned.replacing(nil, top: locator.touchesTop, right: locator.touchesRight) == learned)
    }

    @Test func aMeasurementThatPutsThePaneOutsideItsWindowIsRefused() {
        var locator = PaneLocator(chrome: PaneLocator.Chrome(top: 46, right: 5))
        locator.update(Self.layout)
        let outside = locator.measure(CGPoint(x: 1464, y: -2646))
        #expect(!outside)
        #expect(locator.origin == Self.paneOrigin)
        #expect(locator.chrome == PaneLocator.Chrome(top: 46, right: 5))
        #expect(!PaneLocator.Chrome(top: -2646, right: 768).isPlausible)
    }
}

@Suite struct PaneTabSightingTests {
    private let pane = PaneDock.Placement(isActiveTab: true, title: "SimRex - projects",
                                          otherTitles: ["Editor - projects", "Build - Notes - projects"], titleSuffix: "projects")

    private func window(_ id: CGWindowID, _ title: String?) -> HostWindow {
        HostWindow(id: id, pid: 7, bounds: CGRect(x: 0, y: 0, width: 800, height: 600), title: title)
    }

    @Test func theTitleOfThisTabShowsItAndTheTitleOfASiblingHidesIt() {
        var background = pane
        background.isActiveTab = false
        #expect(background.isDisplayed(hostTitle: "SimRex - projects"))
        #expect(!pane.isDisplayed(hostTitle: "Editor - projects"))
        #expect(!pane.isDisplayed(hostTitle: "Build - Notes - projects"))
    }

    @Test func aTitleOfAnotherSessionHidesItAlsoWhenThatSessionNameEndsTheSame() {
        #expect(!pane.isDisplayed(hostTitle: "SimRex - other"))
        #expect(!pane.isDisplayed(hostTitle: "SimRex - old-projects"))
        #expect(!pane.isDisplayed(hostTitle: "SimRex - projects - archive"))
    }

    @Test(arguments: ["zsh - projects", "Renamed - projects", "zsh", "", nil] as [String?])
    func anUnknownTabOfThisSessionOrAnUnreadableTitleFallsBackToTheActiveTab(title: String?) {
        var background = pane
        background.isActiveTab = false
        #expect(pane.isDisplayed(hostTitle: title))
        #expect(!background.isDisplayed(hostTitle: title))
    }

    @Test func twoTabsWithTheSameLabelFallBackToTheActiveTab() {
        var twin = PaneDock.Placement(isActiveTab: false, title: "App - projects", otherTitles: ["App - projects"], titleSuffix: "projects")
        #expect(!twin.isDisplayed(hostTitle: "App - projects"))
        twin.isActiveTab = true
        #expect(twin.isDisplayed(hostTitle: "App - projects"))
    }

    @Test func amongSeveralWindowsTheOneShowingThisTabIsTheHost() {
        let windows = [window(1, "Build - other"), window(2, "SimRex - projects")]
        #expect(pane.host(among: windows, current: 1)?.id == 2)
        #expect(pane.host(among: windows, current: nil)?.id == 2)
        #expect(pane.host(among: [window(1, "Build - other")], current: 1)?.id == 1)
    }

    @Test func aRexPopoverCannotKeepAHiddenSessionVisible() {
        let windows = [window(1, nil), window(2, "Build - other")]
        #expect(pane.host(among: windows, current: 1) == nil)
        #expect(pane.host(among: windows + [window(3, "SimRex - projects")], current: 1)?.id == 3)
    }

    @Test func aHostThatMayShowThisTabIsKeptAndAClosedOneIsReplaced() {
        #expect(pane.host(among: [window(2, nil), window(1, nil)], current: 1)?.id == 1)
        #expect(pane.host(among: [window(3, nil)], current: 1)?.id == 3)
        #expect(pane.host(among: [window(3, "Build - other")], current: 1) == nil)
        #expect(pane.host(among: [], current: 1) == nil)
    }
}
