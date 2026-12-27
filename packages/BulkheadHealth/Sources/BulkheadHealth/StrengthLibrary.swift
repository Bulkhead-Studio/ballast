// StrengthLibrary — Original offline movement index and gym equipment.
// INVARIANT: Only a chosen ID establishes identity. Name-only prescriptions stay unresolved.
// WHY: A gym's rack and an exercise's tracking rules determine what the load means.

import Foundation

public enum MuscleGroup: String, CaseIterable, Codable, Hashable, Sendable, Identifiable {
    case chest
    case frontDelts = "front_delts"
    case sideDelts = "side_delts"
    case rearDelts = "rear_delts"
    case triceps
    case lats
    case upperBack = "upper_back"
    case traps
    case biceps
    case forearms
    case quads
    case hamstrings
    case glutes
    case adductors
    case calves
    case lowerBack = "lower_back"
    case core

    public var id: String { rawValue }

    public enum Region: String, CaseIterable, Codable, Hashable, Sendable {
        case push, pull, legs, core

        public var displayName: String {
            switch self {
            case .push: "Push"
            case .pull: "Pull"
            case .legs: "Legs"
            case .core: "Core"
            }
        }
    }

    public var region: Region {
        switch self {
        case .chest, .frontDelts, .sideDelts, .triceps: .push
        case .lats, .upperBack, .rearDelts, .traps, .biceps, .forearms: .pull
        case .quads, .hamstrings, .glutes, .adductors, .calves, .lowerBack: .legs
        case .core: .core
        }
    }

    public var displayName: String {
        switch self {
        case .chest: "Chest"
        case .frontDelts: "Front Delts"
        case .sideDelts: "Side Delts"
        case .rearDelts: "Rear Delts"
        case .triceps: "Triceps"
        case .lats: "Lats"
        case .upperBack: "Upper Back"
        case .traps: "Traps"
        case .biceps: "Biceps"
        case .forearms: "Forearms"
        case .quads: "Quads"
        case .hamstrings: "Hamstrings"
        case .glutes: "Glutes"
        case .adductors: "Adductors"
        case .calves: "Calves"
        case .lowerBack: "Lower Back"
        case .core: "Core"
        }
    }

