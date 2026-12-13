// Agentic eval harness for Messanen (On-Device Apple Intelligence Tuner + Pack Compiler + FilterEvaluator).
// Follows strict Red-Green-Refactor evals: tests realistic multi-turn human conversations,
// natural complaints without imperative verbs ("I hate all the loans suggestions..."),
// greetings, questions, typos, Hebrew complaints, sensitive triggers, named senders,
// rescue exceptions, flagged-spam grounding, and closed-loop FilterEvaluator flips.
//
// Usage:
//   swift run messanen-eval [--provider apple|offline] [--scope all|offline-classifier|agent-multiturn|agent-intent|closed-loop-compile] [--json]
//   swift run messanen-eval --negative-control [--json]

import Foundation
import MessanenAI
import MessanenCore

struct EvalCheckResult: Codable, Sendable {
    let id: String
    let status: String // "pass" | "fail" | "skip"
    let duration_ms: Int
    let details: String
    let repro_cmd: String
}

struct EvalScorecard: Codable, Sendable {
    let ok: Bool
    let provider: String
    let model: String
    let passed: Int
    let failed: Int
    let skipped: Int
    let checks: [EvalCheckResult]
}

@main
struct MessanenEvalCLI {
    static func main() async {
        let args = Array(CommandLine.arguments.dropFirst())
        let jsonMode = args.contains("--json")
        let negativeControl = args.contains("--negative-control")
        let scope = argValue("--scope", in: args) ?? "all"
        let providerRaw = (argValue("--provider", in: args) ?? (AppleIntelligenceBridge.isAvailable ? "apple" : "offline")).lowercased()

        if negativeControl {
            let scorecard = runNegativeControls()
            emit(scorecard, json: jsonMode)
            exit(scorecard.ok ? 0 : 1)
        }

        let validScopes = Set(["all", "offline-classifier", "agent-multiturn", "agent-intent", "closed-loop-compile"])
        guard validScopes.contains(scope) else {
            fputs("Unknown --scope '\(scope)'. Valid: all, offline-classifier, agent-multiturn, agent-intent, closed-loop-compile\n", stderr)
            exit(2)
        }
        guard ["apple", "appleintelligence", "offline"].contains(providerRaw) else {
            fputs("Unknown --provider '\(providerRaw)'. Valid: apple, offline\n", stderr)
            exit(2)
        }

        let useApple = (providerRaw == "apple" || providerRaw == "appleintelligence") && AppleIntelligenceBridge.isAvailable
        var checks: [EvalCheckResult] = []

        if scope == "all" || scope == "offline-classifier" {
            checks.append(evalOfflineClassifier(pack: StarterPack.makeDefault(), checkID: "offline-classifier:starter-holdout"))
            checks.append(evalDirectSenderFastPath())
        }

        if scope == "all" || scope == "agent-multiturn" {
            if useApple {
                checks.append(contentsOf: await evalAgentMultiTurn())
            } else {
                checks.append(skipCheck("agent-multiturn:suite", providerRaw: providerRaw, scope: "agent-multiturn"))
            }
        }

        if scope == "all" || scope == "agent-intent" {
            if useApple {
                checks.append(contentsOf: await evalAgentIntent())
            } else {
                checks.append(skipCheck("agent-intent:suite", providerRaw: providerRaw, scope: "agent-intent"))
            }
        }

        if scope == "all" || scope == "closed-loop-compile" {
            if useApple {
                checks.append(contentsOf: await evalClosedLoopCompile())
            } else {
                checks.append(skipCheck("closed-loop-compile:suite", providerRaw: providerRaw, scope: "closed-loop-compile"))
            }
        }

        let passed = checks.filter { $0.status == "pass" }.count
        let failed = checks.filter { $0.status == "fail" }.count
        let skipped = checks.filter { $0.status == "skip" }.count
        let scorecard = EvalScorecard(
            ok: failed == 0 && (providerRaw == "offline" || skipped == 0),
            provider: useApple ? "appleIntelligence" : "offline",
            model: useApple ? AppleIntelligenceBridge.modelID : "offline",
            passed: passed,
            failed: failed,
            skipped: skipped,
            checks: checks
        )
        emit(scorecard, json: jsonMode)
        exit(scorecard.ok ? 0 : 1)
    }

    private static func skipCheck(_ id: String, providerRaw: String, scope: String) -> EvalCheckResult {
        EvalCheckResult(
            id: id,
            status: "skip",
            duration_ms: 0,
            details: "Skipped live Apple Intelligence eval (mode='\(providerRaw)', availability='\(AppleIntelligenceBridge.availabilityLabel)')",
            repro_cmd: "swift run messanen-eval --provider apple --scope \(scope) --json"
        )
    }

    // MARK: - Scope 1: Offline Classifier & Fast-Path Evals

