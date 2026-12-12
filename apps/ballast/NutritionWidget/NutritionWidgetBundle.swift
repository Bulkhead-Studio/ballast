import SwiftUI
import WidgetKit

@main
struct NutritionWidgetBundle: WidgetBundle {
    var body: some Widget {
        SmallNutritionWidget()
        MediumNutritionWidget()
        CircularLockScreenWidget()
        RectangularLockScreenWidget()
        InlineLockScreenWidget()
    }
}