    /// Search aliases so querying "shoulders", "back", "arms", "legs" or "abs" matches naturally.
    public var searchTokens: [String] {
        switch self {
        case .chest: ["chest", "pecs", "pectorals"]
        case .frontDelts: ["front delts", "shoulders", "delts", "anterior delts"]
        case .sideDelts: ["side delts", "lateral delts", "shoulders", "delts"]
        case .rearDelts: ["rear delts", "posterior delts", "shoulders", "delts"]
        case .triceps: ["triceps", "arms"]
        case .lats: ["lats", "back"]
        case .upperBack: ["upper back", "back", "rhomboids", "mid back"]
        case .traps: ["traps", "trapezius", "upper back"]
        case .biceps: ["biceps", "arms"]
        case .forearms: ["forearms", "grip", "arms"]
        case .quads: ["quads", "quadriceps", "legs"]
        case .hamstrings: ["hamstrings", "hams", "legs"]
        case .glutes: ["glutes", "legs", "hips"]
        case .adductors: ["adductors", "inner thigh", "legs"]
        case .calves: ["calves", "legs"]
        case .lowerBack: ["lower back", "erectors", "back"]
        case .core: ["core", "abs", "abdominals"]
        }
    }
}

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
    public let primaryMuscles: [MuscleGroup]
    public let secondaryMuscles: [MuscleGroup]

    public init(_ id: String, _ name: String, _ family: String, _ kind: LiftEquipment,
                _ measure: LiftMeasure = .reps, aliases: [String] = [],
                primaryMuscles: [MuscleGroup] = [], secondaryMuscles: [MuscleGroup] = []) {
        self.id = id
        self.name = name
        self.family = family
        self.kind = kind
        self.measure = measure
        self.aliases = aliases
        self.primaryMuscles = primaryMuscles
        self.secondaryMuscles = secondaryMuscles
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        family = try c.decode(String.self, forKey: .family)
        kind = try c.decode(LiftEquipment.self, forKey: .kind)
        measure = try c.decode(LiftMeasure.self, forKey: .measure)
        aliases = try c.decodeIfPresent([String].self, forKey: .aliases) ?? []
        primaryMuscles = try c.decodeIfPresent([MuscleGroup].self, forKey: .primaryMuscles) ?? []
        secondaryMuscles = try c.decodeIfPresent([MuscleGroup].self, forKey: .secondaryMuscles) ?? []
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
        .init("pushup", "Push-up", "Push", .bodyweight, aliases: ["pushup", "press up"],
              primaryMuscles: [.chest], secondaryMuscles: [.frontDelts, .triceps, .core]),
        .init("bench.db", "Dumbbell bench press", "Push", .dumbbell, aliases: ["db bench", "flat press"],
              primaryMuscles: [.chest], secondaryMuscles: [.frontDelts, .triceps]),
        .init("squat.back", "Back squat", "Squat", .barbell, aliases: ["bb squat"],
              primaryMuscles: [.quads, .glutes], secondaryMuscles: [.adductors, .lowerBack, .core]),
        .init("pullup", "Pull-up", "Pull", .bodyweight, aliases: ["pullup"],
              primaryMuscles: [.lats, .upperBack], secondaryMuscles: [.biceps, .forearms, .rearDelts]),
        .init("hinge.rdl", "Romanian deadlift", "Hinge", .barbell, aliases: ["RDL"],
              primaryMuscles: [.hamstrings, .glutes], secondaryMuscles: [.lowerBack, .forearms]),
        .init("row.db", "Single-arm row", "Pull", .dumbbell, .eachSide, aliases: ["db row"],
              primaryMuscles: [.lats, .upperBack], secondaryMuscles: [.rearDelts, .biceps, .forearms]),
        .init("plank", "Plank", "Core", .bodyweight, .seconds,
              primaryMuscles: [.core], secondaryMuscles: [.frontDelts, .glutes]),
        .init("press.bar", "Overhead press", "Push", .barbell, aliases: ["OHP", "strict press"],
              primaryMuscles: [.frontDelts, .sideDelts], secondaryMuscles: [.triceps, .traps, .core]),
        .init("bench.bar", "Barbell bench press", "Push", .barbell, aliases: ["bb bench"],
              primaryMuscles: [.chest], secondaryMuscles: [.frontDelts, .triceps]),
        .init("bench.incline.db", "Incline bench press", "Push", .dumbbell, aliases: ["incline db bench"],
              primaryMuscles: [.chest, .frontDelts], secondaryMuscles: [.triceps]),
        .init("press.db", "Seated shoulder press", "Push", .dumbbell, aliases: ["db ohp"],
              primaryMuscles: [.frontDelts, .sideDelts], secondaryMuscles: [.triceps, .traps]),
        .init("press.stack", "Chest press", "Push", .stack, aliases: ["machine press"],
              primaryMuscles: [.chest], secondaryMuscles: [.frontDelts, .triceps]),
        .init("row.bar", "Bent-over row", "Pull", .barbell, aliases: ["bb row"],
              primaryMuscles: [.upperBack, .lats], secondaryMuscles: [.rearDelts, .biceps, .lowerBack, .forearms]),
        .init("row.stack", "Seated cable row", "Pull", .stack,
              primaryMuscles: [.upperBack, .lats], secondaryMuscles: [.rearDelts, .biceps, .forearms]),
        .init("pulldown", "Lat pulldown", "Pull", .stack, aliases: ["pull down"],
              primaryMuscles: [.lats], secondaryMuscles: [.upperBack, .biceps, .forearms]),
        .init("pullup.assisted", "Assisted pull-up", "Pull", .assistance,
              primaryMuscles: [.lats, .upperBack], secondaryMuscles: [.biceps, .forearms]),
        .init("dip.assisted", "Assisted dip", "Push", .assistance,
              primaryMuscles: [.chest, .triceps], secondaryMuscles: [.frontDelts]),
        .init("curl.db", "Hammer curl", "Pull", .dumbbell,
              primaryMuscles: [.biceps, .forearms], secondaryMuscles: []),
        .init("raise.db", "Lateral raise", "Push", .dumbbell,
              primaryMuscles: [.sideDelts], secondaryMuscles: [.traps]),
        .init("extension.stack", "Triceps pressdown", "Push", .stack, aliases: ["pushdown"],
              primaryMuscles: [.triceps], secondaryMuscles: []),
        .init("squat.front", "Front squat", "Squat", .barbell,
              primaryMuscles: [.quads], secondaryMuscles: [.glutes, .core, .upperBack]),
        .init("squat.split", "Split squat", "Squat", .dumbbell, .eachSide,
              primaryMuscles: [.quads, .glutes], secondaryMuscles: [.adductors, .hamstrings, .core]),
        .init("lunge", "Reverse lunge", "Squat", .bodyweight, .eachSide,
              primaryMuscles: [.quads, .glutes], secondaryMuscles: [.hamstrings, .adductors, .core]),
        .init("leg.press", "Leg press", "Squat", .stack,
              primaryMuscles: [.quads, .glutes], secondaryMuscles: [.adductors, .hamstrings]),
        .init("leg.curl", "Leg curl", "Hinge", .stack,
              primaryMuscles: [.hamstrings], secondaryMuscles: [.calves]),
        .init("hinge.deadlift", "Conventional deadlift", "Hinge", .barbell,
              primaryMuscles: [.hamstrings, .glutes, .lowerBack], secondaryMuscles: [.quads, .traps, .upperBack, .forearms]),
        .init("hinge.db", "Dumbbell Romanian deadlift", "Hinge", .dumbbell, aliases: ["db rdl"],
              primaryMuscles: [.hamstrings, .glutes], secondaryMuscles: [.lowerBack, .forearms]),
        .init("bridge", "Glute bridge", "Hinge", .bodyweight,
              primaryMuscles: [.glutes], secondaryMuscles: [.hamstrings, .core]),
        .init("carry.db", "Farmer carry", "Core", .dumbbell, .seconds, aliases: ["farmer walk"],
              primaryMuscles: [.forearms, .traps, .core], secondaryMuscles: [.glutes, .calves])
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
            let muscles = (v.primaryMuscles + v.secondaryMuscles).flatMap { [$0.displayName, $0.rawValue] + $0.searchTokens }.map(key)
            let text = (names + [key(v.family), v.kind.rawValue] + muscles).joined(separator: " ")
            guard words.split(separator: " ").allSatisfy({ text.contains($0) }) else { return nil }
            var score = names.contains(words) ? 1000 : 0
            if !words.isEmpty && v.primaryMuscles.flatMap(\.searchTokens).map(key).contains(words) { score += 500 }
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
                  && $0.aliases.count <= 16 && $0.aliases.allSatisfy(valid)
                  && $0.primaryMuscles.count <= 8 && $0.secondaryMuscles.count <= 12
                  && Set($0.primaryMuscles).count == $0.primaryMuscles.count
                  && Set($0.secondaryMuscles).count == $0.secondaryMuscles.count
                  && Set($0.primaryMuscles).isDisjoint(with: Set($0.secondaryMuscles)) }),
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