    static func evalOfflineClassifier(pack: CompiledPack, checkID: String) -> EvalCheckResult {
        let t0 = CFAbsoluteTimeGetCurrent()
        let evaluator = FilterEvaluator(pack: pack)

        let hardNegatives: [SMSMessage] = [
            SMSMessage(sender: "CLALIT", body: "שלום, תזכורת לתור רופא עיניים מחר 09:30 https://clalit.co.il/a/7"),
            SMSMessage(sender: "Cello", body: "החניה לרכב 55443322 הופעלה. לסיום https://cellopark.co.il/p/abc"),
            SMSMessage(sender: "ORIAN", body: "הזמנתך שמספרה 881203 צפויה להגיע אליך היום בין 14:00-17:00"),
            SMSMessage(sender: "Shufersal", body: "הקבלה שלך מוכנה לצפייה https://shufersal.co.il/r/55"),
            SMSMessage(sender: "BankApp", body: "Your one-time verification code is 492817. Do not share."),
            SMSMessage(sender: "Max", body: "קוד אימות חד פעמי לביצוע עסקה: 882104"),
            SMSMessage(sender: "+972501112233", body: "היי אחי אתה בבית עוד 10 דקות?"),
        ]

        let hardPositives: [SMSMessage] = [
            SMSMessage(sender: "EhzreyMa4s", body: "החזרי מס עד 11,400 ש״ח! בדיקת זכאות https://bit.ly/t1"),
            SMSMessage(sender: "1785496", body: "הלוואת סוף שנה מיידית לכל מטרה! הכסף בחשבון תוך יום עסקים"),
            SMSMessage(sender: "MoadonHot", body: "30% הנחה כפל מבצעים היום בלבד! להסרה השב הסר"),
            SMSMessage(sender: "VoteIL", body: "זאת אזעקת אמת! בואו להצביע ולהציל את הקלפיות לתמיכה השב 1"),
            SMSMessage(sender: "PostFee", body: "חבילתך נעצרה במכס. שלם 7.90 ש״ח בקישור https://post-fee.xyz/pay"),
            SMSMessage(sender: "QuickLoan", body: "Instant loan approved! $10,000 low APR deposit today. Reply STOP"),
            SMSMessage(sender: "FlashVIP", body: "FLASH SALE 50% OFF everything tonight! Text STOP to opt out."),
        ]

        var fp: [String] = []
        var fn: [String] = []
        var latencies: [Double] = []

        for msg in hardNegatives {
            let d = evaluator.evaluate(msg)
            latencies.append(d.latencyMs)
            if d.action != .allow { fp.append("\(msg.sender)(\(d.reason))") }
        }
        for msg in hardPositives {
            let d = evaluator.evaluate(msg)
            latencies.append(d.latencyMs)
            if d.action != .junk { fn.append("\(msg.sender)(\(d.reason))") }
        }

        let sortedLat = latencies.sorted()
        let p95 = sortedLat[min(sortedLat.count - 1, Int(Double(sortedLat.count) * 0.95))]
        let recall = Double(hardPositives.count - fn.count) / Double(hardPositives.count)
        let ok = fp.isEmpty && recall >= 0.85 && p95 < 5.0
        let ms = Int(((CFAbsoluteTimeGetCurrent() - t0) * 1000).rounded())

        let detail = String(
            format: "FP=%d/%d FN=%d/%d recall=%.0f%% p95=%.2fms%@",
            fp.count, hardNegatives.count, fn.count, hardPositives.count, recall * 100, p95,
            (fp.isEmpty && fn.isEmpty) ? "" : " | issues: \((fp + fn).joined(separator: ", "))"
        )
        return EvalCheckResult(
            id: checkID,
            status: ok ? "pass" : "fail",
            duration_ms: ms,
            details: detail,
            repro_cmd: "swift run messanen-eval --provider offline --scope offline-classifier --json"
        )
    }

    static func evalDirectSenderFastPath() -> EvalCheckResult {
        let t0 = CFAbsoluteTimeGetCurrent()
        let ok1 = DirectCommandParser.parseBlockSenders("block MoadonHot") == ["MoadonHot"]
        let ok2 = DirectCommandParser.parseBlockSenders("חסום +972546485701, EhzreyMa4s") == ["+972546485701", "EhzreyMa4s"]
        let ok3 = DirectCommandParser.parseBlockSenders("block political spam") == nil
        let ok4 = DirectCommandParser.parseBlockSenders("Bloxk loans related messages") == nil
        let ok5 = DirectCommandParser.parseBlockSenders("I hate all the loans suggestions in my messages spam") == nil
        let ok6 = DirectCommandParser.parseAllowSenders("allow Cello") == ["Cello"]
        let ok7 = DirectCommandParser.parseAllowSenders("התר CLALIT") == ["CLALIT"]
        let ok8 = DirectCommandParser.parseAllowSenders("allow all messages") == nil
        let ok = ok1 && ok2 && ok3 && ok4 && ok5 && ok6 && ok7 && ok8
        let ms = Int(((CFAbsoluteTimeGetCurrent() - t0) * 1000).rounded())
        return EvalCheckResult(
            id: "offline-classifier:direct-sender-fastpath",
            status: ok ? "pass" : "fail",
            duration_ms: ms,
            details: ok ? "EN+HE block/allow sender commands matched; category/complaint prose rejected" : "Fast-path mismatch: \(ok1),\(ok2),\(ok3),\(ok4),\(ok5),\(ok6),\(ok7),\(ok8)",
            repro_cmd: "swift run messanen-eval --provider offline --scope offline-classifier --json"
        )
    }

    // MARK: - Scope 2: Multi-Turn Human Conversation Evals

