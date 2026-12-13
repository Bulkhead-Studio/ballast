<p align="center">
  <img src="assets/ballast-banner.svg" width="820" alt="Ballast by Bulkhead Studio — Strength, running, recovery, nutrition and weight" />
</p>

<p align="center">
  <a href="apps/ballast/project.yml"><img src="https://img.shields.io/badge/iOS_%2B_watchOS-26%2B-5ac89b?style=flat-square&labelColor=101116" alt="iOS and watchOS 26 or later" /></a>
  <a href="tools/ballast-mcp/README.md"><img src="https://img.shields.io/badge/Ballast-MCP-d7a752?style=flat-square&labelColor=101116" alt="Ballast MCP" /></a>
  <a href="SECURITY.md"><img src="https://img.shields.io/badge/Privacy-No_analytics-5ac89b?style=flat-square&labelColor=101116" alt="No analytics" /></a>
  <a href="LICENSE"><img src="https://img.shields.io/badge/License-MIT-efe9df?style=flat-square&labelColor=101116" alt="MIT license" /></a>
</p>

**Ballast** brings strength training, running, recovery, nutrition, and smart weigh-ins together on iPhone and Apple Watch. Pick what to track at setup — with only **Nutrition → Points** selected, Ballast opens straight to the food log. You can log meals and sets without an account, AI, or Apple Health access.

## Start with Ballast

| Choose | What you can do |
|---|---|
| [Strength](apps/ballast/README.md#strength-and-running) | Plan a week, start an empty lift or send a session to your Watch. Log sets, effort, muscle volume, and rest. |
| [Running](apps/ballast/README.md#strength-and-running) | Record an outdoor run in Ballast on Watch, or schedule intervals in Apple’s Workout app with WorkoutKit. |
| [Recovery and sleep](apps/ballast/README.md#recovery-and-sleep) | Review Apple Health readings, inspect transparent score math, and compare days with and without a habit. |
| [Nutrition](apps/ballast/README.md#nutrition-and-smart-scale) | Read dietary totals from Health or track portions in points with widgets and Shortcuts. |
| [Smart scale](apps/ballast/README.md#nutrition-and-smart-scale) | Pair a compatible Bluetooth scale, review unusual weigh-ins, and chart body measurements. |

[Install Ballast](infra/drydock/README.md) · [Move an existing food log or scale](apps/ballast/README.md#moving-to-ballast) · [Read the app guide](apps/ballast/README.md)

## Optional connections

Ballast uses Apple Health and a private iCloud container when available. Bulkhead Studio runs no backend, analytics service, or AI subscription. [See where data goes](SECURITY.md) before enabling any connection.

- [Ballast MCP](tools/ballast-mcp/README.md) supplies one tool contract for the in-app assistant and external agents on Mac. The managing iPhone controls what each client can read or change.
- [In-app AI](apps/ballast/README.md#ai-and-automations) supports self-serve open-source Sign in with ChatGPT, Apple Private Cloud Compute, or on-device Apple models, with zero bundled credentials.
- [Workout automations](apps/ballast/README.md#connect-a-workout-automation) can notify your own HTTPS endpoint after a lift or run, or trigger a read-only programme review.

## Repository layout

- [`apps/ballast/`](apps/ballast/README.md) — iPhone app, Apple Watch companion, embedded Nutrition/Scale modules, and Nutrition widget.
- [`tools/ballast-mcp/`](tools/ballast-mcp/README.md) — Swift 6 MCP server (`ballast-mcp`) and shared `BallastMCPCore` tool engine.
- [`packages/`](packages/) — Local Swift packages (`BulkheadCore`/`BulkheadSignals`, `BulkheadUI`, `BulkheadHealth`).
- [`infra/drydock/`](infra/drydock/README.md) — Headless Wi-Fi build, signing, and physical-device install tooling.

[Contributor instructions](AGENTS.md) · [Architecture decisions](DECISIONS.md) · [Executable checks](scripts/check-invariants.py) · [Security reporting](SECURITY.md#reporting)
