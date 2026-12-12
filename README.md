<p align="center">
  <img src="assets/bulkhead-ios-banner.svg" width="820" alt="Bulkhead Studio — Watertight Native Apple Apps" />
</p>

<p align="center">
  <a href=".agents/contract.toml"><img src="https://img.shields.io/badge/Agent--OS-Tier_2-efe9df?style=flat-square&labelColor=101116" alt="Agent-OS Tier 2" /></a>
  <a href="scripts/check-invariants.py"><img src="https://img.shields.io/badge/Gates-Self--Tested-3f9972?style=flat-square&labelColor=101116" alt="Self-tested invariants" /></a>
  <a href="SECURITY.md"><img src="https://img.shields.io/badge/Privacy-Data_Not_Collected-3f9972?style=flat-square&labelColor=101116" alt="Privacy: Data Not Collected" /></a>
  <a href="LICENSE"><img src="https://img.shields.io/badge/License-MIT-efe9df?style=flat-square&labelColor=101116" alt="MIT License" /></a>
</p>

---

**Bulkhead Studio (`bulkhead-studio/ios`)** — Open-source monorepo of watertight, zero-telemetry, Apple-native iOS 26/27 Liquid Glass apps and local MCP bridges. **Apple Health is the kernel; every app does one job cleanly; bring your own AI agent via MCP.**

## Vessels & Shared Substrates

| Path | Name | Role | Network Posture |
|---|---|---|---|
| [`apps/tare/`](apps/tare/README.md) | **Tare** | BLE smart scales & Apple Health Body Measurements + charts | Zero network |
| [`apps/ballast/`](apps/ballast/README.md) | **Ballast** | Hardware-agnostic Recovery, Strain, Sleep, Energy Bank, Journal, Watch `WorkoutKit` & agentic sync | User-configured webhooks & iCloud only |
| [`apps/gram/`](apps/gram/README.md) | **Gram** | Low-friction macro/point nutrition tracker → Apple Health `Dietary*` | Zero network |
| [`apps/messanen/`](apps/messanen/README.md) | **Messanen** | Native SMS/RCS spam gate (`ILMessageFilterExtension` + Control Center) | Zero network in filter extension |
| [`tools/telegraph-mcp/`](tools/telegraph-mcp/README.md) | **Telegraph** | Mac MCP server with phone-managed permissions for training, health reports, journal and Gram | Localhost / private overlay only |
| [`packages/`](packages/) | **Bulkhead Kits** | Shared Swift 6 packages: `BulkheadCore`, `BulkheadUI`, `BulkheadHealth` | Local SPM path deps |
| [`infra/drydock/`](infra/drydock/README.md) | **Drydock** | Shared XcodeGen, Wi-Fi `devicectl` deploy, and TestFlight release tooling | Local CLI |

## Start Here

| Need | Entry Point |
|---|---|
| Agent instructions & verification gates | [`AGENTS.md`](AGENTS.md) |
| Architectural decisions & rejected options | [`DECISIONS.md`](DECISIONS.md) |
| Trust boundaries & security policy | [`SECURITY.md`](SECURITY.md) |
| Shared signing config template | [`Config/LocalSigning.xcconfig.example`](Config/LocalSigning.xcconfig.example) |
| Executable invariants & negative controls | [`scripts/check-invariants.py`](scripts/check-invariants.py) |