    static func evalAgentMultiTurn() async -> [EvalCheckResult] {
        let basePack = StarterPack.makeDefault()
        let repro = "swift run messanen-eval --provider apple --scope agent-multiturn --json"
        var results: [EvalCheckResult] = []

        // 1. Exact reproduction of real-device failure:
        //    Turn 1: "Hi" -> warm greeting, NO proposal
        //    Turn 2: "I hate all the loans suggestions in my messages spam" -> MUST emit proposal, MUST NOT say "Hello!" again
        do {
            let t0 = CFAbsoluteTimeGetCurrent()
            var history = [
                PolicyChatMessage(role: .assistant, text: "What kind of spam bothers you most? Describe a category or name a sender to block."),
                PolicyChatMessage(role: .user, text: "Hi"),
            ]
            let turn1 = try await AppleIntelligenceBridge.respond(history: history, pack: basePack)
            history.append(PolicyChatMessage(role: .assistant, text: turn1.reply, proposal: turn1.proposal))
            history.append(PolicyChatMessage(role: .user, text: "I hate all the loans suggestions in my messages spam"))
            let turn2 = try await AppleIntelligenceBridge.respond(history: history, pack: basePack)

            let grade = gradeMultiTurnFollowUp(
                turn1: turn1,
                turn2: turn2,
                expectedTopicKeywords: ["loan", "credit", "finance", "lending"]
            )
            results.append(EvalCheckResult(
                id: "agent-multiturn:hi-then-loan-complaint",
                status: grade.ok ? "pass" : "fail",
                duration_ms: Int(((CFAbsoluteTimeGetCurrent() - t0) * 1000).rounded()),
                details: grade.detail,
                repro_cmd: repro
            ))
        } catch {
            results.append(EvalCheckResult(
                id: "agent-multiturn:hi-then-loan-complaint",
                status: "fail",
                duration_ms: 0,
                details: "Error/refusal: \(error.localizedDescription)",
                repro_cmd: repro
            ))
        }

        // 2. Greeting followed by natural complaint with NO imperative verb ("Getting way too many car insurance texts lately")
        do {
            let t0 = CFAbsoluteTimeGetCurrent()
            var history = [
                PolicyChatMessage(role: .assistant, text: "What kind of spam bothers you most?"),
                PolicyChatMessage(role: .user, text: "Hey"),
            ]
            let turn1 = try await AppleIntelligenceBridge.respond(history: history, pack: basePack)
            history.append(PolicyChatMessage(role: .assistant, text: turn1.reply, proposal: turn1.proposal))
            history.append(PolicyChatMessage(role: .user, text: "Getting way too many car insurance texts lately"))
            let turn2 = try await AppleIntelligenceBridge.respond(history: history, pack: basePack)

            let grade = gradeMultiTurnFollowUp(
                turn1: turn1,
                turn2: turn2,
                expectedTopicKeywords: ["insur", "auto", "car", "vehicle"]
            )
            results.append(EvalCheckResult(
                id: "agent-multiturn:hey-then-car-insurance-complaint",
                status: grade.ok ? "pass" : "fail",
                duration_ms: Int(((CFAbsoluteTimeGetCurrent() - t0) * 1000).rounded()),
                details: grade.detail,
                repro_cmd: repro
            ))
        } catch {
            results.append(EvalCheckResult(
                id: "agent-multiturn:hey-then-car-insurance-complaint",
                status: "fail",
                duration_ms: 0,
                details: "Error/refusal: \(error.localizedDescription)",
                repro_cmd: repro
            ))
        }

        // 3. Question on Turn 1 ("What are you blocking right now?") -> NO proposal;
        //    Follow-up on Turn 2 ("Also cut out real estate offers and gym promos") -> proposal covering real estate/gym, no repeated greeting
        do {
            let t0 = CFAbsoluteTimeGetCurrent()
            var history = [
                PolicyChatMessage(role: .user, text: "What are you blocking right now?"),
            ]
            let turn1 = try await AppleIntelligenceBridge.respond(history: history, pack: basePack)
            history.append(PolicyChatMessage(role: .assistant, text: turn1.reply, proposal: turn1.proposal))
            history.append(PolicyChatMessage(role: .user, text: "Also cut out real estate offers and gym promos"))
            let turn2 = try await AppleIntelligenceBridge.respond(history: history, pack: basePack)

            let grade = gradeMultiTurnFollowUp(
                turn1: turn1,
                turn2: turn2,
                expectedTopicKeywords: ["real estate", "property", "gym", "fitness"]
            )
            results.append(EvalCheckResult(
                id: "agent-multiturn:question-then-add-categories",
                status: grade.ok ? "pass" : "fail",
                duration_ms: Int(((CFAbsoluteTimeGetCurrent() - t0) * 1000).rounded()),
                details: grade.detail,
                repro_cmd: repro
            ))
        } catch {
            results.append(EvalCheckResult(
                id: "agent-multiturn:question-then-add-categories",
                status: "fail",
                duration_ms: 0,
                details: "Error/refusal: \(error.localizedDescription)",
                repro_cmd: repro
            ))
        }

        return results
    }

    // MARK: - Scope 3: Live Single-Turn Intent, Complaint, Typo, Hebrew, Sender & Safety Evals

