// Bilingual (English + Hebrew) spam category catalog & safe custom-Hebrew phrase extractor.
// Shared between StarterPack, PolicyCompiler, and MessanenAI so Hebrew & English rule tuning
// always compile deterministic EN+HE regexes and synthetic classifier examples 100% offline.

import Foundation

public struct BilingualTopicSpec: Sendable, Equatable, Identifiable {
    public let id: String
    public let label: String
    public let englishBullet: String
    public let hebrewBullet: String
    public let matchKeywords: [String]
    public let regexPattern: String
    public let syntheticExamples: [LabeledExample]
    public let includedInStarterDefault: Bool

    public init(
        id: String,
        label: String,
        englishBullet: String,
        hebrewBullet: String,
        matchKeywords: [String],
        regexPattern: String,
        syntheticExamples: [LabeledExample],
        includedInStarterDefault: Bool
    ) {
        self.id = id
        self.label = label
        self.englishBullet = englishBullet
        self.hebrewBullet = hebrewBullet
        self.matchKeywords = matchKeywords
        self.regexPattern = regexPattern
        self.syntheticExamples = syntheticExamples
        self.includedInStarterDefault = includedInStarterDefault
    }
}

public enum BilingualTopicCatalog {
    public static let allTopics: [BilingualTopicSpec] = [
        BilingualTopicSpec(
            id: "junk-loans",
            label: "Loans",
            englishBullet: "Loans & credit offers — instant loans, debt consolidation, pre-approved credit",
            hebrewBullet: "Loans & credit promos — הלוואות מיידיות, איחוד הלוואות והצעות אשראי",
            matchKeywords: [
                "loan", "loans", "credit", "borrow", "lending", "mortgage", "debt",
                "הלווא", "אשראי", "מימון", "חובות", "משכנת",
            ],
            regexPattern: #"(?:הלווא[הת]\s+(?:סוף שנה|מיידית|לכל מטרה|בריבית|באישור|מהירה)|איחוד הלוואות|אישור עקרוני להלווא|הכסף בחשבון תוך|ללא ערבים|מחיקת חובות|loan suggestion|personal loan|pre[- ]?approved (?:personal )?loan|instant (?:loan|credit|approval)|credit line offer)"#,
            syntheticExamples: [
                LabeledExample(sender: "1785496", body: "הלוואת סוף שנה בריבית בנקאית! הכסף בחשבון תוך יום עסקים! ללא ערבים עד 100,000 ש״ח", action: .junk, weight: 1.5),
                LabeledExample(sender: "CreditIL", body: "איחוד הלוואות לכל מטרה באישור עקרוני מיידי עד 120,000 ש״ח ללא ערבים", action: .junk, weight: 1.5),
                LabeledExample(sender: "QuickLoan", body: "Loan suggestion: pre-approved personal loan up to $20,000 with instant approval today.", action: .junk, weight: 1.5),
            ],
            includedInStarterDefault: true
        ),
        BilingualTopicSpec(
            id: "junk-tax-refund",
            label: "Tax refunds",
            englishBullet: "Tax refunds — tax-refund eligibility checks & rebate blasts",
            hebrewBullet: "Tax refund promos — החזרי מס ובדיקות זכאות",
            matchKeywords: [
                "tax refund", "tax back", "rebate",
                "החזר מס", "החזרי מס", "מס הכנסה", "החזר",
            ],
            regexPattern: #"(?:החזר[י]?\s*מס|בדיקת זכאות להחזר|ehzreym|tax refund (?:eligible|check|claim)|מגיע לך החזר)"#,
            syntheticExamples: [
                LabeledExample(sender: "EhzreyMa4s", body: "החזרי מס ממוצע החזרים בסך 11,280 ש״ח! בדיקת זכאות חינם תוך דקה https://bit.ly/tax4u", action: .junk, weight: 1.5),
                LabeledExample(sender: "TaxBack1L", body: "שכיר? מגיע לך החזר מס של אלפי שקלים ממס הכנסה! בדוק זכאות עכשיו ללא עלות", action: .junk, weight: 1.5),
            ],
            includedInStarterDefault: true
        ),
        BilingualTopicSpec(
            id: "junk-political",
            label: "Politics",
            englishBullet: "Politics & elections — campaigns, voter blasts, petitions",
            hebrewBullet: "Politics & elections — קמפיינים, הודעות בחירות ועצומות",
            matchKeywords: [
                "politic", "election", "vote", "voter", "campaign", "petition", "public outreach", "civic campaign",
                "פוליטיק", "בחירות", "מפלג", "קלפי", "עצומ", "הצבע",
            ],
            regexPattern: #"(?:לספירת קולות בקלפיות|גוש השינוי|מפלגה|לבוא להצביע|לצאת להצביע|קלפיות|זאת אזעקת אמת|לתמיכה\s+(?:השב|השיבו|שלח)|קבינט המלחמה|חתמו על העצומה|campaign donate|vote for|polls close tonight)"#,
            syntheticExamples: [
                LabeledExample(sender: "EMET", body: "הדמוקרטיה בסכנה. הנתונים מהקלפיות מעידים שקמפיין המפלגה הגדול זקוק לך עכשיו!", action: .junk, weight: 1.5),
                LabeledExample(sender: "Vote2026", body: "URGENT: Polls close tonight! Chip in $25 to protect our campaign before midnight. Reply STOP to end.", action: .junk, weight: 1.5),
            ],
            includedInStarterDefault: true
        ),
        BilingualTopicSpec(
            id: "junk-bulk-optout",
            label: "Bulk opt-out",
            englishBullet: "Bulk SMS blasts — automated unsubscribe & opt-out footers",
            hebrewBullet: "Bulk opt-out blasts — הודעות תפוצה עם הסרה מרשימת תפוצה",
            matchKeywords: [
                "opt-out", "opt out", "unsubscribe", "bulk sms", "marketing blast",
                "להסרה", "תפוצה", "פרסומ",
            ],
            regexPattern: #"(?:להסרה\s*(?:השב|השיבו|שלח|שלחו|לחץ|לחצו|הקש|הקישו|מרשימת|:)|הסר מרשימת|reply\s+stop\b|text\s+stop\b|stop\s+to\s+(?:end|opt[- ]?out))"#,
            syntheticExamples: [
                LabeledExample(sender: "MoadonHot", body: "הטבה בלעדית לחברי מועדון! למימוש לחצו https://bit.ly/hotdeal להסרה השב הסר", action: .junk, weight: 1.5),
            ],
            includedInStarterDefault: true
        ),
        BilingualTopicSpec(
            id: "junk-promo-discount",
            label: "Retail promos",
            englishBullet: "Retail & club promos — store sales, coupons & discount blasts",
            hebrewBullet: "Retail & club promos — מבצעים, קופונים, הנחות ומועדוני לקוחות",
            matchKeywords: [
                "retail", "sale", "sales", "discount", "coupon", "promo", "club", "black friday", "shop",
                "מבצע", "הנחה", "קופון", "מועדון", "סייל", "בלאק פריידי",
            ],
            regexPattern: #"(?:\d+%\s*הנחה|כפל מבצעים|בלאק פריידי|קופון הנחה|סייל מטורף|מבצע סוף שבוע|לחברי מועדון|\d+%\s*off\b.*(?:shop|sale|stop|weekend|code)|flash sale)"#,
            syntheticExamples: [
                LabeledExample(sender: "ALCOHOME", body: "איזה חפירות הבלאק פריידי הזה אה? 25% הנחה על כל האתר עם קוד קופון!", action: .junk, weight: 1.5),
                LabeledExample(sender: "SaleNow", body: "FLASH SALE! 50% OFF everything this weekend only! Use code SAVE50 at checkout. Text STOP to opt out.", action: .junk, weight: 1.5),
            ],
            includedInStarterDefault: true
        ),
        BilingualTopicSpec(
            id: "junk-phishing",
            label: "Phishing links",
            englishBullet: "Phishing links — fake customs fees, blocked accounts & suspicious shorteners",
            hebrewBullet: "Phishing links — הודעות פישינג, תשלום מכס מזויף וחשבונות חסומים",
            matchKeywords: [
                "phish", "customs", "scam", "shortener", "unsolicited commercial",
                "פישינג", "מכס", "הונא", "עוקץ", "קישור חשוד",
            ],
            regexPattern: #"(?:חבילתך נעצרה במכס|שחרור ממכס|עקב כתובת חסרה|חשבונך נחסם זמנית|לעדכון פרטי האשראי|customs fee|parcel held at customs|pay \$\d+(?:\.\d+)? to release|account suspended verify)"#,
            syntheticExamples: [
                LabeledExample(sender: "PostFee", body: "חבילתך נעצרה במכס עקב כתובת חסרה. לשחרור מיידי שלם 7.90 ש״ח בקישור https://israelpost-pay.xyz/fee", action: .junk, weight: 1.6),
                LabeledExample(sender: "CustomsPay", body: "Your parcel is held at customs due to incomplete address. Pay $3.50 customs fee to release: https://track-fee.xyz/p", action: .junk, weight: 1.6),
            ],
            includedInStarterDefault: true
        ),
        BilingualTopicSpec(
            id: "junk-gambling",
            label: "Gambling",
            englishBullet: "Gambling & lottery — casino bonuses, free spins & betting offers",
            hebrewBullet: "Gambling & lottery — הימורים, קזינו, לוטו ובונוס הפקדה",
            matchKeywords: [
                "gambl", "casino", "bet", "betting", "spin", "lottery", "promotional entertainment",
                "קזינו", "הימור", "לוטו", "הגרל", "ספינ",
            ],
            regexPattern: #"(?:בונוס הפקדה|קזינו|הימורי ספורט|הגרלת הלוטו|מנוי לוטו|free spins|casino bonus|deposit bonus|sports betting)"#,
            syntheticExamples: [
                LabeledExample(sender: "Bet777", body: "בונוס הפקדה 200% לקזינו והימורי ספורט! כניסה מיידית https://vip-bet.click/go", action: .junk, weight: 1.5),
                LabeledExample(sender: "MegaWin", body: "CONGRATS! You won 500 FREE SPINS + $1000 casino bonus! Claim now: https://win-bonus.top/claim", action: .junk, weight: 1.5),
            ],
            includedInStarterDefault: true
        ),
        BilingualTopicSpec(
            id: "junk-crypto",
            label: "Crypto",
            englishBullet: "Crypto & trading — signal groups, forex & token promos",
            hebrewBullet: "Crypto & trading — הצעות קריפטו, ביטקוין, פורקס וקבוצות סיגנלים",
            matchKeywords: [
                "crypto", "bitcoin", "forex", "trading", "signal group", "digital asset",
                "קריפטו", "ביטקוין", "פורקס", "סיגנל", "מטבעות דיגיטלי",
            ],
            regexPattern: #"(?:קבוצת סיגנלים|השקעה בקריפטו|מסחר בפורקס|תשואה בביטקוין|crypto signal|exclusive signal group|forex trading signals|guaranteed crypto return)"#,
            syntheticExamples: [
                LabeledExample(sender: "CryptoVIP", body: "Exclusive signal group: +340% crypto signal return this week! Join our Telegram free https://t.ly/cryptovip", action: .junk, weight: 1.5),
                LabeledExample(sender: "CoinIL", body: "הצטרפו לקבוצת סיגנלים לקריפטו וביטקוין עם רווח יומי מובטח https://did.li/coin9", action: .junk, weight: 1.5),
            ],
            includedInStarterDefault: true
        ),
        // --- Opt-in tunable bilingual categories (activated when tuned in EN or HE) ---
        BilingualTopicSpec(
            id: "junk-insurance",
            label: "Insurance promos",
            englishBullet: "Insurance promos — car, home, health & mortgage quote offers",
            hebrewBullet: "Insurance promos — הצעות ביטוח רכב, בריאות, דירה ומשכנתא",
            matchKeywords: [
                "insur", "auto coverage", "policy quote", "car insurance",
                "ביטוח", "פוליס",
            ],
            regexPattern: #"(?:ביטוח\s*(?:רכב|בריאות|דירה|משכנתא|חיים|חובה|מקיף)|הצעת ביטוח|חוסכים.*ביטוח|הוזלת ביטוח|בדיקת תיק ביטוח|car insurance quote|auto insurance (?:quote|coverage|renewal)|lower your insurance)"#,
            syntheticExamples: [
                LabeledExample(sender: "Bituach4U", body: "חוסכים עד 1,400 ש״ח בשנה בביטוח הרכב והמשכנתא! השאירו פרטים ונציג יחזור אליכם https://s.id/insur", action: .junk, weight: 1.8),
                LabeledExample(sender: "SafePolicy", body: "הצעת ביטוח רכב ובריאות במחיר מיוחד! בדיקת תיק ביטוח חינם תוך דקה", action: .junk, weight: 1.8),
                LabeledExample(sender: "DriveSafe99", body: "Get your car insurance quote in 60 seconds and save on auto insurance coverage today!", action: .junk, weight: 1.8),
            ],
            includedInStarterDefault: false
        ),
        BilingualTopicSpec(
            id: "junk-real-estate",
            label: "Real estate promos",
            englishBullet: "Real estate & investments — property pitches & guaranteed yield offers",
            hebrewBullet: "Real estate & investment promos — השקעות נדל״ן, קרקעות ותשואות מובטחות",
            matchKeywords: [
                "real estate", "property", "apartment", "invest", "yield",
                "נדלן", "נדל\"ן", "נדל״ן", "דיר", "קרקע", "השקע", "תשוא",
            ],
            regexPattern: #"(?:השקע[הת]\s*(?:נדל[״\"]?ן|בנדל[״\"]?ן|בקרקע|מניבה)|דיר(?:ה|ות)\s+להשקעה|קרקע\s+להשקעה|תשואה\s+מובטחת|פרויקט\s+נדל[״\"]?ן|real estate investment|guaranteed\s+\d+%\s+return|investment property offer)"#,
            syntheticExamples: [
                LabeledExample(sender: "NadlanIL", body: "השקעת נדל״ן בחו״ל עם תשואה מובטחת 12% בשנה! דירות להשקעה בהון עצמי נמוך", action: .junk, weight: 1.8),
                LabeledExample(sender: "LandVIP", body: "קרקע להשקעה במרכז הארץ לפני הפשרה! לפרטים השאירו פרטים https://bit.ly/land9", action: .junk, weight: 1.8),
                LabeledExample(sender: "PropInvest", body: "Exclusive real estate investment opportunity with guaranteed 14% return! Reply for brochure.", action: .junk, weight: 1.8),
            ],
            includedInStarterDefault: false
        ),
        BilingualTopicSpec(
            id: "junk-aesthetics-wellness",
            label: "Gym & aesthetics promos",
            englishBullet: "Gym & aesthetic promos — fitness passes, laser, botox & beauty deals",
            hebrewBullet: "Gym & aesthetic promos — חדרי כושר, הסרת שיער בלייזר, בוטוקס וטיפולים אסתטיים",
            matchKeywords: [
                "gym", "fitness", "workout", "botox", "laser", "beauty", "dental", "aesthetic",
                "כושר", "בוטוקס", "לייזר", "הסרת שיער", "השתלת", "אסתטי", "קוסמטי",
            ],
            regexPattern: #"(?:הסרת שיער בלייזר|השתלת שיער|טיפולי בוטוקס|מנוי חדר כושר|מנוי לחדר כושר|gym membership (?:deal|offer)|fitness club|free fitness pass|botox (?:offer|special))"#,
            syntheticExamples: [
                LabeledExample(sender: "LaserPro", body: "מבצע הסרת שיער בלייזר לכל הגוף במחיר השקה! השאירו פרטים לתיאום ייעוץ חינם", action: .junk, weight: 1.8),
                LabeledExample(sender: "FitZoneNow", body: "Special gym membership offer! Join our fitness club with 0 signup fee this week.", action: .junk, weight: 1.8),
            ],
            includedInStarterDefault: false
        ),
    ]

