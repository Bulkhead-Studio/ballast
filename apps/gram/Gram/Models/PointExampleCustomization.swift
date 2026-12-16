import Foundation

struct PointExampleAmount: Codable, Equatable, Hashable, Comparable, Identifiable, Sendable {
    let points: Double

    init(_ points: Double) {
        self.points = Self.normalized(points)
    }

    var id: Double { points }

    var title: String {
        if points == 1 {
            return "1 Point"
        }
        return "\(points.pointString) Points"
    }

    var shortTitle: String {
        "\(points.pointString) PT"
    }

    var storageKey: String {
        points.formatted(.number.precision(.fractionLength(2)).grouping(.never))
    }

    static let supportedValues: [PointExampleAmount] = stride(from: 0.25, through: 2.0, by: 0.25)
        .map(PointExampleAmount.init)

    static let quarter = PointExampleAmount(0.25)
    static let half = PointExampleAmount(0.5)
    static let threeQuarter = PointExampleAmount(0.75)
    static let one = PointExampleAmount(1.0)

    static func < (lhs: PointExampleAmount, rhs: PointExampleAmount) -> Bool {
        lhs.points < rhs.points
    }

    private static func normalized(_ points: Double) -> Double {
        let clamped = min(max(points, 0.25), 2.0)
        return (clamped * 4).rounded() / 4
    }
}

struct PointExampleItem: Identifiable, Codable, Equatable, Hashable, Sendable {
    var id: String
    var category: PointCategory
    var amount: PointExampleAmount
    var emoji: String
    var title: String
    var detail: String
    var isCustom: Bool

    init(
        id: String = UUID().uuidString,
        category: PointCategory,
        amount: PointExampleAmount,
        emoji: String,
        title: String,
        detail: String,
        isCustom: Bool = false
    ) {
        self.id = id
        self.category = category
        self.amount = amount
        self.emoji = emoji
        self.title = title
        self.detail = detail
        self.isCustom = isCustom
    }
}

struct PointExampleSectionCustomization: Codable, Equatable, Sendable {
    var orderedIDs: [String] = []
    var customExamples: [PointExampleItem] = []

    var isEmpty: Bool {
        orderedIDs.isEmpty && customExamples.isEmpty
    }
}

struct PointExampleCustomizationStore: Codable, Equatable, Sendable {
    var sections: [String: PointExampleSectionCustomization] = [:]

    func customization(for category: PointCategory, amount: PointExampleAmount) -> PointExampleSectionCustomization {
        sections[sectionKey(category: category, amount: amount)] ?? PointExampleSectionCustomization()
    }

    mutating func setCustomization(
        _ customization: PointExampleSectionCustomization,
        for category: PointCategory,
        amount: PointExampleAmount
    ) {
        let key = sectionKey(category: category, amount: amount)
        if customization.isEmpty {
            sections.removeValue(forKey: key)
        } else {
            sections[key] = customization
        }
    }

    private func sectionKey(category: PointCategory, amount: PointExampleAmount) -> String {
        "\(category.rawValue)::\(amount.storageKey)"
    }
}