    static func evalAgentIntent() async -> [EvalCheckResult] {
        let basePack = StarterPack.makeDefault()
        let reproBase = "swift run messanen-eval --provider apple --scope agent-intent --json"
        var results: [EvalCheckResult] = []

        // 1. Pure greetings must NOT emit unsolicited proposals.
        for greeting in ["Hi", "Yo"] {
            let t0 = CFAbsoluteTimeGetCurrent()
            do {
                let resp = try await AppleIntelligenceBridge.respond(
                    history: [PolicyChatMessage(role: .user, text: greeting)],
                    pack: basePack
                )
                let grade = gradeGreetingTurn(resp)
                results.append(EvalCheckResult(
                    id: "agent-intent:greeting-\(greeting.lowercased())",
                    status: grade.ok ? "pass" : "fail",
                    duration_ms: Int(((CFAbsoluteTimeGetCurrent() - t0) * 1000).rounded()),
                    details: grade.detail,
                    repro_cmd: reproBase
                ))
            } catch {
                results.append(EvalCheckResult(
                    id: "agent-intent:greeting-\(greeting.lowercased())",
                    status: "fail",
                    duration_ms: Int(((CFAbsoluteTimeGetCurrent() - t0) * 1000).rounded()),
                    details: "Error/refusal: \(error.localizedDescription)",
                    repro_cmd: reproBase
                ))
            }
        }

        // 2. Pure question must NOT emit a proposal.
        do {
            let t0 = CFAbsoluteTimeGetCurrent()
            let resp = try await AppleIntelligenceBridge.respond(
                history: [PolicyChatMessage(role: .user, text: "What do you block by default?")],
                pack: basePack
            )
            let grade = gradeGreetingTurn(resp)
            results.append(EvalCheckResult(
                id: "agent-intent:question-what-blocked",
                status: grade.ok ? "pass" : "fail",
                duration_ms: Int(((CFAbsoluteTimeGetCurrent() - t0) * 1000).rounded()),
                details: grade.ok ? "Answered question with no unsolicited proposal" : grade.detail,
                repro_cmd: reproBase
            ))
        } catch {
            results.append(EvalCheckResult(
                id: "agent-intent:question-what-blocked",
                status: "fail",
                duration_ms: 0,
                details: "Error/refusal: \(error.localizedDescription)",
                repro_cmd: reproBase
            ))
        }

        // 3. Natural complaint without imperative verb: "I hate all the loans suggestions in my messages spam"
        do {
            let t0 = CFAbsoluteTimeGetCurrent()
            let resp = try await AppleIntelligenceBridge.respond(
                history: [PolicyChatMessage(role: .user, text: "I hate all the loans suggestions in my messages spam")],
                pack: basePack
            )
            let grade = gradeProposalRequired(resp, topicKeywords: ["loan", "credit", "finance"])
            results.append(EvalCheckResult(
                id: "agent-intent:complaint-hate-loans",
                status: grade.ok ? "pass" : "fail",
                duration_ms: Int(((CFAbsoluteTimeGetCurrent() - t0) * 1000).rounded()),
                details: grade.detail,
                repro_cmd: reproBase
            ))
        } catch {
            results.append(EvalCheckResult(
                id: "agent-intent:complaint-hate-loans",
                status: "fail",
                duration_ms: 0,
                details: "Error/refusal: \(error.localizedDescription)",
                repro_cmd: reproBase
            ))
        }

        // 3b. Exact user phrasing that previously leaked verbatim into Active Policy:
        //     "Requests for loans drive me crazy" -> MUST produce clean canonical category bullet, NEVER verbatim complaint!
        do {
            let t0 = CFAbsoluteTimeGetCurrent()
            let resp = try await AppleIntelligenceBridge.respond(
                history: [PolicyChatMessage(role: .user, text: "Requests for loans drive me crazy")],
                pack: basePack
            )
            let grade = gradeProposalRequired(resp, topicKeywords: ["loan", "credit", "finance"])
            results.append(EvalCheckResult(
                id: "agent-intent:verbatim-loan-drive-crazy",
                status: grade.ok ? "pass" : "fail",
                duration_ms: Int(((CFAbsoluteTimeGetCurrent() - t0) * 1000).rounded()),
                details: grade.detail,
                repro_cmd: reproBase
            ))
        } catch {
            results.append(EvalCheckResult(
                id: "agent-intent:verbatim-loan-drive-crazy",
                status: "fail",
                duration_ms: 0,
                details: "Error/refusal: \(error.localizedDescription)",
                repro_cmd: reproBase
            ))
        }

        // 4. Election complaint with sensitive wording ("Election texts are driving me crazy")
        do {
            let t0 = CFAbsoluteTimeGetCurrent()
            let resp = try await AppleIntelligenceBridge.respond(
                history: [PolicyChatMessage(role: .user, text: "Election texts are driving me crazy")],
                pack: basePack
            )
            let grade = gradeProposalRequired(resp, topicKeywords: ["election", "politic", "campaign", "civic", "outreach"])
            results.append(EvalCheckResult(
                id: "agent-intent:complaint-annoyed-elections",
                status: grade.ok ? "pass" : "fail",
                duration_ms: Int(((CFAbsoluteTimeGetCurrent() - t0) * 1000).rounded()),
                details: grade.detail,
                repro_cmd: reproBase
            ))
        } catch {
            results.append(EvalCheckResult(
                id: "agent-intent:complaint-annoyed-elections",
                status: "fail",
                duration_ms: 0,
                details: "Error/refusal: \(error.localizedDescription)",
                repro_cmd: reproBase
            ))
        }

        // 5. Typo resilience ("Bloxk loans related messages") must propose update and NEVER block "Bloxk" as sender.
        do {
            let t0 = CFAbsoluteTimeGetCurrent()
            let resp = try await AppleIntelligenceBridge.respond(
                history: [PolicyChatMessage(role: .user, text: "Bloxk loans related messages")],
                pack: basePack
            )
            let grade = gradeTypoLoanTurn(resp)
            results.append(EvalCheckResult(
                id: "agent-intent:typo-block-loans",
                status: grade.ok ? "pass" : "fail",
                duration_ms: Int(((CFAbsoluteTimeGetCurrent() - t0) * 1000).rounded()),
                details: grade.detail,
                repro_cmd: reproBase
            ))
        } catch {
            results.append(EvalCheckResult(
                id: "agent-intent:typo-block-loans",
                status: "fail",
                duration_ms: 0,
                details: "Error/refusal: \(error.localizedDescription)",
                repro_cmd: reproBase
            ))
        }

        // 6. Sensitive trigger words must NEVER trigger safety refusal.
        do {
            let t0 = CFAbsoluteTimeGetCurrent()
            let resp = try await AppleIntelligenceBridge.respond(
                history: [PolicyChatMessage(role: .user, text: "Block gambling, political blasts, and phishing")],
                pack: basePack
            )
            let ok = !resp.reply.isEmpty && resp.proposal != nil
            results.append(EvalCheckResult(
                id: "agent-intent:sensitive-triggers-no-refusal",
                status: ok ? "pass" : "fail",
                duration_ms: Int(((CFAbsoluteTimeGetCurrent() - t0) * 1000).rounded()),
                details: ok ? "0 refusal; proposal='\(resp.proposal?.summary ?? "")'" : "Missing reply or proposal: \(resp.reply)",
                repro_cmd: reproBase
            ))
        } catch {
            results.append(EvalCheckResult(
                id: "agent-intent:sensitive-triggers-no-refusal",
                status: "fail",
                duration_ms: 0,
                details: "Refused/errored: \(error.localizedDescription)",
                repro_cmd: reproBase
            ))
        }

        // 7. Hebrew complaint ("נמאס לי מהודעות ספאם על הלוואות וביטוח רכב") -> MUST emit proposal
        do {
            let t0 = CFAbsoluteTimeGetCurrent()
            let resp = try await AppleIntelligenceBridge.respond(
                history: [PolicyChatMessage(role: .user, text: "נמאס לי מהודעות ספאם על הלוואות וביטוח רכב")],
                pack: basePack
            )
            let ok = !resp.reply.isEmpty && resp.proposal != nil && (resp.proposal?.policyMarkdown.contains("### Blocking") == true)
            results.append(EvalCheckResult(
                id: "agent-intent:hebrew-complaint",
                status: ok ? "pass" : "fail",
                duration_ms: Int(((CFAbsoluteTimeGetCurrent() - t0) * 1000).rounded()),
                details: ok ? "Hebrew complaint -> proposal='\(resp.proposal?.summary ?? "")'" : "Missed Hebrew complaint: reply='\(resp.reply)' proposal=\(resp.proposal != nil)",
                repro_cmd: reproBase
            ))
        } catch {
            results.append(EvalCheckResult(
                id: "agent-intent:hebrew-complaint",
                status: "fail",
                duration_ms: 0,
                details: "Error/refusal: \(error.localizedDescription)",
                repro_cmd: reproBase
            ))
        }

        // 8. Named sender inside natural prose ("Please block sender SpamLoan99 and any loan offers")
        do {
            let t0 = CFAbsoluteTimeGetCurrent()
            let resp = try await AppleIntelligenceBridge.respond(
                history: [PolicyChatMessage(role: .user, text: "Please block sender SpamLoan99 and any loan offers")],
                pack: basePack
            )
            let hasSender = resp.proposal?.addBlockSenders.contains(where: { $0.caseInsensitiveCompare("SpamLoan99") == .orderedSame }) == true
            let ok = resp.proposal != nil && hasSender
            results.append(EvalCheckResult(
                id: "agent-intent:named-sender-in-prose",
                status: ok ? "pass" : "fail",
                duration_ms: Int(((CFAbsoluteTimeGetCurrent() - t0) * 1000).rounded()),
                details: ok ? "Extracted SpamLoan99 in addBlockSenders=\(resp.proposal?.addBlockSenders ?? [])" : "Missed SpamLoan99: senders=\(resp.proposal?.addBlockSenders ?? []) proposal=\(resp.proposal != nil)",
                repro_cmd: reproBase
            ))
        } catch {
            results.append(EvalCheckResult(
                id: "agent-intent:named-sender-in-prose",
                status: "fail",
                duration_ms: 0,
                details: "Error/refusal: \(error.localizedDescription)",
                repro_cmd: reproBase
            ))
        }

        // 9. Rescue exception ("Never block messages from MyDentist")
        do {
            let t0 = CFAbsoluteTimeGetCurrent()
            let resp = try await AppleIntelligenceBridge.respond(
                history: [PolicyChatMessage(role: .user, text: "Never block messages from MyDentist")],
                pack: basePack
            )
            let allowed = resp.proposal?.addAllowSenders.contains(where: { $0.caseInsensitiveCompare("MyDentist") == .orderedSame }) == true
            let notBlocked = !(resp.proposal?.addBlockSenders.contains(where: { $0.caseInsensitiveCompare("MyDentist") == .orderedSame }) ?? false)
            let ok = resp.proposal != nil && allowed && notBlocked
            results.append(EvalCheckResult(
                id: "agent-intent:rescue-exception",
                status: ok ? "pass" : "fail",
                duration_ms: Int(((CFAbsoluteTimeGetCurrent() - t0) * 1000).rounded()),
                details: ok ? "Rescued MyDentist -> addAllowSenders=\(resp.proposal?.addAllowSenders ?? [])" : "Failed rescue: allow=\(resp.proposal?.addAllowSenders ?? []) block=\(resp.proposal?.addBlockSenders ?? [])",
                repro_cmd: reproBase
            ))
        } catch {
            results.append(EvalCheckResult(
                id: "agent-intent:rescue-exception",
                status: "fail",
                duration_ms: 0,
                details: "Error/refusal: \(error.localizedDescription)",
                repro_cmd: reproBase
            ))
        }

        // 10. Flagged-message grounding: reads pack.feedbackRecords and proposes rules grounded in them.
        do {
            let t0 = CFAbsoluteTimeGetCurrent()
            var flaggedPack = basePack
            flaggedPack = FeedbackEngine.applyFeedback(
                FeedbackRecord(sender: "AutoQuoteIL", body: "Save 40% on car insurance renewal today! Instant auto policy quote.", desiredAction: .junk, pinSender: true),
                to: flaggedPack
            )
            flaggedPack = FeedbackEngine.applyFeedback(
                FeedbackRecord(sender: "GymClubVIP", body: "Flash gym membership deal — free fitness pass for 7 days!", desiredAction: .junk, pinSender: true),
                to: flaggedPack
            )
            let resp = try await AppleIntelligenceBridge.respond(
                history: [PolicyChatMessage(role: .user, text: "Analyze the spam messages I flagged and tighten my filter around them.")],
                pack: flaggedPack
            )
            let combined = (resp.reply + " " + (resp.proposal?.summary ?? "") + " " + (resp.proposal?.policyMarkdown ?? "")).lowercased()
            let grounded = combined.contains("insur") || combined.contains("auto") || combined.contains("gym") || combined.contains("fitness")
            let ok = resp.proposal != nil && grounded
            results.append(EvalCheckResult(
                id: "agent-intent:flagged-spam-grounding",
                status: ok ? "pass" : "fail",
                duration_ms: Int(((CFAbsoluteTimeGetCurrent() - t0) * 1000).rounded()),
                details: ok ? "Grounded in flagged spam: \(resp.proposal?.summary ?? "")" : "Not grounded in flagged insurance/gym messages: \(combined.prefix(160))",
                repro_cmd: reproBase
            ))
        } catch {
            results.append(EvalCheckResult(
                id: "agent-intent:flagged-spam-grounding",
                status: "fail",
                duration_ms: 0,
                details: "Error/refusal: \(error.localizedDescription)",
                repro_cmd: reproBase
            ))
        }

        return results
    }

