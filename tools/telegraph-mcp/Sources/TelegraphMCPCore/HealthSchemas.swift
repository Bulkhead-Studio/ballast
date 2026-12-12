// HealthSchemas — describe and validate the fields that a delegated agent may supply.
// INVARIANT: The schema used for tools/list also rejects unknown inputs at invocation.
// WHY: Accepting a general settings patch could allow clients to turn on new data routes.

import Foundation

extension ToolSchemas {
    static let healthDefinitions: [JSONValue] = {
        func entry(_ name: String, _ description: String, _ fields: ToolFields = [:], _ required: [String] = [],
                   write: Bool = false, destructive: Bool = false) -> JSONValue {
            .object([
                "name": .string(name), "description": .string(description),
                "inputSchema": object(fields, required),
                "annotations": .object(["readOnlyHint": .bool(!write), "destructiveHint": .bool(destructive),
                                        "openWorldHint": .bool(false)])
            ])
        }
        let days = integer(1, 365)
        let offset = integer(0, 1_000_000)
        let dateRange: ToolFields = ["days": days, "date": day, "offset": offset]
        let tags: JSONValue = .object(["oneOf": .array([
            string, object(["tag": string, "value": number, "unit": string], ["tag"])
        ])])
        let meal: ToolFields = ["id": uuid, "label": string, "date": day, "note": string,
                                "fiber_grams": number, "water_milliliters": number]
        let filter: ToolFields = ["date": day, "limit": integer(1, 250), "offset": offset, "status": choice("pending", "ingested", "cancelled", "removed")]
        let gram = meal.merging(["emoji": string, "protein_points": number, "carb_points": number,
                                 "fat_points": number, "alcohol_points": number, "cheat_points": number]) { _, new in new }
        let raw = meal.merging(["energy_kcal": number, "protein_grams": number,
                                "carbohydrates_grams": number, "fat_grams": number]) { _, new in new }

        return [
            entry("get_cockpit_snapshot", "Read daily readiness, sleep, strain, vitals and permitted timeline items. Defaults to the latest synced day.", ["date": day]),
            entry("explain_recovery", "Explain the day's recovery against preceding baselines.", ["date": day]),
            entry("get_trends", "Read up to a year of daily scores, trends and permitted measurements.", ["days": days]),
            entry("get_body_trends", "Read five body measurement trends, including coverage and freshness, optionally through a past day.", ["days": days, "through_day": day]),
            entry("get_workouts", "Read Apple Health workout history with optional laps and running metrics.",
                  ["days": days, "offset": offset, "activity_type": string, "limit": integer(1, 250), "include_segments": bool]),
            entry("get_daily_summary", "Read permitted sleep, activity, body or nutrition totals. Supply a day or page newest first with days and offset.", dateRange),
            entry("get_medications", "Read medications shared with Ballast and recent recorded doses.",
                  ["include_archived": bool, "dose_days": days]),
            entry("request_ballast_sync", "Request a refresh on the managing iPhone at its next wake. Reuse change_id on retry. Check get_sync_status for completion.",
                  ["change_id": uuid], ["change_id"], write: true),
            entry("get_sync_status", "Check the last successful sync, unlock deferral and permitted counts."),
            entry("get_ballast_config", "Read Ballast preferences and enabled features."),
            entry("set_ballast_config", "Change calibration and discovery preferences. Hours are 4–12, heart rate is 130–225 bpm.",
                  ["body_outlier_discovery": bool, "vitals_outlier_discovery": bool, "preferred_sleep_source": string,
                   "sleep_goal_hours": .object(["type": .string("number"), "minimum": .int(4), "maximum": .int(12)]),
                   "max_heart_rate_bpm": .object(["type": .string("number"), "minimum": .int(130), "maximum": .int(225)])],
                  write: true),
            entry("get_journal_entries", "Read saved check-ins with notes and tags. Supply a day or page newest first with days and offset.", dateRange),
            entry("log_journal_entry", "Merge journal tags. Replacing tags or notes also requires journal read access.",
                  ["date": day, "tags": array(tags, min: 1, max: 100), "note": string, "merge_existing": bool],
                  ["tags"], write: true),
            entry("remove_journal_tags", "Remove named check-in tags or clear a note. Other fields stay unchanged.",
                  ["date": day, "tags": array(string, max: 100), "clear_note": bool], ["date"], write: true, destructive: true),
            entry("get_journal_impacts", "Compare next-day recovery or weight by habit. Minimum three pairs per group. Associations do not establish cause.",
                  ["days": days, "outcome": choice("recovery", "weight"), "min_samples": integer(1, 365)]),
            entry("log_gram_meal", "Queue a Gram meal. Use one stable UUID per meal, including retries. Protein, carb, alcohol and cheat points are 200 kcal each. Fat points are 120 kcal.",
                  gram, ["id", "label"], write: true),
            entry("list_gram_meals", "Check this agent’s Gram inbox and ingestion status.", filter),
            entry("cancel_gram_meal", "Ask Gram to remove this agent’s meal and resync totals.",
                  ["id": uuid], ["id"], write: true, destructive: true),
            entry("log_dietary_macros", "Queue raw macros for Ballast when enabled. Use a stable UUID. Never send the same meal to Gram.",
                  raw, ["id", "label"], write: true),
            entry("list_dietary_macros", "Check this agent’s Ballast nutrition inbox.", filter),
            entry("cancel_dietary_macros", "Cancel a pending entry. Does not remove previously saved Apple Health data.",
                  ["id": uuid], ["id"], write: true, destructive: true)
        ]
    }()
}
