// Unit tests for MessanenCore: normalization, FNV-1a determinism, hard-negative/hard-positive
// accuracy, Strict Vault vs Standard gating, 1-tap feedback learning,
// DirectCommandParser, and PackBuilder regex safety.

import Foundation
import Testing
@testable import MessanenCore

@Suite("MessanenCore")
struct MessanenCoreTests {

    @Test("Normalizer strips obfuscation and folds leetspeak senders")
    func normalizerObfuscation() {
        let msg = SMSMessage(
            sender: "EhzreyMa4s",
            body: "ה\u{200B}ח\u{05B7}זרי מס עד 11,280 ש״ח! https://bit.ly/tax להסרה השב הסר"
        )
        let sig = TextNormalizer.extractSignals(for: msg)
        #expect(sig.senderKind == .alphanumeric)
        #expect(sig.deLeetedSender == "ehzreymaas")
        #expect(sig.hasURL)
        #expect(sig.hasShortenerURL)
        #expect(sig.hasUnsubscribeCue)
        #expect(sig.hasPromoCue)
        #expect(sig.hasHebrew)
        #expect(!sig.hasOTPCode)
    }

    @Test("OTP detector rescues 2FA codes and rejects promo coupon codes")
    func otpRescueVsCoupon() {
        let realHebrewOTP = SMSMessage(sender: "Max", body: "קוד אימות חד פעמי: 492817. אל תשתף.")
        let realEnglishOTP = SMSMessage(sender: "Service", body: "Your verification code is 842109.")
        let fakeCouponPromo = SMSMessage(sender: "Shop", body: "קוד קופון 4040 ל-30% הנחה להסרה השב הסר")

        #expect(TextNormalizer.extractSignals(for: realHebrewOTP).hasOTPCode)
        #expect(TextNormalizer.extractSignals(for: realEnglishOTP).hasOTPCode)
        #expect(!TextNormalizer.extractSignals(for: fakeCouponPromo).hasOTPCode)
    }

    @Test("FNV-1a feature hashing is deterministic across runs")
    func deterministicFNV1a() {
        let h1 = FeatureExtractor.fnv1a64("w:החזרי")
        let h2 = FeatureExtractor.fnv1a64("w:החזרי")
        #expect(h1 == h2)
        #expect(h1 != FeatureExtractor.fnv1a64("w:קבלה"))
    }

    @Test("Baseline starter pack separates Israeli/EN hard negatives from spam under 5 ms")
    func starterPackAccuracyAndSpeed() {
        let pack = StarterPack.makeDefault(gateMode: .standard)
        let eval = FilterEvaluator(pack: pack)

        let mustAllow: [SMSMessage] = [
            SMSMessage(sender: "Cello", body: "הכי כיף לחנות עם Cello ולדלג על עמדת התשלום. לאישור התשלום לרכב 11192204 לחצו https://cellopark.co.il/p/fbbVMA"),
            SMSMessage(sender: "CLALIT", body: "שלום, בוטל לך התור לעור ביום ג, 15/12/26 בשעה 08:10. לזימון תור חדש כנסו ל: https://clalit.co.il/t/1"),
            SMSMessage(sender: "ORIAN", body: "לקוח יקר, הזמנתך שמספרה 559427795-0 מחברת iHerb צפויה להגיע אליך היום."),
            SMSMessage(sender: "Shufersal", body: "היי, הקבלה שלך מוכנה. ניתן לצפות בה בקישור המצורף: https://shufersal.co.il/r/99"),
            SMSMessage(sender: "NewService", body: "Your login verification code is 591024."),
        ]

        let mustJunk: [SMSMessage] = [
            SMSMessage(sender: "MoadonHot", body: "ג'ק קובה ב-14% הנחה (כולל כפל מבצעים)!"),
            SMSMessage(sender: "EhzreyMa4s", body: "החזרי מס ממוצע החזרים בסך 11,280 ש״ח"),
            SMSMessage(sender: "1785496", body: "הלוואת סוף שנה בריבית בנקאית! הכסף בחשבון תוך יום עסקים!"),
            SMSMessage(sender: "EMET", body: "הדמוקרטיה בסכנה. הנתונים מהקלפיות מעידים שקמפיין המפלגה זקוק לך!"),
            SMSMessage(sender: "ALCOHOME", body: "איזה חפירות הבלאק פריידי הזה אה? 25% הנחה!"),
            SMSMessage(sender: "+972546485701", body: "🚨 שימו לב: חסרים לגוש השינוי מתנדבים לספירת קולות בקלפיות."),
            SMSMessage(sender: "+972530000000", body: "לעם ישראל מגיע לדעת את האמת על קבינט המלחמה. לתמיכה השב 1\nלהסרה השיבו 'הסר'"),
        ]

        for msg in mustAllow {
            let d = eval.evaluate(msg)
            #expect(d.action == .allow, "Expected allow for \(msg.sender), got \(d.action) (\(d.reason))")
            #expect(d.latencyMs < 5.0)
        }
        for msg in mustJunk {
            let d = eval.evaluate(msg)
            #expect(d.action == .junk, "Expected junk for \(msg.sender), got \(d.action) (\(d.reason))")
            #expect(d.latencyMs < 5.0)
        }
    }

