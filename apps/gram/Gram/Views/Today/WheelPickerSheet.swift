// WheelPickerSheet.swift — Tactile Vernier dial quick-picker presented on long-press of a macro dock button.
// INVARIANT: Respects user's configured minimumIncrement step while giving 120 Hz machined dial physics and live kcal preview.
// WHY: Replaces the legacy gray UIPickerView wheel with BulkheadUI's shared BulkheadVernierDial.

import BulkheadUI
import SwiftUI

/// Sheet presented on long-press of a macro dock button.
/// Lets the user dial a custom delta respecting their configured minimum increment.
struct WheelPickerSheet: View {
    let category: PointCategory
    let increment: Double
    let onConfirm: (Double) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var selectedDelta: Double = 1.0
    @State private var confirmTrigger = 0

    private var step: Double {
        increment > 0 ? increment : 0.5
    }

    private var dialScale: VernierDialScale {
        let majorStride = max(1, Int((1.0 / step).rounded()))
        let halfStride = majorStride >= 2 ? (majorStride / 2) : nil
        return VernierDialScale(
            range: step...10.0,
            step: step,
            majorStride: majorStride,
            halfStride: halfStride
        )
    }

    private var estimatedKcal: Int {
        Int((selectedDelta * category.caloriesPerPoint).rounded())
    }

    var body: some View {
        VStack(spacing: 16) {
            Capsule()
                .fill(.secondary.opacity(0.4))
                .frame(width: 36, height: 4)
                .padding(.top, 8)

            BulkheadVernierDial(
                title: "Add \(category.displayName) · \(estimatedKcal) kcal",
                systemImage: category.systemImage,
                value: $selectedDelta,
                scale: dialScale,
                unit: category.letter,
                tint: category.color,
                style: .hero,
                customDisplayText: { "\($0.pointString) \(category.letter)" }
            )
            .padding(.horizontal)

            Button {
                confirmTrigger += 1
                onConfirm(selectedDelta)
                dismiss()
            } label: {
                Text("Add \(selectedDelta.pointString) \(category.letter)")
                    .font(.headline)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
            }
            .buttonStyle(.glassProminent)
            .tint(category.color)
            .padding(.horizontal)
            .padding(.bottom, 20)
        }
        .sensoryFeedback(.impact(weight: .medium), trigger: confirmTrigger)
    }
}
