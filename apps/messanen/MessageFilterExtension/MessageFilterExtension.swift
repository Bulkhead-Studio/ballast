// Sandboxed IdentityLookup Message Filter Extension for Messanen.
// INVARIANT: 100% offline, read-only App Group access, zero network calls, zero Core ML allocations,
// <2 ms pure-Swift inference so battery impact is effectively zero and Jetsam OOM is impossible.
// PRIVACY INVARIANT: os.Logger emits ONLY non-PII verdict metadata (source, mode, action, subAction,
// reasonCategory, ruleID, score, latencyMs) — never sender, phone number, SMS body, or raw reason.

import Foundation
import IdentityLookup
import MessanenCore
import os

final class MessageFilterExtension: ILMessageFilterExtension {}

extension MessageFilterExtension: ILMessageFilterQueryHandling, ILMessageFilterCapabilitiesQueryHandling {
    private static let logger = Logger(
        subsystem: Bundle.main.bundleIdentifier ?? "studio.bulkhead.messanen.filter",
        category: "filter"
    )

    private static var appGroupID: String {
        (Bundle.main.object(forInfoDictionaryKey: "MessanenAppGroup") as? String)
            ?? "group.studio.bulkhead.dev.messanen"
    }

    func handle(
        _ capabilitiesQueryRequest: ILMessageFilterCapabilitiesQueryRequest,
        context: ILMessageFilterExtensionContext,
        completion: @escaping (ILMessageFilterCapabilitiesQueryResponse) -> Void
    ) {
        Self.logger.notice("capabilities query")
        // Messanen routes strictly to Inbox (.allow) or Spam (.junk) — advertise zero
        // Transactions/Promotions sub-actions so iOS Messages never spawns unused sub-folders.
        let response = ILMessageFilterCapabilitiesQueryResponse()
        response.transactionalSubActions = []
        response.promotionalSubActions = []
        completion(response)
    }

    func handle(
        _ queryRequest: ILMessageFilterQueryRequest,
        context: ILMessageFilterExtensionContext,
        completion: @escaping (ILMessageFilterQueryResponse) -> Void
    ) {
        let loaded = SharedPackStore.loadReadOnlyWithSource(appGroupID: Self.appGroupID)
        let evaluator = FilterEvaluator(pack: loaded.pack)

        let message = SMSMessage(
            sender: queryRequest.sender ?? "",
            body: queryRequest.messageBody ?? "",
            receiverISOCountryCode: queryRequest.receiverISOCountryCode
        )
        let decision = evaluator.evaluate(message)

        let source = loaded.source.rawValue
        let mode = loaded.pack.gateMode.rawValue
        let summary = decision.privacySafeLogSummary
        Self.logger.notice("eval source=\(source, privacy: .public) mode=\(mode, privacy: .public) \(summary, privacy: .public)")

        let response = ILMessageFilterQueryResponse()
        response.action = Self.mapAction(decision.action)
        // IdentityLookup only pairs subActions with .transaction or .promotion;
        // .allow, .junk, and .none must always return .none.
        response.subAction = Self.mapSubAction(decision.subAction, for: decision.action)
        completion(response)
    }

    private static func mapAction(_ action: FilterAction) -> ILMessageFilterAction {
        switch action {
        case .allow: return .allow
        case .junk: return .junk
        case .promotion: return .promotion
        case .transaction: return .transaction
        case .none: return .none
        }
    }

    private static func mapSubAction(_ sub: FilterSubAction, for action: FilterAction) -> ILMessageFilterSubAction {
        switch action {
        case .allow, .junk, .none:
            return .none
        case .transaction:
            switch sub {
            case .transactionalOthers: return .transactionalOthers
            case .transactionalFinance: return .transactionalFinance
            case .transactionalOrders: return .transactionalOrders
            case .transactionalReminders: return .transactionalReminders
            case .transactionalHealth: return .transactionalHealth
            case .transactionalCarrier: return .transactionalCarrier
            default: return .none
            }
        case .promotion:
            switch sub {
            case .promotionalOthers: return .promotionalOthers
            case .promotionalOffers: return .promotionalOffers
            case .promotionalCoupons: return .promotionalCoupons
            default: return .none
            }
        }
    }
}
