---
name: ballast
description: Use a paired iPhone to read authorized Apple Health data, review training and schedule structured Apple Watch workouts through Ballast MCP.
---

# Ballast

Use the tools exposed to the current client. The iPhone controls the grant. Never change identities, bypass a missing permission or read the cache directly. Limit queries to the requested dates and categories. Keep samples, credentials and IDs out of logs and unrelated tools.

## Health and completed workouts

- Check `get_sync_status()` when granted. `snapshotAvailable` reports whether Health reads are available. `lastSuccessAt` is the iPhone read time. Include its time zone when freshness matters. A missing snapshot leaves the training calendar usable. Request `include_config: true` only for preferences.
- Use `read_health` for granted daily summaries, newest first in `items`. Choose `date` (YYYY-MM-DD) or `days` with optional `offset`. Check actual dates and gaps. The daily `metrics` list can select `hrv`, `resting_hr`, `sleep`, `recovery`, `activity`, `body` and `nutrition` when granted.
- For example, `read_health({"metrics":["hrv","resting_hr","sleep"],"days":14,"include_baselines":true})` adds preceding observations’ medians and sample counts for the newest returned day. Keep HRV methods separate. Explain patterns from the evidence, distinguish estimates from measurements and label missing coverage as unknown.
- Other `read_health` views include `recovery` for drivers or `cockpit` for a timeline (optional `date`), `trends` (optional `days`) and `body` (optional `days`, `through_day`). Use `view: "medications"` only for an explicit medication request. It accepts `dose_days` and `include_archived`.
- Use `get_workouts` for completed activities. Filter by `days` and `activity_type`, page with `limit` and `offset`. Set `include_segments` for lap detail. Match a workout notification by its exact `execution_id`. Avoid counting mirrored sessions twice.
- Only when asked to refresh, call `request_ballast_sync` with a stable UUID `change_id`. Reuse it on retry. A request can wait until the iPhone wakes. Verify a newer successful read before claiming completion.

## WorkoutKit calendar

1. Establish the requested activity, date, local time, IANA time zone and prescription. Call `read_training()` for revision, permissions and capacity. Check `view: "program"` with `from_day`, `through_day` and `detail: true` for conflicts. Follow `next_offset`. Check `view: "pending", status: "pending"` for outstanding workouts and queued `changes`, including moves and cancellations.
2. For one workout or a program, call `preview_training_change` with a fresh UUID `change_id`, observed `base_revision` and `actions`. A `put` replaces a full slot. Keep stable slot IDs, define a program before referring to it and include a time for Watch delivery. For a cancellation use `{"kind":"cancel","id":"<existing session UUID>"}`. Review the affected sessions and approval requirement. A preview alone never submits.
3. Within the user’s authorization, call `apply_training_change` with only the returned `draft_id`. The Mac retains drafts in memory for up to ten minutes. Retry the same draft after an ambiguous response. If unavailable, first check the original `change_id`. Re-read the calendar and preview again only if needed. Never submit a duplicate change.
4. Check `read_training({"view":"status","change_id":"<original UUID>"})` for the phone’s decision. Use `view: "program"` with the change ID for a receipt or with `session_id` for delivery. Distinguish queued, accepted, revised and rejected. Say “scheduled on Watch” only after that session shows scheduled delivery.
