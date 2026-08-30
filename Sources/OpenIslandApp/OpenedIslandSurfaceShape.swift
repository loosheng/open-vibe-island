import SwiftUI

struct OpenedIslandSurfaceShape: Shape {
    enum TopProfile: Equatable {
        case notch
        case topBar
    }

    var topProfile: TopProfile
    var topCornerRadius: CGFloat = NotchShape.openedTopRadius
    var bottomCornerRadius: CGFloat = NotchShape.openedBottomRadius

    var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { AnimatablePair(topCornerRadius, bottomCornerRadius) }
        set {
            topCornerRadius = newValue.first
            bottomCornerRadius = newValue.second
        }
    }

    func path(in rect: CGRect) -> Path {
        switch topProfile {
        case .notch:
            return NotchShape(
                topCornerRadius: topCornerRadius,
                bottomCornerRadius: bottomCornerRadius
            )
            .path(in: rect)
        case .topBar:
            return V6ClosedPillShape(cornerRadius: bottomCornerRadius)
                .path(in: rect)
        }
    }

    /// Radii for the shared chrome as it interpolates between the closed pill
    /// and the opened card. Closed uses a flat top and a semicircular bottom;
    /// opened notch displays add the concave top corners.
    static func chromeRadii(
        isOpened: Bool,
        topProfile: TopProfile,
        closedHeight: CGFloat
    ) -> (top: CGFloat, bottom: CGFloat) {
        let bottom = isOpened ? NotchShape.openedBottomRadius : max(closedHeight / 2, 0)
        let top: CGFloat
        if isOpened, topProfile == .notch {
            top = NotchShape.openedTopRadius
        } else {
            top = 0
        }
        return (top, bottom)
    }
}