    @Test("1-tap feedback immediately flips a false positive or false negative locally")
    func instantFeedbackLearning() {
        let initial = StarterPack.makeDefault(gateMode: .standard)

        let newClinic = SMSMessage(sender: "DentSmile", body: "הזדמנות אחרונה לאשר את הגעתך מחר 09:00 https://bit.ly/dent1")
        let fbAllow = FeedbackRecord(sender: newClinic.sender, body: newClinic.body, desiredAction: .allow, pinSender: true)
        let afterAllow = FeedbackEngine.applyFeedback(fbAllow, to: initial)
        let dAllow = FilterEvaluator(pack: afterAllow).evaluate(newClinic)
        #expect(dAllow.action == .allow)

        let subtleSpam = SMSMessage(sender: "AlertInfo", body: "הצעה מיוחדת להשקעת נדלן בחול תשואה מובטחת 18 אחוז לשנה")
        let fbJunk = FeedbackRecord(sender: subtleSpam.sender, body: subtleSpam.body, desiredAction: .junk, pinSender: false)
        let afterJunk = FeedbackEngine.applyFeedback(fbJunk, to: afterAllow)
        let dJunk = FilterEvaluator(pack: afterJunk).evaluate(
            SMSMessage(sender: "OtherSender99", body: "הצעה מיוחדת להשקעת נדלן בחול תשואה מובטחת 18 אחוז")
        )
        #expect(dJunk.action == .junk)

        let afterRemove = FeedbackEngine.removeFeedback(id: fbAllow.id, from: afterJunk)
        #expect(!afterRemove.userAllowedSenders.contains("DentSmile"))
    }

    @Test("Strict Vault mode gates ambiguous unknown SMS to Spam while still rescuing OTPs")
    func strictVaultBehavior() {
        let pack = StarterPack.makeDefault(gateMode: .strictVault)
        let eval = FilterEvaluator(pack: pack)

        let ambiguous = SMSMessage(sender: "+972529998877", body: "שלום, רציתי לבדוק אם זה עדיין רלוונטי")
        let otp = SMSMessage(sender: "RandApp", body: "קוד אימות 119283")

        #expect(eval.evaluate(ambiguous).action == .junk)
        #expect(eval.evaluate(otp).action == .allow)
    }

    @Test("PackBuilder filters malformed regexes safely and anchors baseline examples")
    func packBuilderRegexSafety() {
        let pack = PackBuilder.build(
            rules: [
                PackBuilder.RuleInput(label: "Valid loan", pattern: "הלוואה מיידית", action: .junk),
                PackBuilder.RuleInput(label: "Broken regex", pattern: "[unclosed(", action: .junk),
            ],
            examples: [
                LabeledExample(sender: "SpamCo", body: "הלוואה מיידית ללא ערבים", action: .junk),
            ],
            allowSenders: ["CLALIT", "Cello"],
            blockSenders: ["SpamCo"],
            prompt: "Test prompt",
            policyMarkdown: "### Blocking\n- **Loan promos**",
            modelID: "apple-intelligence",
            existingPack: StarterPack.makeDefault()
        )
        #expect(pack.rules.count == 1)
        #expect(pack.rules[0].label == "Valid loan")
        #expect(pack.compiledAllowSenders.contains("Cello"))
        #expect(pack.compiledBlockSenders.contains("SpamCo"))
        #expect(pack.classifier.weights.count == HashedLinearModel.defaultDimension)
    }

