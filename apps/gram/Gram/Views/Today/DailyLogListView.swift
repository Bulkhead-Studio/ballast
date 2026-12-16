import SwiftData
import SwiftUI

struct DailyLogListView: View {
    let entries: [PointEntry]
    let onDelete: (PointEntry) -> Void
    var onUpdate: () -> Void = {}

    @State private var deleteTrigger = 0
    @State private var editingRow: EntryRow?

    private var rows: [EntryRow] {
        var seen = Set<UUID>()
        var result: [EntryRow] = []
        let sorted = entries.sorted(by: { $0.timestamp > $1.timestamp })
        for entry in sorted {
            if let gid = entry.mealGroupId {
                if seen.contains(gid) { continue }
                seen.insert(gid)
                let group = sorted.filter { $0.mealGroupId == gid }
                result.append(.meal(group))
            } else {
                result.append(.single(entry))
            }
        }
        return result
    }

    var body: some View {
        if entries.isEmpty {
            ContentUnavailableView(
                "Nothing logged yet",
                systemImage: "fork.knife",
                description: Text("Log meals or points in Today to see them here.")
            )
            .padding(.top, 32)
        } else {
            List {
                ForEach(rows) { row in
                    EntryRowView(row: row) { editingRow = row }
                        .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                            Button(role: .destructive) {
                                deleteTrigger += 1
                                switch row {
                                case .single(let e): onDelete(e)
                                case .meal(let g): g.forEach { onDelete($0) }
                                }
                            } label: {
                                Label("Delete", systemImage: "trash")
                            }
                        }
                        .listRowInsets(EdgeInsets())
                        .listRowBackground(Color(.secondarySystemGroupedBackground))
                        .listRowSeparator(.hidden)
                }
            }
            .listStyle(.plain)
            .sensoryFeedback(.impact(weight: .light), trigger: deleteTrigger)
            .clipShape(.rect(cornerRadius: 14))
            .padding(.horizontal)
            .sheet(item: $editingRow) { row in
                EntryEditSheet(
                    row: row,
                    onSave: onUpdate,
                    onDelete: {
                        deleteTrigger += 1
                        switch row {
                        case .single(let e): onDelete(e)
                        case .meal(let g): g.forEach { onDelete($0) }
                        }
                    }
                )
            }
        }
    }
}

// MARK: - Row model

enum EntryRow: Identifiable {
    case single(PointEntry)
    case meal([PointEntry])

    var id: String {
        switch self {
        case .single(let e): e.id.uuidString
        case .meal(let g): g.first?.mealGroupId?.uuidString ?? g.first?.id.uuidString ?? ""
        }
    }
}

// MARK: - Unified row view

struct EntryRowView: View {
    let row: EntryRow
    let onTap: () -> Void

