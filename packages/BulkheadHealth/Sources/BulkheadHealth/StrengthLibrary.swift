// StrengthLibrary — Original offline movement index and gym equipment.
// INVARIANT: Only a chosen ID establishes identity. Name-only prescriptions stay unresolved.
// WHY: A gym's rack and an exercise's tracking rules determine what the load means.

import Foundation

public enum LiftEquipment: String, CaseIterable, Codable, Sendable {
    case dumbbell, barbell, stack, assistance, bodyweight
}

public enum LiftMeasure: String, CaseIterable, Codable, Sendable {
    case reps, eachSide, seconds
}

public struct LiftVariant: Codable, Equatable, Identifiable, Sendable {
    public let id: String
    public let name: String
    public let family: String
    public let kind: LiftEquipment
    public let measure: LiftMeasure
    public let aliases: [String]

    public init(_ id: String, _ name: String, _ family: String, _ kind: LiftEquipment,
                _ measure: LiftMeasure = .reps, aliases: [String] = []) {
        self.id = id
        self.name = name
        self.family = family
        self.kind = kind
        self.measure = measure
        self.aliases = aliases
    }

    public func prescription(at station: GymStation? = nil) -> StrengthExercise {
        var value = StrengthExercise(name: name, unit: station?.unit ?? "kg")
        value.variantID = id
        value.policy = LiftPolicy()
        value.stationID = station?.id
        if measure == .seconds { value.seconds = 30 }
        return value
    }
}

public struct GymStation: Codable, Equatable, Identifiable, Sendable {
    public let id: UUID
    public var gym: String
    public var name: String
    public var kind: LiftEquipment
    public var unit: String
    // One entry per available pair of plates or size of dumbbell. Stack starts at base.
    public var weights: [Double]
    public var base: Double
    public var step: Double
    public var limit: Double

    public init(id: UUID = UUID(), gym: String, name: String, kind: LiftEquipment, unit: String = "kg",
                weights: [Double] = [], base: Double = 0, step: Double = 0, limit: Double = 0) {
        self.id = id
        self.gym = gym
        self.name = name
        self.kind = kind
        self.unit = unit
        self.weights = weights
        self.base = base
        self.step = step
        self.limit = limit
    }

    // Bound the symmetric subset sum before allocating. Use thousandths in the source unit.
    public func loads(pairTotal: Bool = false) throws -> [Double] {
        let error = TrainingError.invalid("station", "Check the unit, range and inventory. Use up to three decimals.")
        func ticks(_ value: Double) throws -> Int {
            guard (0...5000).contains(value), abs(value * 1000 - (value * 1000).rounded()) < 0.000001 else { throw error }
            return Int((value * 1000).rounded())
        }
        guard ["kg", "lb"].contains(unit), weights.count <= 128 else { throw error }
        let inventory = try weights.map(ticks)
        guard inventory.allSatisfy({ $0 > 0 }) else { throw error }
        let values: [Int]
        switch kind {
        case .bodyweight: return []
        case .dumbbell:
            guard !inventory.isEmpty else { throw error }
            values = Set(inventory).sorted().map { pairTotal ? $0 * 2 : $0 }
        case .barbell:
            let bar = try ticks(base)
            guard bar > 0 else { throw error }
            var available: Set<Int> = [bar]
            for plate in inventory {
                available.formUnion(available.map { $0 + plate * 2 })
                guard available.count <= 4096 else { throw error }
            }
            values = available.sorted()
        case .stack, .assistance:
            let start = try ticks(base), end = try ticks(limit), gap = try ticks(step)
            guard gap > 0, end > start, (end - start) / gap <= 4095 else { throw error }
            values = Array(stride(from: start, through: end, by: gap))
        }
        guard values.last ?? 0 <= 5_000_000 else { throw error }
        return values.map { Double($0) / 1000 }
    }
}

public struct StrengthLibrary: Codable, Equatable, Sendable {
    public var stations: [GymStation] = []
    public var custom: [LiftVariant] = []
    public var favorites: Set<String> = []
    public init() {}

