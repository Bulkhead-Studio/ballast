// ExerciseDetail — Movement reference from the picker, prescription and workout.
// INVARIANT: Charts use completed comparable work only. Media is always optional.
// WHY: Inspect the movement without losing the active set or importing a whole catalogue.

import SwiftUI
import Charts
import BulkheadHealth
import UniformTypeIdentifiers

struct ExerciseDetail: View {
    let exercise: StrengthExercise
    let library: StrengthLibrary
    let calendar: TrainingCalendar
    var excluding: UUID?
    var add: (() -> Void)?
    @State private var clip: ExerciseArt.Clip?
    @State private var preview: ExerciseArt.Clip?
    @State private var pose = "start"
    @State private var local = false
    @State private var importing = false
    @State private var removing = false
    @State private var error: String?
    @State private var busy = false
    @State private var playing = false
    @Environment(\.scenePhase) private var phase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var id: String { exercise.variantID ?? "" }
    private var twoPoses: Bool {
        !local && preview == nil && !["plank", "bench.db", "squat.split"].contains(id) &&
        StrengthLibrary.standard.contains(where: { $0.id == id })
    }

    var body: some View {
        let sessions = calendar.comparableWork(for: exercise, excluding: excluding)
        List {
            Section {
                VStack(spacing: 10) {
                    if let media = preview ?? clip {
                        if let first = media.frames.first {
                            Image(decorative: first, scale: 1).resizable().scaledToFit()
                                .frame(maxWidth: .infinity, maxHeight: 290)
                                .opacity(playing && phase == .active ? 0 : 1)
                                .overlay {
                                    if playing && phase == .active { AnimatedExercise(clip: media).id(media.id) }
                                }
                        }
                        if media.frames.count > 1 {
                            Button(playing ? "Pause" : "Play", systemImage: playing ? "pause.fill" : "play.fill") {
                                playing.toggle()
                            }.buttonStyle(.bordered)
                        } else if twoPoses {
                            Picker("Position", selection: $pose) {
                                Text("Start").tag("start")
                                Text("End").tag("end")
                            }.pickerStyle(.segmented).frame(maxWidth: 230)
                        }
                    } else if let kind = Equipment(exercise, in: library) {
                        TrainEquipmentGlyph(kind: kind, width: 65).padding().foregroundStyle(.secondary)
                    }
                    if preview != nil {
                        HStack {
                            Button("Cancel") { preview = nil; playing = false }
                            Button("Save on iPhone") { update(preview) }.buttonStyle(.borderedProminent)
                        }.buttonStyle(.bordered)
                    }
                }
                .frame(maxWidth: .infinity)
                .listRowInsets(EdgeInsets(top: 12, leading: 12, bottom: 12, trailing: 12))
                if let variant = library.variant(id) {
                    LabeledContent(variant.kind.rawValue.capitalized, value: tracking(variant))
                    if !variant.primaryMuscles.isEmpty {
                        LabeledContent("Primary Muscles", value: variant.primaryMuscles.map(\.displayName).joined(separator: ", "))
                    }
                    if !variant.secondaryMuscles.isEmpty {
                        LabeledContent("Secondary", value: variant.secondaryMuscles.map(\.displayName).joined(separator: ", "))
                    }
                }
                if let bestOneRM = bestEstimatedOneRM(sessions) {
                    LabeledContent("Est. 1RM", value: "\(bestOneRM.formatted(.number.precision(.fractionLength(0...1)))) \(exercise.unit)")
                }
                if let station = library.station(exercise.stationID) {
                    LabeledContent(station.gym, value: station.name)
                }
                if let add { Button("Add to Workout", systemImage: "plus", action: add) }
            } footer: {
                if preview != nil { Text("This picture stays on this iPhone. Only use media you have permission to use.") }
            }
            if let last = sessions.first, let first = last.first {
                Section {
                    ForEach(last) { item in
                        LabeledContent("Set \(item.round)", value: item.performance?.label(item.exercise, library) ?? "Skipped")
                    }
                } header: {
                    HStack { Text("Last time"); Spacer(); Text(first.at, style: .date) }
                }
                history(sessions)
            } else {
                Section { Text("No comparable sets yet.").foregroundStyle(.secondary) }
            }
        }
        .navigationTitle(exercise.name).navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if library.variant(id) != nil {
                Menu("Exercise Media", systemImage: "ellipsis") {
                    Button("Choose Image or GIF", systemImage: "photo") { importing = true }
                    if local { Button("Remove My Image", systemImage: "trash", role: .destructive) { removing = true } }
                }.disabled(preview != nil)
            }
        }
        .confirmationDialog("Remove your local image?", isPresented: $removing) {
            Button("Remove", role: .destructive) { update(nil) }
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.jpeg, .png, .heic, .gif, .webP]) { result in
            busy = true
            Task {
                defer { busy = false }
                do {
                    preview = try await ExerciseArt.shared.prepare(result.get())
                    playing = !reduceMotion && (preview?.frames.count ?? 0) > 1
                } catch { self.error = error.localizedDescription }
            }
        }
        .disabled(busy)
        .task(id: pose) { await reload() }
        .alert("Couldn’t Update Picture", isPresented: Binding(get: { error != nil }, set: { _ in error = nil })) {
            Button("OK", role: .cancel) {}
        } message: { Text(error ?? "") }
    }

    private func tracking(_ variant: LiftVariant) -> String {
        var parts = [exercise.basis(library), variant.measure == .seconds ? "seconds" : "reps"]
        if variant.measure == .eachSide { parts.append("per side") }
        return parts.filter { !$0.isEmpty }.joined(separator: " · ")
    }

    private func bestEstimatedOneRM(_ sessions: [[LiftRow]]) -> Double? {
        guard let variant = library.variant(id),
              variant.kind != .bodyweight,
              variant.kind != .assistance,
              variant.measure != .seconds else { return nil }
        return sessions.flatMap { $0 }
            .compactMap(\.performance)
            .flatMap(\.segments)
            .compactMap { seg -> Double? in
                guard let load = seg.load else { return nil }
                return MuscleVolumeEngine.estimatedOneRM(load: load, reps: seg.count)
            }
            .max()
    }

    private struct Sample: Identifiable {
        let id: UUID
        let date: Date
        let value: Double
    }

    @ViewBuilder private func history(_ sessions: [[LiftRow]]) -> some View {
        let weight = library.variant(id)?.kind != .bodyweight
        let data: [Sample] = sessions.reversed().compactMap { rows in
            guard let first = rows.first else { return nil }
            let segments = rows.compactMap(\.performance).flatMap(\.segments).filter { $0.count > 0 }
            guard let value = segments.compactMap({ weight ? $0.load : Double($0.count) }).max() else { return nil }
            return Sample(id: first.id, date: first.at, value: value)
        }
        if data.count > 1 {
            let title = weight ? "Highest load · \(exercise.unit) \(exercise.basis(library))"
                : (exercise.seconds == nil ? "Most reps" : "Longest hold · sec")
            Section(title) {
                Chart(data) { item in
                    LineMark(x: .value("Date", item.date), y: .value(title, item.value))
                        .symbol(.circle).foregroundStyle(.tint)
                }.frame(height: 142).padding(.vertical, 8)
            }
        }
        Section("History") {
            ForEach(sessions.dropFirst(), id: \.first?.id) { rows in
                if let first = rows.first {
                    DisclosureGroup(first.at.formatted(date: .abbreviated, time: .shortened)) {
                        ForEach(rows) { row in
                            Text(row.performance?.label(row.exercise, library) ?? "Skipped")
                        }
                    }
                }
            }
        }
    }

    private func reload() async {
        local = await ExerciseArt.shared.hasOverride(id)
        let result = await ExerciseArt.shared.load(id, pose: twoPoses ? pose : nil)
        guard !Task.isCancelled else { return }
        clip = result
        playing = !reduceMotion && (result?.frames.count ?? 0) > 1
    }

    private func update(_ candidate: ExerciseArt.Clip?) {
        busy = true
        Task {
            defer { busy = false }
            do {
                if let candidate { try await ExerciseArt.shared.save(candidate, for: id) }
                else { try await ExerciseArt.shared.remove(id) }
                preview = nil
                await reload()
            } catch { self.error = error.localizedDescription }
        }
    }
}