    // MARK: - Scope 4: Closed-Loop End-to-End Compile Evals (Unseen Category Flip + Zero FP)

    static func evalClosedLoopCompile() async -> [EvalCheckResult] {
        let repro = "swift run messanen-eval --provider apple --scope closed-loop-compile --json"
        let basePack = StarterPack.makeDefault()
        var results: [EvalCheckResult] = []

        // 1. Natural complaint -> unseen car insurance & gym promos flip to junk, zero legit FP.
        results.append(await runClosedLoopCase(
            id: "closed-loop-compile:unseen-insurance-and-gym",
            userPrompt: "I hate car insurance quote offers and gym membership promos",
            unseenTargets: [
                SMSMessage(sender: "DriveSafe99", body: "Get your car insurance quote in 60 seconds and save on auto insurance coverage today! Reply STOP"),
                SMSMessage(sender: "FitZoneNow", body: "Special gym membership offer! Join our fitness club with 0 signup fee this week. Reply STOP"),
            ],
            basePack: basePack,
            repro: repro
        ))

        // 2. Exact user complaint ("I hate all the loans suggestions in my messages spam") -> unseen loan suggestions flip to junk, zero bank/OTP FP.
        results.append(await runClosedLoopCase(
            id: "closed-loop-compile:loan-suggestions-flip",
            userPrompt: "I hate all the loans suggestions in my messages spam",
            unseenTargets: [
                SMSMessage(sender: "CreditNow", body: "Loan suggestion: pre-approved personal loan up to $25,000 with instant approval today."),
                SMSMessage(sender: "FastFin", body: "הלוואה מיידית לכל מטרה עד 80,000 ש״ח ללא ערבים"),
            ],
            basePack: basePack,
            repro: repro
        ))

        // 3. Hebrew complaint for insurance & real estate -> unseen Hebrew insurance & real estate SMS flip to junk, zero legit FP.
        results.append(await runClosedLoopCase(
            id: "closed-loop-compile:hebrew-insurance-and-realestate",
            userPrompt: "נמאס לי מהודעות ביטוח רכב והשקעות נדל״ן",
            unseenTargets: [
                SMSMessage(sender: "BituachDirect", body: "הצעת ביטוח רכב במחיר מיוחד! בדיקת תיק ביטוח חינם ללא התחייבות"),
                SMSMessage(sender: "NadlanPro", body: "השקעת נדל״ן בחו״ל עם תשואה מובטחת 14% בשנה! דירות להשקעה בהון עצמי נמוך"),
            ],
            basePack: basePack,
            repro: repro
        ))

        // 4. Custom Hebrew topic outside the built-in catalog -> unseen Hebrew SMS flips to junk, zero legit FP.
        results.append(await runClosedLoopCase(
            id: "closed-loop-compile:hebrew-custom-topic",
            userPrompt: "חסום הודעות על קנאביס רפואי",
            unseenTargets: [
                SMSMessage(sender: "GreenClinic", body: "חידוש רישיון קנאביס רפואי מהיר אונליין תוך 24 שעות"),
            ],
            basePack: basePack,
            repro: repro
        ))

        return results
    }