    @Test("Clipboard parser extracts sender and body cleanly")
    func clipboardParser() {
        let parsed = SharedPackStore.parseClipboardSMS("Maybe Spam: Cello\nהכי כיף לחנות עם Cello")
        #expect(parsed?.sender == "Cello")
        #expect(parsed?.body == "הכי כיף לחנות עם Cello")
    }

    @Test("Direct sender blocking silences future SMS with zero message body")
    func directSenderBlocking() {
        let initial = StarterPack.makeDefault(gateMode: .standard)
        let blocked = FeedbackEngine.blockSender("EhzreyMa4s", in: initial)
        let eval = FilterEvaluator(pack: blocked)

        let benignBody = SMSMessage(sender: "ehzreyma4s", body: "Hi, quick update")
        #expect(eval.evaluate(benignBody).action == .junk)

        let unblocked = FeedbackEngine.unblockSender("EhzreyMa4s", in: blocked)
        #expect(unblocked.userBlockedSenders.isEmpty)
    }

    @Test("DirectCommandParser matches EN+HE sender blocks and rejects category prose")
    func directCommandParsing() {
        #expect(DirectCommandParser.parseBlockSenders("block MoadonHot") == ["MoadonHot"])
        #expect(DirectCommandParser.parseBlockSenders("חסום +972546485701, EhzreyMa4s") == ["+972546485701", "EhzreyMa4s"])
        #expect(DirectCommandParser.parseBlockSenders("block political spam") == nil)
        #expect(DirectCommandParser.parseBlockSenders("stop all loan offers please") == nil)
        #expect(DirectCommandParser.parseBlockSenders("Bloxk loans related messages") == nil)
    }

    @Test("PackBuilder.removePolicyLine deletes Markdown bullet and prunes matching blocking rule")
    func manualPolicyLineRemoval() {
        var pack = StarterPack.makeDefault()
        // Line 1 is "- **Politics & elections** — campaigns, voter blasts, petitions"
        let lines = pack.effectivePolicyMarkdown.components(separatedBy: .newlines)
        let politicsIdx = lines.firstIndex(where: { $0.contains("Politics & elections") })!
        #expect(pack.rules.contains(where: { $0.label == "Politics" }))

        pack = PackBuilder.removePolicyLine(at: politicsIdx, from: pack)
        #expect(!pack.effectivePolicyMarkdown.contains("Politics & elections"))
        #expect(!pack.rules.contains(where: { $0.label == "Politics" }))
        // Built-in allow rules (clinics/parking/delivery/receipt) must stay untouched.
        #expect(pack.rules.contains(where: { $0.action == .allow }))
    }

    @Test("FilterDecision.privacySafeLogSummary redacts all sender, phone, and body PII")
    func privacySafeLogSummaryNeverLeaksPII() {
        let secretPhone = "+972501234567"
        let secretBody = "Private token XYZ987 account 445566"

        var pack = StarterPack.makeDefault()
        pack = FeedbackEngine.blockSender(secretPhone, in: pack)
        let blockedDecision = FilterEvaluator(pack: pack).evaluate(
            SMSMessage(sender: secretPhone, body: secretBody)
        )
        #expect(blockedDecision.reasonCategory == .userBlockedSender)
        let blockedSummary = blockedDecision.privacySafeLogSummary
        #expect(blockedSummary.contains("action=junk"))
        #expect(blockedSummary.contains("category=user_blocked_sender"))
        #expect(!blockedSummary.contains(secretPhone))
        #expect(!blockedSummary.contains("972501234567"))
        #expect(!blockedSummary.contains("XYZ987"))
        #expect(!blockedSummary.contains("Private"))

        pack = FeedbackEngine.allowSender(secretPhone, in: pack)
        let allowedDecision = FilterEvaluator(pack: pack).evaluate(
            SMSMessage(sender: secretPhone, body: secretBody)
        )
        #expect(allowedDecision.reasonCategory == .userAllowedSender)
        let allowedSummary = allowedDecision.privacySafeLogSummary
        #expect(allowedSummary.contains("action=allow"))
        #expect(allowedSummary.contains("category=user_allowed_sender"))
        #expect(!allowedSummary.contains(secretPhone))
        #expect(!allowedSummary.contains("XYZ987"))

        // Safe rule IDs appear; numeric/phone-like or symbol-laden rule IDs are redacted to "-".
        let safeRuleDecision = FilterDecision(
            action: .junk,
            subAction: .promotionalOffers,
            spamProbability: 0.93,
            reason: "Rule: Loans",
            reasonCategory: .ruleJunk,
            matchedRuleID: "junk-loans",
            latencyMs: 0.42
        )
        #expect(safeRuleDecision.privacySafeLogSummary.contains("rule=junk-loans"))

        let phoneRuleDecision = FilterDecision(
            action: .junk,
            spamProbability: 0.93,
            reason: "Rule: Bad",
            reasonCategory: .ruleJunk,
            matchedRuleID: "972501234567",
            latencyMs: 0.1
        )
        #expect(phoneRuleDecision.privacySafeLogSummary.contains("rule=-"))
        #expect(!phoneRuleDecision.privacySafeLogSummary.contains("972501234567"))
    }

