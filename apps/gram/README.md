# Gram

Gram is a local, points-based food log for iPhone. It opens directly to the [daily dial](Gram/Views/Today/GramRootView.swift).

- Tap a macro to add points, swipe down to subtract, or hold to use the wheel. Tap the totals to switch between points and grams.
- Use **+** for meals, custom portions, fiber and water. Open History to review or edit entries.
- Open Settings to choose daily targets, weekly profiles, reminders, and separate Apple Health options for reading weight and exporting nutrition. Calories and macro amounts are estimates.
- Add a Gram widget or use **Log Meal in Gram** in Shortcuts. The [inbox](Gram/Services/GramInboxIngestor.swift) applies queued entries when Gram opens.

## Upgrade

Install Gram before removing the previous food tracker. Use only one app to log meals during the handoff. Gram [opens the original App Group store](Gram/GramApp.swift) in place. If the store is unavailable, unlock the phone and retry.

Check the log, targets, and reminders. Replace any Ballast widgets or Shortcuts with Gram’s. Review notification and Apple Health permissions in Gram. Days already exported by Ballast stay [protected from duplicate writes](Gram/Services/HealthKitNutritionSync.swift), so edits to those days remain local.

## Build

Run [Drydock](../../infra/drydock/README.md) from the repository root with `./infra/drydock/deploy-wifi.sh apps/gram Gram --release`. Both the app and its widget need the existing Gram App Group. Neither requires cloud storage or network access.
