<p align="center">
  <img src="assets/ballast-banner.svg" width="820" alt="Ballast by Bulkhead Studio — Strength, running, recovery, nutrition and weight" />
</p>

<p align="center">
  <a href="apps/ballast/project.yml"><img src="https://img.shields.io/badge/iOS-26%2B-5ac89b?style=flat-square&labelColor=101116" alt="iOS 26 or later" /></a>
  <a href="tools/ballast-mcp/README.md"><img src="https://img.shields.io/badge/Ballast-MCP-d7a752?style=flat-square&labelColor=101116" alt="Ballast MCP" /></a>
  <a href="SECURITY.md"><img src="https://img.shields.io/badge/Privacy-No_analytics-5ac89b?style=flat-square&labelColor=101116" alt="No analytics" /></a>
  <a href="LICENSE"><img src="https://img.shields.io/badge/License-MIT-efe9df?style=flat-square&labelColor=101116" alt="MIT license" /></a>
</p>

**Ballast** brings strength planning, running, recovery, nutrition, and smart weigh-ins together on iPhone — delegating live strength execution to **Hevy** and cardio execution to Apple’s native **Watch Workout** app via `WorkoutKit`. Pick what to track at setup — with only **Nutrition → Points** selected, Ballast opens straight to the food log.

## Start with Ballast

| Choose | What you can do |
|---|---|
| [Strength](apps/ballast/README.md#strength-and-running) | Plan a week, push routines to Hevy’s **Ballast** folder, and auto-pull completed sets, RPE, and muscle volume via HealthKit wake. |
| [Running](apps/ballast/README.md#strength-and-running) | Schedule structured runs, rides, walks, and swims into Apple’s native Watch Workout app via WorkoutKit and review splits in History. |
| [Recovery and biology](apps/ballast/README.md#recovery-biology-and-conditions) | Review Apple Health readings, Healthspan velocity, transparent score math, and medical condition episodes. |
| [Nutrition](apps/ballast/README.md#nutrition-and-smart-scale) | Read dietary totals from Health or track portions in points with widgets and Shortcuts. |
| [Smart scale](apps/ballast/README.md#nutrition-and-smart-scale) | Pair a compatible Bluetooth scale in a dedicated Weight tab, review unusual weigh-ins, and chart body measurements. |

[Install Ballast](infra/drydock/README.md) · [Move an existing food log or scale](apps/ballast/README.md#moving-to-ballast) · [Read the app guide](apps/ballast/README.md)

## Optional connections

Ballast uses Apple Health and a private iCloud container when available. Bulkhead Studio runs no backend, analytics service, or AI subscription. [See where data goes](SECURITY.md) before enabling any connection.

- [Ballast MCP](tools/ballast-mcp/README.md) supplies one tool contract for external AI agents over stdio or private Tailscale HTTPS, controlled by one switch on iPhone.
- [Workout automations](apps/ballast/README.md#external-ai-mcp-and-automations) can notify your own private HTTPS endpoint after a completed lift or run.

## Repository layout

- [`apps/ballast/`](apps/ballast/README.md) — iPhone app, embedded Nutrition/Scale modules, and Nutrition widget.
- [`tools/ballast-mcp/`](tools/ballast-mcp/README.md) — Swift 6 MCP server (`ballast-mcp`) and shared `BallastMCPCore` tool engine.
- [`packages/`](packages/) — Local Swift packages (`BulkheadCore`/`BulkheadSignals`, `BulkheadUI`, `BulkheadHealth`).
- [`infra/drydock/`](infra/drydock/README.md) — Headless Wi-Fi build, signing, and physical-device install tooling.

[Contributor instructions](AGENTS.md) · [Architecture decisions](DECISIONS.md) · [Executable checks](scripts/check-invariants.py) · [Security reporting](SECURITY.md#reporting)
