// GramTargetsTools — read the published point targets and enqueue a revision-checked edit.
// INVARIANT: All edits are scoped to the active nutrition grant. Ballast alone acknowledges application.
// WHY: Target changes must preserve body stats, app preferences and every unmentioned day.

import BulkheadHealth
import Foundation

extension BallastMCPServer {
    static let gramTargetsDefinitions: [JSONValue] = {
        let uuid = JSONValue.object(["type": .string("string"), "format": .string("uuid")])
        let status = JSONValue.object(["type": .string("string"), "enum": .array([
            .string("queued"), .string("applied"), .string("rejected")
        ])])
        let kinds = GramDayType.allCases.map(\.rawValue)
        let day = JSONValue.object(["type": .string("string"), "enum": .array(kinds.map(JSONValue.string))])
        let assignments = ToolSchemas.object(Dictionary(uniqueKeysWithValues: (1...7).map { (String($0), day) }))
        func targets(edit: Bool) -> ToolFields {
            func points(_ lower: Double) -> JSONValue {
                var bounds: ToolFields = ["type": .string("number")]
                if edit {
                    bounds["minimum"] = .double(lower)
                    bounds["maximum"] = .int(20)
                    bounds["multipleOf"] = .double(0.5)
                }
                return .object(bounds)
            }
            let values = ToolSchemas.object(["protein": points(1), "carb": points(0.5), "fat": points(0.5)],
                                                 edit ? [] : ["protein", "carb", "fat"])
            return [
                "base": values, "weekly": .object(["type": .string("boolean")]), "assignments": assignments,
                "profiles": ToolSchemas.object(Dictionary(uniqueKeysWithValues: kinds.map { ($0, values) }))
            ]
        }
        var snapshot = targets(edit: false)
        snapshot["revision"] = uuid
        snapshot["status"] = status
        snapshot["change_id"] = uuid
        var patch = targets(edit: true)
        patch["change_id"] = uuid
        patch["base_revision"] = uuid
        return [
            ToolSchemas.tool("get_nutrition_targets",
                "Read Ballast point targets, weekday assignments (1 Monday to 7 Sunday) and revision. Supply change_id for your edit status. Open Ballast on iPhone to sync.",
                ToolSchemas.object(["change_id": uuid]),
                ToolSchemas.object(snapshot, ["revision", "base", "weekly", "assignments", "profiles"])),
            ToolSchemas.tool("set_nutrition_targets",
                "Queue a partial edit in half-point steps. Use the latest revision and a new change_id. Set weekly to enable day profiles. Omitted values stay unchanged. Retry with the same arguments.",
                ToolSchemas.object(patch, ["base_revision", "change_id"]),
                ToolSchemas.object(["change_id": uuid, "status": status], ["change_id", "status"]), write: true)
        ]
    }()

    func gramTargetsTool(_ name: String, _ args: ToolFields, grant: AgentGrant) throws -> JSONValue {
        guard grant.agentID == agentID else { throw ToolIssue("name", "Tool unavailable") }
        let inbox = GramTargetsInbox(store: router.store)
        let caller = AgentDelegation(grant)
        let change = args["change_id"]?.stringValue.flatMap(UUID.init(uuidString:))
        do {
            if name == "get_nutrition_targets" {
                let (targets, status) = try inbox.targets(for: caller, changeID: change)
                var result = try JSONDecoder().decode(JSONValue.self, from: JSONEncoder().encode(targets)).objectValue ?? [:]
                if let change, let status {
                    result["change_id"] = .string(change.uuidString)
                    result["status"] = .string(status.rawValue)
                }
                return .object(result)
            }
            guard let change, let revision = args["base_revision"]?.stringValue.flatMap(UUID.init(uuidString:)) else {
                throw ToolIssue("arguments", "Supply change_id and base_revision")
            }
            let data = try JSONEncoder().encode(args.filter { $0.key != "base_revision" && $0.key != "change_id" })
            let patch = try JSONDecoder().decode(GramTargetPatch.self, from: data)
            let status = try inbox.submit(patch, id: change, baseRevision: revision, caller: caller)
            return .object(["change_id": .string(change.uuidString), "status": .string(status.rawValue)])
        } catch let error as GramTargetError {
            throw ToolIssue("targets", error.localizedDescription, code: "gram_targets")
        } catch {
            throw ToolIssue("targets", "Ballast targets unavailable", code: "unavailable")
        }
    }
}
