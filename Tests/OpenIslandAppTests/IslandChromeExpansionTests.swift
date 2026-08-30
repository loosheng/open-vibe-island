import Foundation
import Testing
@testable import OpenIslandApp

@MainActor
struct IslandChromeExpansionTests {
    @Test
    func closedRadiiUseHalfHeightAndFlatTop() {
        let radii = OpenedIslandSurfaceShape.chromeRadii(
            isOpened: false,
            topProfile: .notch,
            closedHeight: 32
        )
        #expect(radii.top == 0)
        #expect(radii.bottom == 16)
    }

    @Test
    func openedNotchRadiiMatchNotchShape() {
        let radii = OpenedIslandSurfaceShape.chromeRadii(
            isOpened: true,
            topProfile: .notch,
            closedHeight: 32
        )
        #expect(radii.top == NotchShape.openedTopRadius)
        #expect(radii.bottom == NotchShape.openedBottomRadius)
    }

    @Test
    func openedTopBarKeepsFlatTop() {
        let radii = OpenedIslandSurfaceShape.chromeRadii(
            isOpened: true,
            topProfile: .topBar,
            closedHeight: 32
        )
        #expect(radii.top == 0)
        #expect(radii.bottom == NotchShape.openedBottomRadius)
    }

    @Test
    func closedMacBookWidthMatchesNotchPlusReserves() {
        let width = V6ClosedPill.width(
            layout: .macbook,
            height: 32,
            physicalNotchWidth: 180,
            label: nil,
            rightSlot: nil
        )
        #expect(width == V6ClosedPill.macbookHalfReserve + 180 + V6ClosedPill.macbookHalfReserve)
    }

    @Test
    func closedExternalWidthHonorsMinimum() {
        let width = V6ClosedPill.width(
            layout: .external,
            height: 32,
            physicalNotchWidth: 0,
            label: nil,
            rightSlot: nil,
            minWidth: V6ClosedPill.defaultMinWidth
        )
        #expect(width == V6ClosedPill.defaultMinWidth)
    }
}
