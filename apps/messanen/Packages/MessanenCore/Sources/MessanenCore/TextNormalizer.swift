// Text normalization and deterministic feature extraction for multilingual (EN + HE) SMS.
// Strips obfuscation (zero-width chars, Hebrew niqqud, leetspeak) and detects structural signals
// such as OTPs, URLs, shorteners, unsubscribe cues, and alphanumeric sender IDs.

import Foundation

public enum SenderKind: String, Sendable, Equatable {
    case alphanumeric
    case shortcode
    case phoneNumber
    case empty
}

public struct MessageSignals: Sendable, Equatable {
    public let normalizedSender: String
    public let deLeetedSender: String
    public let senderKind: SenderKind
    public let normalizedBody: String
    public let deLeetedBody: String
    public let tokens: [String]
    public let hasURL: Bool
    public let urlHosts: [String]
    public let hasShortenerURL: Bool
    public let hasSuspiciousTLD: Bool
    public let hasUnsubscribeCue: Bool
    public let hasOTPCode: Bool
    public let hasPromoCue: Bool
    public let hasTransactionalCue: Bool
    public let hasHebrew: Bool
    public let hasLatin: Bool
    public let exclamationCount: Int
    public let percentCount: Int
    public let emojiCount: Int
}

public enum TextNormalizer {
    private static let shortenerHosts: Set<String> = [
        "bit.ly", "tinyurl.com", "t.ly", "cutt.ly", "rb.gy", "is.gd", "s.id",
        "did.li", "l.ead.me", "go.shr.lc", "shorturl.at", "ow.ly", "buff.ly",
        "goo.gl", "rebrand.ly", "tiny.cc", "t.co", "wa.me", "lnkd.in", "shrtco.de",
        "li.nk", "my.il", "il.ly", "clck.ru", "u.to",
    ]

    private static let suspiciousTLDs: Set<String> = [
        "xyz", "top", "click", "loan", "win", "bid", "gq", "tk", "ml", "cf",
        "ga", "buzz", "monster", "cam", "icu", "vip", "shop", "club", "site", "online",
    ]

    // Confusable Cyrillic/Greek/fullwidth characters often used to evade naive filters.
    private static let confusables: [Character: Character] = [
        "\u{0430}": "a", "\u{0435}": "e", "\u{043E}": "o", "\u{0440}": "p",
        "\u{0441}": "c", "\u{0443}": "y", "\u{0445}": "x", "\u{0456}": "i",
        "\u{0410}": "a", "\u{0415}": "e", "\u{041E}": "o", "\u{0420}": "p",
        "\u{0421}": "c", "\u{0425}": "x", "\u{03BF}": "o", "\u{03B1}": "a",
        "\u{2018}": "'", "\u{2019}": "'", "\u{201C}": "\"", "\u{201D}": "\"",
        "\u{05F3}": "'", "\u{05F4}": "\"", "\u{2013}": "-", "\u{2014}": "-",
    ]

    private static let urlRegex = try! NSRegularExpression( // WHY: compile-time constant regex verified by MessanenCoreTests
        pattern: #"(?:https?://|www\.)[^\s<>()\"'\u0590-\u05FF]+"#,
        options: [.caseInsensitive]
    )

    private static let bareDomainRegex = try! NSRegularExpression( // WHY: compile-time constant regex verified by MessanenCoreTests
        pattern: #"\b([a-z0-9](?:[a-z0-9-]{0,30}[a-z0-9])?\.(?:co\.il|org\.il|gov\.il|ac\.il|com|net|org|io|ly|me|li|xyz|top|click|site|online|shop|vip)(?:/[^\s]*)?)\b"#,
        options: [.caseInsensitive]
    )

    private static let otpDigitRegex = try! NSRegularExpression( // WHY: compile-time constant regex verified by MessanenCoreTests
        pattern: #"(?:^|[^0-9])([0-9]{4,8}|[0-9]{3}-[0-9]{3})(?:[^0-9]|$)"#
    )

    private static let otpContextKeywords: [String] = [
        "otp", "verification code", "security code", "passcode", "one-time",
        "one time", "login code", "confirm code", "auth code", "2fa", "mfa",
        "g-", "קוד אימות", "קוד חד פעמי", "קוד חד-פעמי", "קוד כניסה",
        "קוד אבטחה", "קוד לאימות", "קוד אישור", "הקוד שלך", "קודך",
        "סיסמה חד פעמית", "אל תשתף", "do not share this code", "never share",
    ]