    var body: some View {
        Button(action: onTap) {
            HStack(alignment: .top, spacing: 12) {
                iconView
                    .frame(width: 32, height: 32)
                    .background(iconBackground)
                    .clipShape(.circle)

                VStack(alignment: .leading, spacing: 4) {
                    Text(rowName)
                        .font(.subheadline)
                        .foregroundStyle(.primary)

                    HStack(spacing: 4) {
                        ForEach(chips, id: \.label) { chip in
                            macroChip(chip.label, color: chip.color)
                        }
                    }

                    if let note = rowNote, !note.isEmpty {
                        Text(note)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }

                Spacer(minLength: 8)

                Text(rowTimestamp, format: .dateTime.hour().minute())
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var rowName: String {
        switch row {
        case .single(let e): e.label ?? e.category.displayName
        case .meal(let g): g.first?.label ?? "Meal"
        }
    }

    private var rowTimestamp: Date {
        switch row {
        case .single(let e): e.timestamp
        case .meal(let g): g.first?.timestamp ?? Date()
        }
    }

    private var rowNote: String? {
        switch row {
        case .single(let e): e.note
        case .meal(let g): g.first?.note
        }
    }

    private struct ChipData { let label: String; let color: Color }

    private var chips: [ChipData] {
        switch row {
        case .single(let e):
            let sign = e.delta >= 0 ? "+" : ""
            return [ChipData(label: "\(sign)\(e.delta.pointString)\(e.category.letter)", color: e.category.color)]
        case .meal(let g):
            return g.sorted { $0.category.sortOrder < $1.category.sortOrder }.map { e in
                let sign = e.delta >= 0 ? "+" : ""
                return ChipData(label: "\(sign)\(e.delta.pointString)\(e.category.letter)", color: e.category.color)
            }
        }
    }

    @ViewBuilder
    private var iconView: some View {
        switch row {
        case .single(let e):
            if let emoji = e.emoji {
                Text(emoji).font(.body)
            } else {
                Image(systemName: e.category.systemImage).foregroundStyle(e.category.color)
            }
        case .meal(let g):
            if let emoji = g.first?.emoji {
                Text(emoji).font(.body)
            } else {
                Image(systemName: "fork.knife").foregroundStyle(Color.accentColor)
            }
        }
    }

    private var iconBackground: Color {
        switch row {
        case .single(let e): e.category.color.opacity(0.1)
        case .meal: Color.accentColor.opacity(0.1)
        }
    }

    private func macroChip(_ text: String, color: Color) -> some View {
        Text(text)
            .font(.system(.caption2, design: .rounded, weight: .semibold))
            .foregroundStyle(color)
            .padding(.horizontal, 5)
            .padding(.vertical, 2)
            .background(color.opacity(0.12))
            .clipShape(Capsule())
    }
}

// MARK: - Edit sheet

struct EntryEditSheet: View {
    @Environment(\.dismiss) private var dismiss

    let row: EntryRow
    let onSave: () -> Void
    let onDelete: () -> Void

    @State private var emojiText: String
    @State private var labelText: String
    @State private var noteText: String
    @State private var timestamp: Date
    @State private var deltas: [PointCategory: Double]
    @State private var showEmojiPicker = false

    init(row: EntryRow, onSave: @escaping () -> Void, onDelete: @escaping () -> Void) {
        self.row = row
        self.onSave = onSave
        self.onDelete = onDelete
        switch row {
        case .single(let e):
            _emojiText  = State(initialValue: e.emoji ?? "")
            _labelText  = State(initialValue: e.label ?? e.category.displayName)
            _noteText   = State(initialValue: e.note ?? "")
            _timestamp  = State(initialValue: e.timestamp)
            _deltas     = State(initialValue: [e.category: e.delta])
        case .meal(let g):
            let rep = g.first
            _emojiText  = State(initialValue: rep?.emoji ?? "")
            _labelText  = State(initialValue: rep?.label ?? "Meal")
            _noteText   = State(initialValue: rep?.note ?? "")
            _timestamp  = State(initialValue: rep?.timestamp ?? Date())
            var d: [PointCategory: Double] = [:]
            for e in g { d[e.category] = e.delta }
            _deltas = State(initialValue: d)
        }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Identity") {
                    Button {
                        showEmojiPicker = true
                    } label: {
                        HStack {
                            Text("Icon").foregroundStyle(.primary)
                            Spacer()
                            if emojiText.isEmpty {
                                Text("Choose…")
                                    .foregroundStyle(.secondary)
                            } else {
                                Text(emojiText)
                                    .font(.title3)
                            }
                            Image(systemName: "chevron.right")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.tertiary)
                        }
                    }
                    .sheet(isPresented: $showEmojiPicker) {
                        EmojiPickerSheet { selected in
                            emojiText = selected
                        }
                    }
                    HStack {
                        Text("Name").foregroundStyle(.secondary)
                        Spacer()
                        TextField("Name", text: $labelText)
                            .multilineTextAlignment(.trailing)
                    }
                }

                Section("Points") {
                    ForEach(sortedCategories, id: \.self) { cat in
                        Stepper(
                            value: Binding(
                                get: { deltas[cat] ?? 0 },
                                set: { deltas[cat] = $0 }
                            ),
                            in: -10.0...10.0,
                            step: 0.25
                        ) {
                            HStack {
                                Image(systemName: cat.systemImage)
                                    .foregroundStyle(cat.color)
                                    .frame(width: 24)
                                Text(cat.displayName)
                                Spacer()
                                Text((deltas[cat] ?? 0).pointString)
                                    .font(.system(.body, design: .rounded, weight: .semibold))
                                    .foregroundStyle(cat.color)
                            }
                        }
                    }
                }

                Section("Time") {
                    DatePicker("Logged at", selection: $timestamp, displayedComponents: .hourAndMinute)
                }

                Section("Note") {
                    TextField("Add a note…", text: $noteText, axis: .vertical)
                        .lineLimit(1...4)
                }

                Section {
                    Button(role: .destructive) {
                        onDelete()
                        dismiss()
                    } label: {
                        Text("Delete Entry")
                            .frame(maxWidth: .infinity, alignment: .center)
                    }
                }
            }
            .navigationTitle("Edit Entry")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { commit(); onSave(); dismiss() }
                        .bold()
                }
            }
        }
    }

    private var sortedCategories: [PointCategory] {
        deltas.keys.sorted { $0.sortOrder < $1.sortOrder }
    }

    private func commit() {
        switch row {
        case .single(let e):
            e.emoji     = emojiText.isEmpty ? nil : emojiText
            e.label     = labelText.isEmpty ? nil : labelText
            e.note      = noteText.isEmpty  ? nil : noteText
            e.timestamp = timestamp
            if let d = deltas[e.category] { e.delta = d }
        case .meal(let g):
            for e in g {
                e.emoji     = emojiText.isEmpty ? nil : emojiText
                e.label     = labelText
                e.timestamp = timestamp
                if let d = deltas[e.category] { e.delta = d }
            }
            g.first?.note = noteText.isEmpty ? nil : noteText
        }
    }
}
