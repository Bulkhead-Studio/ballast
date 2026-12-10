// BulkheadOnboardingSheet.swift — Shared lightweight iOS 26/27 Liquid Glass welcome guide across Bulkhead Studio apps.
// INVARIANT: Zero network calls, zero blocking multi-step quizzes, re-launchable anytime from Settings, Dark/Light native.
// WHY: Gives Tare, Gram, Ballast, and Messanen one unmistakable, calm first-launch welcome without duplicating boilerplate.

import SwiftUI

public struct BulkheadOnboardingFeature: Identifiable, Equatable, Sendable {
    public let id: String
    public let icon: String
    public let title: String
    public let subtitle: String
    public let tint: Color

    public init(
        id: String? = nil,
        icon: String,
        title: String,
        subtitle: String,
        tint: Color = BulkheadPalette.gaugeEmerald
    ) {
        self.id = id ?? "\(icon)-\(title)"
        self.icon = icon
        self.title = title
        self.subtitle = subtitle
        self.tint = tint
    }
}

public struct BulkheadOnboardingConfig: Equatable, Sendable {
    public let appName: String
    public let tagline: String
    public let symbolName: String
    public let accentColor: Color
    public let features: [BulkheadOnboardingFeature]
    public let footnote: String?
    public let primaryActionTitle: String
    public let secondaryActionTitle: String?

    public init(
        appName: String,
        tagline: String,
        symbolName: String,
        accentColor: Color = BulkheadPalette.gaugeEmerald,
        features: [BulkheadOnboardingFeature],
        footnote: String? = "100% private · Zero analytics · Apple Health native",
        primaryActionTitle: String = "Get Started",
        secondaryActionTitle: String? = nil
    ) {
        self.appName = appName
        self.tagline = tagline
        self.symbolName = symbolName
        self.accentColor = accentColor
        self.features = features
        self.footnote = footnote
        self.primaryActionTitle = primaryActionTitle
        self.secondaryActionTitle = secondaryActionTitle
    }
}

@available(iOS 26, macOS 26, watchOS 26, *)
public struct BulkheadOnboardingSheet: View {
    public let config: BulkheadOnboardingConfig
    public let onPrimaryAction: () -> Void
    public let onSecondaryAction: (() -> Void)?

    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme

    public init(
        config: BulkheadOnboardingConfig,
        onPrimaryAction: @escaping () -> Void = {},
        onSecondaryAction: (() -> Void)? = nil
    ) {
        self.config = config
        self.onPrimaryAction = onPrimaryAction
        self.onSecondaryAction = onSecondaryAction
    }

    public var body: some View {
        ZStack {
            ambientCanvas
                .ignoresSafeArea()

            VStack(spacing: 0) {
                topBar
                    .padding(.horizontal, 20)
                    .padding(.top, 14)

                ScrollView(.vertical, showsIndicators: false) {
                    VStack(spacing: 22) {
                        heroEmblem
                            .padding(.top, 8)

                        VStack(spacing: 10) {
                            ForEach(config.features) { item in
                                featureRow(item)
                            }
                        }

                        if let footnote = config.footnote, !footnote.isEmpty {
                            HStack(spacing: 6) {
                                Image(systemName: "lock.shield.fill")
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundStyle(config.accentColor)
                                Text(footnote)
                                    .font(.system(size: 12, weight: .medium, design: .rounded))
                                    .foregroundStyle(.secondary)
                            }
                            .multilineTextAlignment(.center)
                            .padding(.top, 2)
                        }
                    }
                    .padding(.horizontal, 22)
                    .padding(.bottom, 20)
                }

                actionDeck
                    .padding(.horizontal, 22)
                    .padding(.top, 10)
                    .padding(.bottom, 20)
            }
        }
    }

    private var ambientCanvas: some View {
        ZStack {
            (colorScheme == .dark
                ? Color(red: 0.04, green: 0.05, blue: 0.08)
                : Color(red: 0.95, green: 0.97, blue: 0.99))

            Circle()
                .fill(config.accentColor.opacity(colorScheme == .dark ? 0.24 : 0.14))
                .frame(width: 320, height: 320)
                .blur(radius: 95)
                .offset(x: -70, y: -200)

            Circle()
                .fill(BulkheadPalette.hullSteel.opacity(colorScheme == .dark ? 0.18 : 0.10))
                .frame(width: 260, height: 260)
                .blur(radius: 90)
                .offset(x: 100, y: 210)
        }
    }

    private var topBar: some View {
        HStack {
            Text("BULKHEAD STUDIO")
                .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                .tracking(1.4)
                .foregroundStyle(.tertiary)

            Spacer()

            Button {
                dismiss()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 13.5, weight: .semibold))
                    .frame(width: 34, height: 34)
            }
            .buttonStyle(.glass)
            .accessibilityLabel("Dismiss Welcome Guide")
        }
    }

    private var heroEmblem: some View {
        VStack(spacing: 12) {
            ZStack {
                Circle()
                    .strokeBorder(config.accentColor.opacity(0.28), lineWidth: 1.5)
                    .frame(width: 78, height: 78)

                Image(systemName: config.symbolName)
                    .font(.system(size: 32, weight: .semibold))
                    .foregroundStyle(config.accentColor)
            }
            .frame(width: 86, height: 86)
            .glassEffect(.regular.tint(config.accentColor.opacity(0.14)), in: .circle)

            VStack(spacing: 5) {
                Text("Welcome to \(config.appName)")
                    .font(.system(size: 28, weight: .bold, design: .rounded))
                    .foregroundStyle(.primary)
                    .multilineTextAlignment(.center)

                Text(config.tagline)
                    .font(.system(size: 15, weight: .medium, design: .rounded))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 6)
        }
    }

    private func featureRow(_ item: BulkheadOnboardingFeature) -> some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: item.icon)
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(item.tint)
                .frame(width: 38, height: 38)
                .background(
                    item.tint.opacity(colorScheme == .dark ? 0.16 : 0.12),
                    in: RoundedRectangle(cornerRadius: 11, style: .continuous)
                )

            VStack(alignment: .leading, spacing: 3) {
                Text(item.title)
                    .font(.system(size: 15, weight: .semibold, design: .rounded))
                    .foregroundStyle(.primary)

                Text(item.subtitle)
                    .font(.system(size: 13, weight: .regular, design: .rounded))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .background(
            Color.primary.opacity(colorScheme == .dark ? 0.055 : 0.04),
            in: RoundedRectangle(cornerRadius: 16, style: .continuous)
        )
    }

    private var actionDeck: some View {
        VStack(spacing: 10) {
            Button {
                onPrimaryAction()
                dismiss()
            } label: {
                Text(config.primaryActionTitle)
                    .font(.system(size: 16, weight: .semibold, design: .rounded))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 13)
            }
            .buttonStyle(.glassProminent)
            .tint(config.accentColor)

            if let secondaryTitle = config.secondaryActionTitle, let onSecondaryAction {
                Button {
                    onSecondaryAction()
                    dismiss()
                } label: {
                    Text(secondaryTitle)
                        .font(.system(size: 15, weight: .semibold, design: .rounded))
                        .foregroundStyle(.primary)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 11)
                }
                .buttonStyle(.glass)
            }
        }
    }
}