    private static let unsubscribeCues: [String] = [
        "להסרה", "להסיר", "הסרה מרשימת", "הסר מרשימת", "השב הסר", "השיבו הסר", "השב 0", "שלח הסר",
        "להסרה:", "להסרה לחץ", "להסרה לחצו",
        "unsubscribe", "reply stop", "text stop", "opt out", "opt-out", "stop to end",
    ]

    private static let promoCues: [String] = [
        "הנחה", "מבצע", "מבצעים", "קופון", "בלאק פריידי", "סייל", "חינם",
        "הלוואה", "הלוואת", "איחוד הלוואות", "מחיקת חובות", "ללא ערבים", "אישור עקרוני",
        "החזרי מס", "החזר מס", "בדיקת זכאות", "ריבית בנקאית", "הכסף בחשבון",
        "ביטוח רכב", "ביטוח בריאות", "ביטוח משכנתא", "ביטוח דירה", "הצעת ביטוח", "חוסכים בביטוח",
        "נדלן", "נדל\"ן", "תשואה מובטחת", "השקעת נדלן", "דירות להשקעה", "קרקע להשקעה",
        "קריפטו", "ביטקוין", "פורקס", "קזינו", "הימורים", "לוטו", "בונוס הפקדה", "הגרלה",
        "בוטוקס", "הסרת שיער", "השתלת שיער", "מנוי חדר כושר",
        "חבילתך נעצרה", "שחרור ממכס", "כתובת חסרה", "חשבונך נחסם",
        "discount", "sale", "% off", "promo", "coupon", "free spin", "casino",
        "loan approved", "personal loan", "tax refund", "limited time", "black friday", "special offer",
        "car insurance", "gym membership", "real estate", "crypto signal", "forex",
        "קלפיות", "מתנדבים", "בחירות", "הצביע", "אזעקת אמת", "מפלגה",
    ]

    private static let transactionalCues: [String] = [
        "הזמנתך", "צפויה להגיע", "משלוח", "חבילה", "שליח", "נקודת איסוף", "קוד איסוף", "מוכנה לאיסוף",
        "ממתינה לאיסוף", "יצאה למשלוח", "הגיעה לנקודת", "אישור הזמנה",
        "הקבלה שלך", "קבלה דיגיטלית", "קבלה על תשלום", "חשבונית", "אישור תשלום", "תשלום התקבל", "חיוב חודשי",
        "בוטל לך התור", "תזכורת לתור", "תור ל", "נקבע תור", "הוזמן תור", "מרפאה", "בדיקת", "תוצאות בדיקה", "מרשם", "הפניה",
        "חניה", "לחנות", "עמדת התשלום", "חברת החשמל", "ארנונה", "רב קו",
        "נחתת בשלום", "טיסה", "הטיסה שלך", "כרטיס עלייה", "בורדינג", "חיוב בכרטיס", "העברה בנקאית",
        "your order", "out for delivery", "delivered", "tracking", "appointment",
        "receipt", "invoice", "parking", "boarding pass", "flight", "reservation",
        "bank alert", "transaction", "statement",
    ]

    public static func clean(_ input: String) -> String {
        var scalars: [UnicodeScalar] = []
        scalars.reserveCapacity(input.unicodeScalars.count)
        for s in input.unicodeScalars {
            let v = s.value
            // Strip zero-width, BOM, directional isolates/marks, soft hyphen, Hebrew niqqud.
            if (v >= 0x200B && v <= 0x200F)
                || (v >= 0x202A && v <= 0x202E)
                || (v >= 0x2066 && v <= 0x2069)
                || v == 0xFEFF
                || v == 0x00AD
                || (v >= 0x0591 && v <= 0x05C7)
            {
                continue
            }
            scalars.append(s)
        }
        let stripped = String(String.UnicodeScalarView(scalars))
            .precomposedStringWithCanonicalMapping
            .lowercased()

        var mapped = String()
        mapped.reserveCapacity(stripped.count)
        var lastWasSpace = false
        for ch in stripped {
            let c = confusables[ch] ?? ch
            if c.isWhitespace {
                if !lastWasSpace {
                    mapped.append(" ")
                    lastWasSpace = true
                }
            } else {
                mapped.append(c)
                lastWasSpace = false
            }
        }
        return mapped.trimmingCharacters(in: .whitespaces)
    }

    public static func normalizeSender(_ sender: String) -> String {
        let cleaned = clean(sender)
        let strippedPhone = cleaned.filter { !$0.isWhitespace && $0 != "-" && $0 != "(" && $0 != ")" }
        return strippedPhone
    }