    public static let standard: [LiftVariant] = [
        .init("pushup", "Push-up", "Push", .bodyweight, aliases: ["pushup", "press up"]),
        .init("bench.db", "Dumbbell bench press", "Push", .dumbbell, aliases: ["db bench", "flat press"]),
        .init("squat.back", "Back squat", "Squat", .barbell, aliases: ["bb squat"]),
        .init("pullup", "Pull-up", "Pull", .bodyweight, aliases: ["pullup"]),
        .init("hinge.rdl", "Romanian deadlift", "Hinge", .barbell, aliases: ["RDL"]),
        .init("row.db", "Single-arm row", "Pull", .dumbbell, .eachSide, aliases: ["db row"]),
        .init("plank", "Plank", "Core", .bodyweight, .seconds),
        .init("press.bar", "Overhead press", "Push", .barbell, aliases: ["OHP", "strict press"]),
        .init("bench.bar", "Barbell bench press", "Push", .barbell, aliases: ["bb bench"]),
        .init("bench.incline.db", "Incline bench press", "Push", .dumbbell, aliases: ["incline db bench"]),
        .init("press.db", "Seated shoulder press", "Push", .dumbbell, aliases: ["db ohp"]),
        .init("press.stack", "Chest press", "Push", .stack, aliases: ["machine press"]),
        .init("row.bar", "Bent-over row", "Pull", .barbell, aliases: ["bb row"]),
        .init("row.stack", "Seated cable row", "Pull", .stack),
        .init("pulldown", "Lat pulldown", "Pull", .stack, aliases: ["pull down"]),
        .init("pullup.assisted", "Assisted pull-up", "Pull", .assistance),
        .init("dip.assisted", "Assisted dip", "Push", .assistance),
        .init("curl.db", "Hammer curl", "Pull", .dumbbell),
        .init("raise.db", "Lateral raise", "Push", .dumbbell),
        .init("extension.stack", "Triceps pressdown", "Push", .stack, aliases: ["pushdown"]),
        .init("squat.front", "Front squat", "Squat", .barbell),
        .init("squat.split", "Split squat", "Squat", .dumbbell, .eachSide),
        .init("lunge", "Reverse lunge", "Squat", .bodyweight, .eachSide),
        .init("leg.press", "Leg press", "Squat", .stack),
        .init("leg.curl", "Leg curl", "Hinge", .stack),
        .init("hinge.deadlift", "Conventional deadlift", "Hinge", .barbell),
        .init("hinge.db", "Dumbbell Romanian deadlift", "Hinge", .dumbbell, aliases: ["db rdl"]),
        .init("bridge", "Glute bridge", "Hinge", .bodyweight),
        .init("carry.db", "Farmer carry", "Core", .dumbbell, .seconds, aliases: ["farmer walk"])
    ]

    public func variant(_ id: String?) -> LiftVariant? {
        Self.standard.first { $0.id == id } ?? custom.first { $0.id == id }
    }

    public func station(_ id: UUID?) -> GymStation? { stations.first { $0.id == id } }

    public func search(_ query: String, gym: String? = nil, recent: [String] = []) -> [LiftVariant] {
        func key(_ text: String) -> String {
            text.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "en_US_POSIX"))
                .components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }.joined(separator: " ")
        }
        let words = key(query)
        let available = Set(stations.filter { $0.gym == gym }.map(\.kind)).union([.bodyweight])
        let ranked = (Self.standard + custom).enumerated().compactMap { index, v -> (Int, Int, LiftVariant)? in
            let names = ([v.name] + v.aliases).map(key)
            let text = (names + [key(v.family), v.kind.rawValue]).joined(separator: " ")
            guard words.split(separator: " ").allSatisfy({ text.contains($0) }) else { return nil }
            var score = names.contains(words) ? 1000 : 0
            if gym != nil && available.contains(v.kind) { score += 300 }
            if favorites.contains(v.id) { score += 100 }
            if let i = recent.firstIndex(of: v.id) { score += max(1, 60 - i) }
            return (score, index, v)
        }
        return ranked.sorted { $0.0 == $1.0 ? $0.1 < $1.1 : $0.0 > $1.0 }.map(\.2)
    }

    func validate(previous: Self) throws {
        func valid(_ name: String) -> Bool {
            !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && name.count <= 120
        }
        guard stations.count <= 256, custom.count <= 2048,
              Set(stations.map(\.id)).count == stations.count, Set(custom.map { $0.id.lowercased() }).count == custom.count,
              custom.allSatisfy({ UUID(uuidString: $0.id) != nil && valid($0.name) && valid($0.family)
                  && $0.aliases.count <= 16 && $0.aliases.allSatisfy(valid) }),
              previous.custom.allSatisfy(custom.contains),
              favorites.allSatisfy({ variant($0) != nil }) else {
            throw TrainingError.invalid("library", "Check exercise names and identities.")
        }
        for old in previous.stations {
            guard let new = station(old.id), old.kind == new.kind, old.unit == new.unit, old.gym == new.gym else {
                throw TrainingError.invalid("station", "Add a new station for a different gym, unit or implement.")
            }
        }
        for station in stations {
            guard valid(station.name), valid(station.gym) else { throw TrainingError.invalid("gym", "Name the gym and station.") }
            _ = try station.loads()
        }
    }
}