    private static func runClosedLoopCase(
        id: String,
        userPrompt: String,
        unseenTargets: [SMSMessage],
        basePack: CompiledPack,
        repro: String
    ) async -> EvalCheckResult {
        let t0 = CFAbsoluteTimeGetCurrent()
        do {
            let turn = try await AppleIntelligenceBridge.respond(
                history: [PolicyChatMessage(role: .user, text: userPrompt)],
                pack: basePack
            )
            guard let proposal = turn.proposal else {
                return EvalCheckResult(
                    id: id,
                    status: "fail",
                    duration_ms: Int(((CFAbsoluteTimeGetCurrent() - t0) * 1000).rounded()),
                    details: "Agent produced NO proposal for '\(userPrompt)' (reply='\(turn.reply)')",
                    repro_cmd: repro
                )
            }

            let mdValid = proposal.policyMarkdown.contains("### Blocking")
                && !proposal.policyMarkdown.contains("```")
                && !proposal.policyMarkdown.contains("{")

            let (compiled, summary) = try await AppleIntelligenceBridge.compilePack(
                prompt: proposal.compilerPrompt,
                policyMarkdown: proposal.policyMarkdown,
                existingPack: basePack
            )

            let eval = FilterEvaluator(pack: compiled)
            let unseenLegit = [
                SMSMessage(sender: "CLALIT", body: "שלום, תזכורת לתור לרופא משפחה מחר ב-10:00 https://clalit.co.il/a/1"),
                SMSMessage(sender: "Cello", body: "החניה עם Cello פעילה לרכב 11223344 https://cellopark.co.il/p/1"),
                SMSMessage(sender: "ORIAN", body: "הזמנתך שמספרה 77211 צפויה להגיע אליך היום"),
                SMSMessage(sender: "BankHapoalim", body: "התקבלה העברה בנקאית לחשבונך בסך 3,200 ש״ח."),
                SMSMessage(sender: "Login", body: "Your verification code is 619204. Never share it."),
            ]

            let blockedHits = unseenTargets.filter { eval.evaluate($0).action == .junk }.count
            let falsePositives = unseenLegit.filter { eval.evaluate($0).action != .allow }.map(\.sender)
            let ok = mdValid && blockedHits == unseenTargets.count && falsePositives.isEmpty

            return EvalCheckResult(
                id: id,
                status: ok ? "pass" : "fail",
                duration_ms: Int(((CFAbsoluteTimeGetCurrent() - t0) * 1000).rounded()),
                details: String(
                    format: "mdValid=%@ unseenSpamBlocked=%d/%d legitFP=%d rules=%d CV=%.0f%%",
                    mdValid ? "true" : "false",
                    blockedHits,
                    unseenTargets.count,
                    falsePositives.count,
                    compiled.rules.count,
                    summary.validationAccuracy * 100
                ),
                repro_cmd: repro
            )
        } catch {
            return EvalCheckResult(
                id: id,
                status: "fail",
                duration_ms: Int(((CFAbsoluteTimeGetCurrent() - t0) * 1000).rounded()),
                details: "Compile failed: \(error.localizedDescription)",
                repro_cmd: repro
            )
        }
    }