    @Test("SharedPackStore storageStatus and loadReadOnlyWithSource track missing, saved, and corrupt packs")
    func sharedPackStoreDiagnosticsRoundTrip() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("messanen-pack-test-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        // 1. Missing pack -> starterDefault + not shared.
        let missingStatus = SharedPackStore.storageStatus(location: .appGroup, directory: tempDir)
        #expect(missingStatus.location == .appGroup)
        #expect(!missingStatus.fileExists)
        #expect(!missingStatus.isSharedWithExtension)
        #expect(missingStatus.byteCount == 0)
        #expect(missingStatus.modifiedAt == nil)

        let missingLoad = SharedPackStore.loadReadOnlyWithSource(location: .appGroup, directory: tempDir)
        #expect(missingLoad.source == .starterDefault)

        // 2. Save pack -> file exists, byteCount > 0, modifiedAt set, loads with exact source.
        let customPack = FeedbackEngine.blockSender("TestSpammer", in: StarterPack.makeDefault())
        try SharedPackStore.save(customPack, toDirectory: tempDir)

        let appGroupStatus = SharedPackStore.storageStatus(location: .appGroup, directory: tempDir)
        #expect(appGroupStatus.fileExists)
        #expect(appGroupStatus.isSharedWithExtension)
        #expect(appGroupStatus.byteCount > 1024)
        #expect(appGroupStatus.modifiedAt != nil)

        let loadedAppGroup = SharedPackStore.loadReadOnlyWithSource(location: .appGroup, directory: tempDir)
        #expect(loadedAppGroup.source == .appGroupFile)
        #expect(loadedAppGroup.pack.userBlockedSenders == ["TestSpammer"])

        // 3. Same file in localFallback is explicitly NOT shared with the extension.
        let fallbackStatus = SharedPackStore.storageStatus(location: .localFallback, directory: tempDir)
        #expect(fallbackStatus.fileExists)
        #expect(!fallbackStatus.isSharedWithExtension)
        let loadedFallback = SharedPackStore.loadReadOnlyWithSource(location: .localFallback, directory: tempDir)
        #expect(loadedFallback.source == .localFallbackFile)

        // 4. Corrupt JSON fails open to starterDefault.
        try Data("not-valid-json".utf8).write(to: tempDir.appendingPathComponent(SharedPackStore.packFilename))
        let corruptLoad = SharedPackStore.loadReadOnlyWithSource(location: .appGroup, directory: tempDir)
        #expect(corruptLoad.source == .starterDefault)
    }

    @Test("Hebrew spaced-letter evasion and proclitic prefixes normalize cleanly")
    func hebrewSpacedEvasionAndProclitics() {
        #expect(TextNormalizer.collapseSpacedLetters("ה ל ו ו א ה מיידית") == "הלוואה מיידית")
        #expect(TextNormalizer.collapseSpacedLetters("תור ביום ג 15") == "תור ביום ג 15")
        #expect(TextNormalizer.stripHebrewProclitic("בהלוואה") == "לוואה")
        #expect(TextNormalizer.stripHebrewProclitic("להלוואה") == "לוואה")
        #expect(TextNormalizer.stripHebrewProclitic("והלוואה") == "לוואה")
        #expect(TextNormalizer.stripHebrewProclitic("הלוואה") == "לוואה")

        let spacedLoan = SMSMessage(sender: "LoanSpaced", body: "ה ל ו ו א ה מיידית לכל מטרה עד 50,000 ש״ח")
        let decision = FilterEvaluator(pack: StarterPack.makeDefault()).evaluate(spacedLoan)
        #expect(decision.action == .junk)
    }