    /// Folds leetspeak digits inside Latin words (e.g. "EhzreyMa4s" -> "ehzreymaas") without touching pure numbers.
    public static func foldLeetspeak(_ input: String) -> String {
        let parts = input.split(separator: " ", omittingEmptySubsequences: true)
        return parts.map { token -> String in
            let s = String(token)
            let hasLetter = s.unicodeScalars.contains { CharacterSet.letters.contains($0) }
            let hasDigit = s.unicodeScalars.contains { CharacterSet.decimalDigits.contains($0) }
            guard hasLetter && hasDigit else { return s }
            var out = ""
            out.reserveCapacity(s.count)
            for ch in s {
                switch ch {
                case "0": out.append("o")
                case "1": out.append("i")
                case "3": out.append("e")
                case "4": out.append("a")
                case "5": out.append("s")
                case "7": out.append("t")
                case "@": out.append("a")
                case "$": out.append("s")
                default: out.append(ch)
                }
            }
            return out
        }.joined(separator: " ")
    }

    /// Collapses spaced-out letter evasion (e.g. "ה ל ו ו א ה" -> "הלוואה", "s p a m" -> "spam")
    /// only for runs of >= 3 consecutive single-letter tokens from the same script.
    public static func collapseSpacedLetters(_ input: String) -> String {
        enum Script { case hebrew, latin, other }
        func singleLetterScript(_ s: Substring) -> Script {
            guard s.count == 1, let scalar = s.unicodeScalars.first, s.unicodeScalars.count == 1 else {
                return .other
            }
            let v = scalar.value
            if v >= 0x05D0 && v <= 0x05EA { return .hebrew }
            if (v >= 0x0061 && v <= 0x007A) || (v >= 0x0041 && v <= 0x005A) { return .latin }
            return .other
        }

        let parts = input.split(separator: " ", omittingEmptySubsequences: true)
        guard parts.count >= 3 else { return input }

        var out: [String] = []
        out.reserveCapacity(parts.count)
        var i = 0
        while i < parts.count {
            let script = singleLetterScript(parts[i])
            if script != .other {
                var j = i + 1
                while j < parts.count && singleLetterScript(parts[j]) == script {
                    j += 1
                }
                if j - i >= 3 {
                    out.append(parts[i..<j].joined())
                    i = j
                    continue
                }
            }
            out.append(String(parts[i]))
            i += 1
        }
        return out.joined(separator: " ")
    }

    /// Strips common 1-2 character Hebrew proclitic prefixes (ב/ה/ו/כ/ל/מ/ש and combos like ו/ש/מ + ה/ב/ל)
    /// when the remaining stem is >= 3 Hebrew letters, letting inflected forms share feature buckets.
    public static func stripHebrewProclitic(_ token: String) -> String? {
        guard token.count >= 4,
              token.unicodeScalars.allSatisfy({ (0x05D0...0x05EA).contains($0.value) })
        else { return nil }

        let twoCharPrefixes: Set<String> = [
            "וב", "וה", "ול", "ומ", "וש", "שב", "שה", "של", "שמ", "מה", "לה", "בה", "כה",
        ]
        if token.count >= 5 {
            let prefix2 = String(token.prefix(2))
            if twoCharPrefixes.contains(prefix2) {
                return String(token.dropFirst(2))
            }
        }
        let oneCharPrefixes: Set<Character> = ["ב", "ה", "ו", "כ", "ל", "מ", "ש"]
        if let first = token.first, oneCharPrefixes.contains(first) {
            return String(token.dropFirst(1))
        }
        return nil
    }

    public static func classifySenderKind(_ rawSender: String) -> SenderKind {
        let s = normalizeSender(rawSender)
        if s.isEmpty { return .empty }
        let digitsOnly = s.filter(\.isNumber)
        let hasAlpha = s.unicodeScalars.contains { CharacterSet.letters.contains($0) }
        if hasAlpha { return .alphanumeric }
        if digitsOnly.count <= 6 { return .shortcode }
        return .phoneNumber
    }