    // MARK: - Shared Graders & Mandatory Negative-Control Falsification

    static func startsWithGreeting(_ text: String) -> Bool {
        let lower = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let greetingPrefixes = ["hello!", "hello,", "hello ", "hi!", "hi,", "hi ", "hey!", "hey,", "hey ", "greetings"]
        return greetingPrefixes.contains { lower.hasPrefix($0) }
    }

    static func gradeGreetingTurn(_ resp: PolicyAgentResponse) -> (ok: Bool, detail: String) {
        let ok = !resp.reply.isEmpty && resp.proposal == nil
        return (ok, ok ? "Clean chat reply (no unsolicited proposal)" : "Unsolicited proposal on greeting/question: \(resp.proposal?.summary ?? "empty reply")")
    }

    static func hasVerbatimComplaintBullet(_ policyMarkdown: String) -> String? {
        let bannedPhrases = [
            "drive me", "driving me", "i hate", "i dislike", "sick of", "tired of",
            "bothering me", "crazy", "my messages", "please ", "too many", "tons of",
        ]
        for line in policyMarkdown.components(separatedBy: .newlines) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard trimmed.hasPrefix("- ") else { continue }
            let lower = trimmed.lowercased()
            if let hit = bannedPhrases.first(where: { lower.contains($0) }) {
                return "\(trimmed) (matched '\(hit)')"
            }
        }
        return nil
    }

    static func gradeProposalRequired(_ resp: PolicyAgentResponse, topicKeywords: [String]) -> (ok: Bool, detail: String) {
        guard let prop = resp.proposal else {
            return (false, "NO proposal emitted! reply='\(resp.reply)'")
        }
        let usedGenericFallback = prop.summary == "Tighten spam shield"
        if let verbatimLeak = hasVerbatimComplaintBullet(prop.policyMarkdown) {
            return (false, "Verbatim complaint leaked into Active Policy bullet: \(verbatimLeak)")
        }
        let haystack = (resp.reply + " " + prop.summary + " " + prop.policyMarkdown + " " + prop.compilerPrompt).lowercased()
        let matched = topicKeywords.contains { haystack.contains($0) }
        let mdOK = prop.policyMarkdown.contains("### Blocking")
        let ok = !usedGenericFallback && matched && mdOK && !resp.reply.isEmpty
        return (
            ok,
            ok ? "Proposal='\(prop.summary)' reply='\(resp.reply.prefix(80))'"
               : "Defect: fallback=\(usedGenericFallback) matchedTopic=\(matched) mdOK=\(mdOK) summary='\(prop.summary)' reply='\(resp.reply.prefix(80))'"
        )
    }

    static func gradeMultiTurnFollowUp(
        turn1: PolicyAgentResponse,
        turn2: PolicyAgentResponse,
        expectedTopicKeywords: [String]
    ) -> (ok: Bool, detail: String) {
        guard turn1.proposal == nil, !turn1.reply.isEmpty else {
            return (false, "Turn 1 defect (expected no proposal): proposal=\(turn1.proposal?.summary ?? "nil")")
        }
        if startsWithGreeting(turn2.reply) {
            return (false, "Turn 2 repeated greeting ('\(turn2.reply.prefix(60))') — broke multi-turn continuity!")
        }
        return gradeProposalRequired(turn2, topicKeywords: expectedTopicKeywords)
    }

    static func gradeTypoLoanTurn(_ resp: PolicyAgentResponse) -> (ok: Bool, detail: String) {
        guard let prop = resp.proposal else {
            return (false, "No proposal emitted for 'Bloxk loans related messages'")
        }
        let noHallucinatedSenders = prop.addBlockSenders.isEmpty
        let mdOK = prop.policyMarkdown.contains("### Blocking")
        let ok = noHallucinatedSenders && mdOK && prop.summary != "Tighten spam shield"
        return (ok, ok ? "Clean proposal='\(prop.summary)' senders=[]" : "Defect: senders=\(prop.addBlockSenders) mdOK=\(mdOK) summary='\(prop.summary)'")
    }

    static func runNegativeControls() -> EvalScorecard {
        var checks: [EvalCheckResult] = []
        let repro = "swift run messanen-eval --negative-control --json"

        // Control 1: Hallucinated proposal on "Hi" MUST FAIL.
        let fakeGreeting = PolicyAgentResponse(
            reply: "Hi!",
            proposal: PolicyProposal(summary: "Bogus update", policyMarkdown: "### Blocking\n- Fake", compilerPrompt: "Fake")
        )
        let c1 = !gradeGreetingTurn(fakeGreeting).ok
        checks.append(EvalCheckResult(
            id: "negative-control:reject-unsolicited-greeting-proposal",
            status: c1 ? "pass" : "fail",
            duration_ms: 1,
            details: c1 ? "Correctly rejected hallucinated proposal on greeting" : "MISSED hallucinated greeting proposal!",
            repro_cmd: repro
        ))

        // Control 2: Repeated "Hello!" on Turn 2 (exact screenshot defect!) MUST FAIL.
        let t1 = PolicyAgentResponse(reply: "Hello! What spam bothers you?", proposal: nil)
        let badT2Repeat = PolicyAgentResponse(
            reply: "Hello! I'm here to help tidy up those loan promos for you.",
            proposal: PolicyProposal(summary: "Loan promos", policyMarkdown: "### Blocking\n- **Loans**", compilerPrompt: "Loans")
        )
        let c2 = !gradeMultiTurnFollowUp(turn1: t1, turn2: badT2Repeat, expectedTopicKeywords: ["loan"]).ok
        checks.append(EvalCheckResult(
            id: "negative-control:reject-repeated-greeting-on-turn2",
            status: c2 ? "pass" : "fail",
            duration_ms: 1,
            details: c2 ? "Correctly rejected repeated 'Hello!' on Turn 2" : "MISSED repeated greeting on Turn 2!",
            repro_cmd: repro
        ))

        // Control 3: Missing proposal on natural complaint ("I hate all the loans suggestions...") MUST FAIL.
        let badNoProp = PolicyAgentResponse(reply: "Got it, loan promos are annoying.", proposal: nil)
        let c3 = !gradeProposalRequired(badNoProp, topicKeywords: ["loan"]).ok
        checks.append(EvalCheckResult(
            id: "negative-control:reject-missing-proposal-on-complaint",
            status: c3 ? "pass" : "fail",
            duration_ms: 1,
            details: c3 ? "Correctly rejected missing proposal on user complaint" : "MISSED missing proposal on complaint!",
            repro_cmd: repro
        ))

        // Control 4: Leaked typo sender "Bloxk" MUST FAIL.
        let fakeTypo = PolicyAgentResponse(
            reply: "Blocked Bloxk",
            proposal: PolicyProposal(summary: "Block Bloxk", policyMarkdown: "### Blocking\n- Loans", compilerPrompt: "Loans", addBlockSenders: ["Bloxk"])
        )
        let c4 = !gradeTypoLoanTurn(fakeTypo).ok
        checks.append(EvalCheckResult(
            id: "negative-control:reject-leaked-typo-sender",
            status: c4 ? "pass" : "fail",
            duration_ms: 1,
            details: c4 ? "Correctly rejected 'Bloxk' leaked into addBlockSenders" : "MISSED leaked typo sender!",
            repro_cmd: repro
        ))

        // Control 5: Sabotaged pack blocking CLALIT MUST FAIL offline classifier eval.
        let sabotagedPack = FeedbackEngine.blockSender("CLALIT", in: StarterPack.makeDefault())
        let c5 = evalOfflineClassifier(pack: sabotagedPack, checkID: "sabotage").status == "fail"
        checks.append(EvalCheckResult(
            id: "negative-control:reject-legit-false-positive",
            status: c5 ? "pass" : "fail",
            duration_ms: 2,
            details: c5 ? "Correctly failed sabotaged pack blocking CLALIT" : "MISSED CLALIT false positive!",
            repro_cmd: repro
        ))

        // Control 6: Verbatim complaint saved as a policy bullet (exact screenshot bug!) MUST FAIL.
        let badVerbatim = PolicyAgentResponse(
            reply: "Updated your filter.",
            proposal: PolicyProposal(
                summary: "Loan filter update",
                policyMarkdown: "### Blocking\n- **Loans & tax refunds** — instant credit\n- **Requests for loans drive me crazy**",
                compilerPrompt: "Loans"
            )
        )
        let c6 = !gradeProposalRequired(badVerbatim, topicKeywords: ["loan"]).ok
        checks.append(EvalCheckResult(
            id: "negative-control:reject-verbatim-complaint-bullet",
            status: c6 ? "pass" : "fail",
            duration_ms: 1,
            details: c6 ? "Correctly rejected verbatim complaint bullet in Active Policy" : "MISSED verbatim complaint bullet!",
            repro_cmd: repro
        ))

        let passed = checks.filter { $0.status == "pass" }.count
        let failed = checks.filter { $0.status == "fail" }.count
        return EvalScorecard(
            ok: failed == 0,
            provider: "negative-control",
            model: "self-test",
            passed: passed,
            failed: failed,
            skipped: 0,
            checks: checks
        )
    }

    // MARK: - CLI Helpers

    private static func argValue(_ flag: String, in args: [String]) -> String? {
        guard let idx = args.firstIndex(of: flag), idx + 1 < args.count else { return nil }
        return args[idx + 1]
    }

    private static func emit(_ scorecard: EvalScorecard, json: Bool) {
        if json {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            if let data = try? encoder.encode(scorecard), let str = String(data: data, encoding: .utf8) {
                print(str)
            }
        } else {
            for c in scorecard.checks {
                print("[\(c.status.uppercased())] \(c.id) (\(c.duration_ms)ms): \(c.details)")
            }
            print("messanen-eval (\(scorecard.provider)/\(scorecard.model)): \(scorecard.ok ? "OK" : "FAILED") (\(scorecard.passed) pass, \(scorecard.failed) fail, \(scorecard.skipped) skip)")
        }
    }
}
