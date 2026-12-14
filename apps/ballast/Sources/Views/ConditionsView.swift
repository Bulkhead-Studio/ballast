// ConditionsView — Lightweight medical conditions & active episode tracking (e.g., asthma, migraines, allergies).
// INVARIANT: Stored exclusively in Ballast's private iCloud container and synced to Ballast MCP.
// WHY: Replaces generic habit journaling with high-signal health episode status that actually informs training & recovery.

import SwiftUI
import BulkheadUI
import BulkheadHealth

struct MedicalConditionsCard: View {
    let state: BallastAppState
    @Environment(\.colorScheme) private var scheme
    @State private var showingManager = false
    @State private var loggingCondition: HealthCondition?

    private var conditions: [HealthCondition] {
        state.conditionsSnapshot.conditions
    }

    var body: some View {
        let seafoam = BallastTheme.seafoam(for: scheme)
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("Medical Conditions", systemImage: "cross.case.fill")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                Spacer()
                Button("Manage") { showingManager = true }
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(seafoam)
            }

            if conditions.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Track conditions like asthma, migraines, or allergies and flag active episodes.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    Button("Add Condition", systemImage: "plus.circle.fill") {
                        showingManager = true
                    }
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(seafoam)
                }
            } else {
                ForEach(conditions) { condition in
                    conditionRow(condition)
                }
            }
        }
        .ballastCard(cornerRadius: 20, padding: 16)
        .sheet(isPresented: $showingManager) {
            ConditionsManagerSheet(state: state)
        }
        .sheet(item: $loggingCondition) { condition in
            ConditionEpisodeSheet(state: state, condition: condition)
        }
    }

    private func conditionRow(_ condition: HealthCondition) -> some View {
        let active = condition.activeEpisode
        let seafoam = BallastTheme.seafoam(for: scheme)
        let activeTint = BallastTheme.coral(for: scheme)
        return Button {
            loggingCondition = condition
        } label: {
            HStack(spacing: 12) {
                Image(systemName: condition.kind.symbolName)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(active != nil ? activeTint : seafoam)
                    .frame(width: 34, height: 34)
                    .background((active != nil ? activeTint : seafoam).opacity(0.14), in: .circle)

                VStack(alignment: .leading, spacing: 2) {
                    Text(condition.name)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    if let active {
                        let days = max(1, Calendar.current.dateComponents([.day], from: active.startedAt, to: .now).day.map { $0 + 1 } ?? 1)
                        Text("Mid-episode · Day \(days) · \(active.severity.displayName)")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(activeTint)
                    } else if let last = condition.episodes.first?.endedAt {
                        Text("Clear · Last ended \(last.formatted(date: .abbreviated, time: .omitted))")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else {
                        Text(condition.kind.displayName + " · Clear")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                Spacer(minLength: 4)

                Text(active != nil ? "Active" : "Clear")
                    .font(.caption.weight(.bold))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(
                        (active != nil ? activeTint : seafoam).opacity(0.15),
                        in: Capsule()
                    )
                    .foregroundStyle(active != nil ? activeTint : seafoam)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

struct ActiveConditionBanner: View {
    let conditions: [HealthCondition]
    let onTap: () -> Void

    var body: some View {
        if !conditions.isEmpty {
            let names = conditions.map(\.name).joined(separator: ", ")
            Button(action: onTap) {
                HStack(spacing: 12) {
                    Image(systemName: "cross.case.fill")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.orange)
                        .frame(width: 34, height: 34)
                        .background(Color.orange.opacity(0.16), in: .circle)

                    VStack(alignment: .leading, spacing: 2) {
                        Text("Mid-episode")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.primary)
                        Text(names)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.caption.bold())
                        .foregroundStyle(.tertiary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .ballastCard(cornerRadius: 18, padding: 14)
        }
    }
}

struct ConditionsManagerSheet: View {
    let state: BallastAppState
    @Environment(\.dismiss) private var dismiss
    @State private var newName = ""
    @State private var newKind: HealthConditionKind = .chronic
    @State private var newNotes = ""
    @State private var saving = false
    @State private var error: String?
    @State private var selectedCondition: HealthCondition?

    var body: some View {
        NavigationStack {
            List {
                if !state.conditionsSnapshot.conditions.isEmpty {
                    Section("Tracked") {
                        ForEach(state.conditionsSnapshot.conditions) { item in
                            Button {
                                selectedCondition = item
                            } label: {
                                HStack {
                                    Label(item.name, systemImage: item.kind.symbolName)
                                    Spacer()
                                    Text(item.isActiveEpisode ? "Mid-episode" : "Clear")
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(item.isActiveEpisode ? .orange : .secondary)
                                }
                            }
                            .foregroundStyle(.primary)
                        }
                        .onDelete { offsets in
                            let targets = offsets.map { state.conditionsSnapshot.conditions[$0].id }
                            Task {
                                for id in targets { try? await state.deleteCondition(id: id) }
                            }
                        }
                    }
                }

                let existingNames = Set(state.conditionsSnapshot.conditions.map { $0.name.lowercased() })
                let availablePresets = HealthCondition.commonPresets.filter { !existingNames.contains($0.name.lowercased()) }
                if !availablePresets.isEmpty {
                    Section("Quick Add") {
                        ForEach(availablePresets, id: \.name) { preset in
                            Button {
                                addCondition(name: preset.name, kind: preset.kind, notes: nil)
                            } label: {
                                Label(preset.name, systemImage: "plus.circle")
                            }
                            .disabled(saving)
                        }
                    }
                }

                Section("Add Custom") {
                    TextField("Condition or allergy name", text: $newName)
                    Picker("Type", selection: $newKind) {
                        ForEach(HealthConditionKind.allCases, id: \.self) { kind in
                            Text(kind.displayName).tag(kind)
                        }
                    }
                    TextField("Notes (optional)", text: $newNotes)
                    Button("Add") {
                        addCondition(name: newName, kind: newKind, notes: newNotes)
                    }
                    .disabled(saving || newName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }

                if let error {
                    Text(error).foregroundStyle(.red).font(.footnote)
                }
            }
            .navigationTitle("Medical Conditions")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .sheet(item: $selectedCondition) { condition in
                ConditionEpisodeSheet(state: state, condition: condition)
            }
        }
    }

    private func addCondition(name: String, kind: HealthConditionKind, notes: String?) {
        saving = true
        error = nil
        Task {
            defer { saving = false }
            do {
                try await state.upsertCondition(name: name, kind: kind, notes: notes)
                if name == newName {
                    newName = ""
                    newNotes = ""
                }
            } catch {
                self.error = error.localizedDescription
            }
        }
    }
}

struct ConditionEpisodeSheet: View {
    let state: BallastAppState
    let condition: HealthCondition
    @Environment(\.dismiss) private var dismiss
    @State private var isMidEpisode: Bool
    @State private var severity: EpisodeSeverity
    @State private var notes: String
    @State private var saving = false
    @State private var error: String?

    init(state: BallastAppState, condition: HealthCondition) {
        self.state = state
        self.condition = condition
        _isMidEpisode = State(initialValue: condition.isActiveEpisode)
        _severity = State(initialValue: condition.activeEpisode?.severity ?? .moderate)
        _notes = State(initialValue: condition.activeEpisode?.notes ?? "")
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Toggle("Mid-episode right now", isOn: $isMidEpisode)
                    if isMidEpisode {
                        Picker("Severity", selection: $severity) {
                            ForEach(EpisodeSeverity.allCases, id: \.self) { level in
                                Text(level.displayName).tag(level)
                            }
                        }
                    }
                    TextField("Episode notes (triggers, location, treatment…)", text: $notes, axis: .vertical)
                        .lineLimit(2...5)
                } header: {
                    Text("Current Status")
                }

                if !condition.episodes.isEmpty {
                    Section("Episode History") {
                        ForEach(condition.episodes.prefix(10)) { ep in
                            VStack(alignment: .leading, spacing: 3) {
                                HStack {
                                    Text(ep.startedAt.formatted(date: .abbreviated, time: .omitted))
                                        .font(.subheadline.weight(.medium))
                                    if let end = ep.endedAt {
                                        Text("– \(end.formatted(date: .abbreviated, time: .omitted))")
                                            .font(.subheadline)
                                            .foregroundStyle(.secondary)
                                    } else {
                                        Text("· Ongoing")
                                            .font(.caption.weight(.semibold))
                                            .foregroundStyle(.orange)
                                    }
                                    Spacer()
                                    Text(ep.severity.displayName)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                if let note = ep.notes, !note.isEmpty {
                                    Text(note).font(.caption).foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                }

                if let error {
                    Text(error).foregroundStyle(.red).font(.footnote)
                }
            }
            .navigationTitle(condition.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        saving = true
                        Task {
                            defer { saving = false }
                            do {
                                try await state.setConditionEpisode(
                                    conditionID: condition.id,
                                    active: isMidEpisode,
                                    severity: severity,
                                    notes: notes
                                )
                                dismiss()
                            } catch {
                                self.error = error.localizedDescription
                            }
                        }
                    }
                    .disabled(saving)
                }
            }
        }
    }
}
