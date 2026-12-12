<p align="center">
  <img src="assets/ballast-banner.svg" width="820" alt="Ballast by Bulkhead Studio — Strength, running, recovery, nutrition and weight" />
</p>

<p align="center">
  <a href="apps/ballast/project.yml"><img src="https://img.shields.io/badge/iOS_%2B_watchOS-26%2B-5ac89b?style=flat-square&labelColor=101116" alt="iOS and watchOS 26 or later" /></a>
  <a href="tools/ballast-mcp/README.md"><img src="https://img.shields.io/badge/Ballast-MCP-d7a752?style=flat-square&labelColor=101116" alt="Ballast MCP" /></a>
  <a href="SECURITY.md"><img src="https://img.shields.io/badge/Privacy-No_analytics-5ac89b?style=flat-square&labelColor=101116" alt="No analytics" /></a>
  <a href="LICENSE"><img src="https://img.shields.io/badge/License-MIT-efe9df?style=flat-square&labelColor=101116" alt="MIT license" /></a>
</p>

**Ballast** brings strength training, running, recovery, nutrition and weigh-ins together on iPhone and Apple Watch. Pick what to track at setup. With just **Nutrition → Points** selected, Ballast opens straight to the food log. You can log meals and sets without an account, AI or Apple Health access.

## Start with Ballast

| Choose | What you can do |
|---|---|
| [Strength](apps/ballast/README.md#strength-and-running) | Plan a week, start an empty lift or send a session to your Watch. Log sets, effort and rest. |
| [Running](apps/ballast/README.md#strength-and-running) | Start an outdoor run in Ballast on Watch, or schedule intervals in Apple’s Workout app with WorkoutKit. |
| [Recovery and sleep](apps/ballast/README.md#recovery-and-sleep) | Review Apple Health readings, see how scores are calculated and compare days with and without a habit. |
| [Nutrition](apps/ballast/README.md#nutrition-and-smart-scale) | Read dietary totals from Health or track portions in points with widgets and Shortcuts. |
| [Smart scale](apps/ballast/README.md#nutrition-and-smart-scale) | Pair a compatible Bluetooth scale, review unusual weigh-ins and chart body measurements. |

[Install Ballast](infra/drydock/README.md) · [Move an existing food log or scale](apps/ballast/README.md#moving-to-ballast) · [Read the app guide](apps/ballast/README.md)

## Optional connections

Ballast uses Apple Health and a private iCloud container when available. Bulkhead Studio runs no backend, analytics service or AI subscription. [See where data goes](SECURITY.md) before enabling a connection.

- [Ballast MCP](tools/ballast-mcp/README.md) supplies the tools for the in-app assistant and external agents on Mac. The managing iPhone controls what each can read or change.
- [In-app AI](apps/ballast/README.md#ai-and-automations) offers eligible Apple models or a separately configured ChatGPT connection. The source build includes no ChatGPT credentials.
- [Workout automations](apps/ballast/README.md#connect-a-workout-automation) can notify your own endpoint after a lift or run. You can also opt into a read-only programme review.

## Repository

[Ballast](apps/ballast/) and the separate [Messanen SMS/RCS filter](apps/messanen/README.md) live under `apps/`. [Shared Swift packages](packages/) provide health logic, common types and UI. [Drydock](infra/drydock/README.md) builds and installs development copies.

[Contributor instructions](AGENTS.md) · [Architecture decisions](DECISIONS.md) · [Executable checks](scripts/check-invariants.py) · [Security reporting](SECURITY.md#reporting)