    public static func starterRules() -> [PatternRule] {
        allTopics
            .filter(\.includedInStarterDefault)
            .map { spec in
                PatternRule(
                    id: spec.id,
                    label: spec.label,
                    pattern: spec.regexPattern,
                    action: .junk,
                    subAction: .none
                )
            }
    }

    public static func matchingTopics(in rawText: String) -> [BilingualTopicSpec] {
        let cleaned = TextNormalizer.clean(rawText)
        let deLeeted = TextNormalizer.foldLeetspeak(cleaned)
        let haystack = "\(cleaned) \(deLeeted)"
        return allTopics.filter { spec in
            spec.matchKeywords.contains { kw in
                haystack.contains(TextNormalizer.clean(kw))
            }
        }
    }

    /// Extracts a safe, deterministic Hebrew keyword regex rule when the user asks to block
    /// a custom Hebrew topic outside the built-in catalog (e.g. "חסום הודעות על קנאביס רפואי"
    /// or "נמאס לי מתרומות לעמותות"). Rejects generic/transactional words so legit SMS stay safe.
    public static func extractCustomHebrewRule(
        from rawInput: String
    ) -> (rule: PackBuilder.RuleInput, example: LabeledExample, bullet: String)? {
        let cleaned = TextNormalizer.clean(rawInput)
        guard cleaned.unicodeScalars.contains(where: { (0x0590...0x05FF).contains($0.value) }) else {
            return nil
        }

        let stopWords: Set<String> = [
            "חסום", "תחסום", "לחסום", "חסימה", "הפסק", "תפסיק", "עצור", "סנן", "תסנן",
            "נמאס", "מציק", "מציקות", "מעצבן", "מעצבנות", "שונא", "לא", "רוצה", "לקבל",
            "הודעה", "הודעות", "מהודעות", "טקסט", "ספאם", "זבל", "שולח", "שולחים",
            "על", "של", "כל", "את", "עם", "או", "גם", "רק", "לי", "שלי", "אלי", "כמו",
            "בבקשה", "תמיד", "עוד", "יותר", "מדי", "הרבה", "ממש", "כבר", "היום", "אלו", "האלו",
            "בנושא", "קשור", "קשורות", "סוג", "קטגוריה", "הצעה", "הצעות", "מהצעות",
            // Protected transactional terms that must NEVER become custom junk regexes:
            "קוד", "אימות", "סיסמה", "תור", "רופא", "מרפאה", "בנק", "חבילה", "משלוח",
            "קבלה", "חשבונית", "חניה", "טיסה", "שלום", "תודה", "בוקר", "ערב",
        ]

        let rawTokens = TextNormalizer.tokenize(cleaned)
        var phrases: [String] = []
        var seen: Set<String> = []

        for tok in rawTokens {
            let isHebrew = tok.unicodeScalars.allSatisfy { (0x0590...0x05FF).contains($0.value) }
            guard isHebrew, tok.count >= 3 else { continue }
            let stem = TextNormalizer.stripHebrewProclitic(tok) ?? tok
            guard stem.count >= 3,
                  !stopWords.contains(tok),
                  !stopWords.contains(stem)
            else { continue }
            if seen.insert(stem).inserted {
                phrases.append(stem)
            }
        }

        guard !phrases.isEmpty else { return nil }
        let selected = Array(phrases.prefix(4))
        // Match ordered adjacent multi-word Hebrew pairs when >=2 words are given so a generic
        // adjective (e.g. "רפואי" in "קנאביס רפואי") never false-positives on clinic SMS.
        // Only fall back to a single >=4-char stem when the user named a single specific word.
        var alternatives: [String] = []
        if selected.count >= 2 {
            for idx in 0..<(selected.count - 1) {
                let a = NSRegularExpression.escapedPattern(for: selected[idx])
                let b = NSRegularExpression.escapedPattern(for: selected[idx + 1])
                alternatives.append("\(a)\\s+(?:[\\u0590-\\u05FF]{1,2})?\(b)")
            }
        } else if let only = selected.first, only.count >= 4 {
            alternatives.append(NSRegularExpression.escapedPattern(for: only))
        }
        guard !alternatives.isEmpty else { return nil }

        let pattern = "(?:" + alternatives.joined(separator: "|") + ")"
        guard pattern.count <= 240,
              (try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive])) != nil
        else { return nil }

        let title = selected.prefix(3).joined(separator: " ")
        let rule = PackBuilder.RuleInput(
            label: "Hebrew: \(title)",
            pattern: pattern,
            action: .junk,
            matchSenderOnly: false
        )
        let example = LabeledExample(
            sender: "CustomPromoIL",
            body: "הצעה מיוחדת בנושא \(selected.joined(separator: " "))! לפרטים לחצו עכשיו",
            action: .junk,
            weight: 1.8
        )
        let bullet = "\(title) — חסימת הודעות מותאמת בעברית"
        return (rule, example, bullet)
    }
}