    @Test("All BilingualTopicCatalog regexes compile cleanly and starter rules never set invalid subActions")
    func bilingualTopicCatalogValidityAndSubActionSafety() {
        #expect(BilingualTopicCatalog.allTopics.count >= 10)
        for topic in BilingualTopicCatalog.allTopics {
            let regex = try? NSRegularExpression(pattern: topic.regexPattern, options: [.caseInsensitive])
            #expect(regex != nil, "Invalid regex in topic \(topic.id)")
        }
        for rule in StarterPack.baselineRules() {
            #expect(rule.subAction == .none, "Rule \(rule.id) should use subAction .none for allow/junk routing")
        }
    }

    @Test("Custom Hebrew topic extraction builds safe regex and blocks unseen Hebrew spam without false positives")
    func customHebrewTopicExtraction() {
        let extracted = BilingualTopicCatalog.extractCustomHebrewRule(from: "נמאס לי מהודעות על קנאביס רפואי")
        #expect(extracted != nil)
        guard let extracted else { return }

        let compiled = PackBuilder.build(
            rules: StarterPack.baselineRules().map {
                PackBuilder.RuleInput(label: $0.label, pattern: $0.pattern, action: $0.action, matchSenderOnly: $0.matchSenderOnly)
            } + [extracted.rule],
            examples: [extracted.example],
            prompt: "קנאביס רפואי",
            modelID: "bilingual-offline",
            existingPack: StarterPack.makeDefault()
        )
        let eval = FilterEvaluator(pack: compiled)
        let unseenSpam = SMSMessage(sender: "GreenIL", body: "מבצע לחידוש רישיון קנאביס רפואי תוך 24 שעות!")
        let legitClinic = SMSMessage(sender: "CLALIT", body: "תזכורת לתור לרופא משפחה מחר ב-10:00")
        let legitMedicalWord = SMSMessage(sender: "LabIL", body: "האישור הרפואי שלך מוכן לצפייה באזור האישי")
        #expect(eval.evaluate(unseenSpam).action == .junk)
        #expect(eval.evaluate(legitClinic).action == .allow)
        #expect(eval.evaluate(legitMedicalWord).action == .allow)

        // Protected transactional words alone must never become custom spam rules.
        let unsafeOTP = BilingualTopicCatalog.extractCustomHebrewRule(from: "חסום קוד אימות בנק")
        #expect(unsafeOTP == nil)
    }

    @Test("DirectCommandParser.parseAllowSenders handles EN+HE rescue commands and rejects prose")
    func directAllowSenderParsing() {
        #expect(DirectCommandParser.parseAllowSenders("allow Cello") == ["Cello"])
        #expect(DirectCommandParser.parseAllowSenders("rescue MyDentist, +972501112233") == ["MyDentist", "+972501112233"])
        #expect(DirectCommandParser.parseAllowSenders("התר CLALIT") == ["CLALIT"])
        #expect(DirectCommandParser.parseAllowSenders("אל תחסום Maccabi") == ["Maccabi"])
        #expect(DirectCommandParser.parseAllowSenders("allow all messages from clinic") == nil)
        #expect(DirectCommandParser.parseAllowSenders("allow spam") == nil)
    }

    @Test("PackBuilder.preservedCustomRules retains prior custom rules across subsequent compiles")
    func preservedCustomRulesAcrossCompiles() {
        let base = StarterPack.makeDefault()
        let customRule = PackBuilder.RuleInput(label: "Hebrew: קנאביס רפואי", pattern: "(?:קנאביס)", action: .junk)
        let firstCompile = PackBuilder.build(
            rules: StarterPack.baselineRules().map {
                PackBuilder.RuleInput(label: $0.label, pattern: $0.pattern, action: $0.action, matchSenderOnly: $0.matchSenderOnly)
            } + [customRule],
            examples: [],
            prompt: "קנאביס",
            modelID: "bilingual-offline",
            existingPack: base
        )
        let preserved = PackBuilder.preservedCustomRules(from: firstCompile)
        #expect(preserved.contains(where: { $0.label == "Hebrew: קנאביס רפואי" }))
    }
}
