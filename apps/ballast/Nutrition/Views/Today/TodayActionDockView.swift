// TodayActionDockView — Single unified Liquid Glass capsule dock sitting cleanly in the thumb zone (zero overlap).
// INVARIANT: One continuous machined glass pill (never 4 chunky overlapping squircles) with tap (+inc), swipe-down (-inc), and hold (wheel).
// WHY: Eliminates visual collision and aligns Nutrition’s primary control bar with iOS 26/27 first-party hardware craft.

import BulkheadUI
import SwiftUI

struct TodayActionDockView: View {
    let increment: Double
    let proteinCurrent: Double
    let carbCurrent: Double
    let fatCurrent: Double
    let onAddMacro: (PointCategory, Double) -> Void
    let onCustom: () -> Void

    @State private var addTrigger = 0
    @State private var subtractTrigger = 0

    private func current(for category: PointCategory) -> Double {
        switch category {
        case .protein: proteinCurrent
        case .carb: carbCurrent
        case .fat: fatCurrent
        default: 0
        }
    }

    var body: some View {
        HStack(spacing: 4) {
            ForEach([PointCategory.protein, .carb, .fat], id: \.self) { category in
                MacroDockSegment(
                    category: category,
                    increment: increment,
                    canDecrement: current(for: category) > 0,
                    onAdd: { delta in
                        if delta < 0 {
                            subtractTrigger += 1
                        } else {
                            addTrigger += 1
                        }
                        onAddMacro(category, delta)
                    }
                )
            }

            Capsule()
                .fill(Color.primary.opacity(0.12))
                .frame(width: 1, height: 28)
                .padding(.horizontal, 2)

            Button {
                addTrigger += 1
                onCustom()
            } label: {
                Image(systemName: "plus")
                    .font(.system(size: 17, weight: .bold))
                    .foregroundStyle(.primary)
                    .frame(width: 48, height: 48)
                    .background(Color.primary.opacity(0.08), in: .circle)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Meals, Extras & Custom Entry")
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 7)
        .glassEffect(.regular.interactive(), in: .capsule)
        .padding(.horizontal, 18)
        .padding(.bottom, 10)
        .sensoryFeedback(.impact(weight: .medium), trigger: addTrigger)
        .sensoryFeedback(.impact(weight: .light), trigger: subtractTrigger)
    }
}

// MARK: - Macro Dock Segment

private struct MacroDockSegment: View {
    let category: PointCategory
    let increment: Double
    let canDecrement: Bool
    let onAdd: (Double) -> Void

    @State private var showPicker = false
    @State private var longPressTrigger = 0
    @State private var isPressed = false
    @State private var dragOffsetY: CGFloat = 0

    var body: some View {
        HStack(spacing: 7) {
            ZStack {
                Circle()
                    .fill(category.color.opacity(0.18))
                    .frame(width: 30, height: 30)

                Circle()
                    .strokeBorder(category.color.opacity(0.75), lineWidth: 1.5)
                    .frame(width: 30, height: 30)

                Text(category.letter)
                    .font(.system(size: 13.5, weight: .heavy, design: .rounded))
                    .foregroundStyle(category.color)
            }

            Text("+\(increment.pointString)")
                .font(.system(size: 13, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(.primary)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .frame(maxWidth: .infinity)
        .frame(height: 48)
        .background(
            isPressed ? category.color.opacity(0.16) : Color.clear,
            in: .capsule
        )
        .contentShape(.capsule)
        .scaleEffect(isPressed ? 0.94 : 1.0)
        .offset(y: min(max(dragOffsetY * 0.25, 0), 7))
        .animation(.spring(duration: 0.2, bounce: 0.28), value: isPressed)
        .onTapGesture {
            pulsePress()
            onAdd(increment)
        }
        .onLongPressGesture(minimumDuration: 0.42) {
            longPressTrigger += 1
            showPicker = true
        }
        .gesture(
            DragGesture(minimumDistance: 20)
                .onChanged { value in
                    if canDecrement && value.translation.height > 0 && abs(value.translation.height) > abs(value.translation.width) {
                        dragOffsetY = value.translation.height
                    }
                }
                .onEnded { value in
                    withAnimation(.spring(duration: 0.25, bounce: 0.3)) {
                        dragOffsetY = 0
                    }
                    if canDecrement && value.translation.height > 26 && abs(value.translation.height) > abs(value.translation.width) {
                        onAdd(-increment)
                    }
                }
        )
        .sensoryFeedback(.impact(weight: .heavy), trigger: longPressTrigger)
        .accessibilityElement(children: .ignore)
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel("Add \(increment.pointString) \(category.displayName)")
        .accessibilityHint("Tap to add, swipe down to subtract, or hold for precision wheel.")
        .accessibilityAction {
            onAdd(increment)
        }
        .sheet(isPresented: $showPicker) {
            WheelPickerSheet(
                category: category,
                increment: increment,
                onConfirm: { delta in
                    onAdd(delta)
                }
            )
            .presentationDetents([.height(300)])
            .presentationDragIndicator(.visible)
        }
    }

    private func pulsePress() {
        isPressed = true
        Task {
            try? await Task.sleep(for: .milliseconds(110))
            isPressed = false
        }
    }
}
