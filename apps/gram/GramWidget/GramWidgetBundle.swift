import SwiftUI
import WidgetKit

@main
struct GramWidgetBundle: WidgetBundle {
    var body: some Widget {
        SmallGramWidget()
        MediumGramWidget()
        CircularLockScreenWidget()
        RectangularLockScreenWidget()
        InlineLockScreenWidget()
    }
}
