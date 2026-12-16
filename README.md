<p align="center">
  <img src="assets/ballast-banner.svg" width="820" alt="Ballast by Bulkhead Studio — Apple Health, WorkoutKit and MCP" />
</p>

<p align="center">
  <a href="apps/ballast/project.yml"><img src="https://img.shields.io/badge/iOS-26%2B-5ac89b?style=flat-square&labelColor=101116" alt="iOS 26 or later" /></a>
  <a href="tools/ballast-mcp/README.md"><img src="https://img.shields.io/badge/Ballast-MCP-d7a752?style=flat-square&labelColor=101116" alt="Ballast MCP" /></a>
  <a href="SECURITY.md"><img src="https://img.shields.io/badge/Privacy-No_analytics-5ac89b?style=flat-square&labelColor=101116" alt="No analytics" /></a>
  <a href="LICENSE"><img src="https://img.shields.io/badge/License-MIT-efe9df?style=flat-square&labelColor=101116" alt="MIT license" /></a>
</p>

Three native iPhone apps and a Mac menu-bar app share Swift packages and a [design system](packages/BulkheadUI/Sources/BulkheadUI/BulkheadTokens.swift). Install the ones you use.

| App | What it does |
|---|---|
| [Ballast](apps/ballast/README.md) | Gives approved [MCP agents](tools/ballast-mcp/README.md) access to Apple Health snapshots and schedules structured workouts in Workout on Apple Watch. |
| [Ballast for Mac](apps/ballast-mac/README.md) | Pairs with Ballast on iPhone, runs the MCP server and connects local agents. Optionally starts a review after a run. |
| [Gram](apps/gram/README.md) | Logs portions, meals and goals locally with a widget and Shortcuts. Exports dietary estimates to Health when enabled. |
| [Tare](apps/tare/README.md) | Pairs with a Bluetooth scale, holds uncertain readings for review and saves measurements in Health. |

## Upgrade from the combined app

Keep Ballast installed. [Install Gram, update Ballast in place, then install Tare](infra/drydock/README.md). Open Ballast before Tare to transfer settings and held readings. Replace any Ballast nutrition widgets and Shortcuts with Gram’s.

Use Apple Health for insights, Fitness and Workout for runs, and your preferred strength app for lifting. If you use Hevy, connect the agent to [Hevy](https://www.hevyapp.com/hevy-mcp/) directly.

## Privacy and development

Gram, GramWidget and Tare run offline. Ballast’s external access starts off. [Review the data boundaries](SECURITY.md) before enabling MCP or workout notifications.

[Build and test](AGENTS.md) · [Decisions](DECISIONS.md) · [Repository checks](scripts/check-invariants.py) · [Security reporting](SECURITY.md#reporting)
