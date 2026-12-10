<p align="center"><img src="../../assets/telegraph-banner.svg" width="820" alt="Telegraph MCP — Local Mac MCP bridge between AI agents and Apple Health" /></p>

# Telegraph MCP (`tools/telegraph-mcp`)

The **Engine Order Telegraph** between the **Bridge** (Claude, Codex/ChatGPT, Gemini, Grok, T3) and the **Engine Room** (Apple Health + Apple Watch via `Ballast`, `Tare`, and `Gram`).

- **Zero-dependency Swift 6 binary:** Directly links `../../packages/BulkheadCore` and `../../packages/BulkheadHealth` via `BallastCommandRouter` for single-source-of-truth physiology scoring and zero schema drift.
- **Cockpit & read tools:** `get_cockpit_snapshot`, `explain_recovery`, `get_trends`, `get_workouts` (per-lap `workoutActivities` + iOS 27 HR zones), `get_daily_summary`, `get_medications` (iOS 26 read-only medications/adherence), `get_sync_status`.
- **Agentic config & Journal tools:** `get_ballast_config`, `set_ballast_config` (scopes, AI mode, sleep goal, max HR, double-write guard), `log_journal_entry`, `get_journal_impacts`.
- **Watch workout tools:** `schedule_watch_workout` (Apple `WorkoutKit` validation → iCloud `inbox/planned-workouts/` + optional `--cloudkit-nudge`), `list_planned_workouts`, `cancel_planned_workout`.
- **Nutrition tools:** `log_gram_meal` / `list_gram_meals` / `cancel_gram_meal` (`Gram`-exclusive `inbox/gram-meals/`); `log_dietary_macros` / `list_dietary_macros` / `cancel_dietary_macros` (Option B `Ballast`-owned `inbox/dietary-entries/`).
- **Run:**
  ```sh
  swift test
  swift run telegraph-mcp --container <path>                # stdio MCP (default)
  swift run telegraph-mcp --http 127.0.0.1:8787             # optional Streamable HTTP
  ```