    public static func extractSignals(for message: SMSMessage) -> MessageSignals {
        let normSender = normalizeSender(message.sender)
        let deLeetedSender = foldLeetspeak(normSender)
        let senderKind = classifySenderKind(message.sender)
        let normBody = clean(message.body)
        let deLeetedBody = collapseSpacedLetters(foldLeetspeak(normBody))

        let tokens = tokenize(deLeetedBody)
        let hosts = extractURLHosts(from: normBody)
        let hasURL = !hosts.isEmpty
        let hasShortener = hosts.contains { host in
            shortenerHosts.contains(host) || shortenerHosts.contains(where: { host.hasSuffix(".\($0)") })
        }
        let hasSuspiciousTLD = hosts.contains { host in
            guard let tld = host.split(separator: ".").last else { return false }
            return suspiciousTLDs.contains(String(tld))
        }

        let hasUnsub = unsubscribeCues.contains { normBody.contains($0) }
        let hasPromo = promoCues.contains { normBody.contains($0) || deLeetedBody.contains($0) }
        let hasTx = transactionalCues.contains { normBody.contains($0) }
        let hasOTP = detectOTP(normalizedBody: normBody, hasPromoCue: hasPromo, hasUnsubscribe: hasUnsub)

        var hasHebrew = false
        var hasLatin = false
        var emojiCount = 0
        for scalar in message.body.unicodeScalars {
            let v = scalar.value
            if v >= 0x0590 && v <= 0x05FF { hasHebrew = true }
            else if (v >= 0x0041 && v <= 0x005A) || (v >= 0x0061 && v <= 0x007A) { hasLatin = true }
            if scalar.properties.isEmojiPresentation || (scalar.properties.isEmoji && v > 0x238C) {
                emojiCount += 1
            }
        }

        let exclamations = message.body.filter { $0 == "!" }.count
        let percents = message.body.filter { $0 == "%" }.count

        return MessageSignals(
            normalizedSender: normSender,
            deLeetedSender: deLeetedSender,
            senderKind: senderKind,
            normalizedBody: normBody,
            deLeetedBody: deLeetedBody,
            tokens: tokens,
            hasURL: hasURL,
            urlHosts: hosts,
            hasShortenerURL: hasShortener,
            hasSuspiciousTLD: hasSuspiciousTLD,
            hasUnsubscribeCue: hasUnsub,
            hasOTPCode: hasOTP,
            hasPromoCue: hasPromo,
            hasTransactionalCue: hasTx,
            hasHebrew: hasHebrew,
            hasLatin: hasLatin,
            exclamationCount: exclamations,
            percentCount: percents,
            emojiCount: emojiCount
        )
    }

    public static func tokenize(_ text: String) -> [String] {
        var tokens: [String] = []
        var current = ""
        for ch in text {
            if ch.isLetter || ch.isNumber {
                current.append(ch)
            } else if !current.isEmpty {
                tokens.append(current)
                current.removeAll(keepingCapacity: true)
            }
        }
        if !current.isEmpty {
            tokens.append(current)
        }
        return tokens
    }

    private static func extractURLHosts(from text: String) -> [String] {
        var hosts: [String] = []
        let ns = text as NSString
        let range = NSRange(location: 0, length: ns.length)

        func addHost(from raw: String) {
            let trimmed = raw.trimmingCharacters(in: CharacterSet(charactersIn: ".,;:!?()[]{}'\""))
            let candidate = trimmed.contains("://") ? trimmed : "https://\(trimmed)"
            if let url = URL(string: candidate), let host = url.host?.lowercased(), !host.isEmpty {
                let cleanHost = host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
                if !hosts.contains(cleanHost) {
                    hosts.append(cleanHost)
                }
            }
        }

        for m in urlRegex.matches(in: text, range: range) {
            addHost(from: ns.substring(with: m.range))
        }
        for m in bareDomainRegex.matches(in: text, range: range) {
            addHost(from: ns.substring(with: m.range))
        }
        return hosts
    }

    private static func detectOTP(normalizedBody: String, hasPromoCue: Bool, hasUnsubscribe: Bool) -> Bool {
        // Never misclassify promotional coupon codes ("קוד קופון 1234 להסרה...") as 2FA OTPs.
        if hasUnsubscribe || normalizedBody.contains("קופון") || normalizedBody.contains("coupon") {
            return false
        }
        let hasContext = otpContextKeywords.contains { normalizedBody.contains($0) }
        guard hasContext else { return false }
        let range = NSRange(location: 0, length: (normalizedBody as NSString).length)
        let hasDigits = otpDigitRegex.firstMatch(in: normalizedBody, range: range) != nil
        // Short messages with verification context + 4..8 digit code are strongly 2FA OTPs.
        return hasDigits && (!hasPromoCue || normalizedBody.count < 140)
    }
}