// Core Animation owns playback. The view leaves the hierarchy as soon as it is paused.
private struct AnimatedExercise: UIViewRepresentable {
    let clip: ExerciseArt.Clip
    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.layer.contentsGravity = .resizeAspect
        let animation = CAKeyframeAnimation(keyPath: "contents")
        animation.values = clip.frames
        animation.duration = clip.durations.reduce(0, +)
        var start = 0.0
        animation.keyTimes = clip.durations.map { delay in
            defer { start += delay }
            return NSNumber(value: start / animation.duration)
        }
        animation.calculationMode = .discrete
        animation.repeatCount = .infinity
        view.layer.add(animation, forKey: "exercise")
        return view
    }
    func updateUIView(_ view: UIView, context: Context) {}
}

extension SetPerformance {
    func label(_ exercise: StrengthExercise, _ library: StrengthLibrary) -> String {
        var parts = segments.map { segment in
            var text = segment.side.map { $0 == .left ? "L " : "R " } ?? ""
            if let amount = segment.load { text += exercise.weight(amount, library) + " × " }
            text += "\(segment.count)" + (exercise.seconds == nil ? " reps" : " sec")
            if segment.partials > 0 { text += " + \(segment.partials) partial" }
            if segment.misses > 0 { text += " · \(segment.misses) missed" }
            return text
        }
        switch effort {
        case .rir(let n): parts.append("\(n.formatted()) RIR")
        case .rpe(let n): parts.append("RPE \(n.formatted())")
        case nil: break
        }
        return parts.joined(separator: " · ")
    }
}
