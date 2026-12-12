// MorningBriefSheet — Read the full brief and ask a single follow-up.
// INVARIANT: Discard the question and answer on dismissal.
// WHY: Model status and the full explanation belong next to the answer.

import SwiftUI
import BulkheadHealth

struct MorningBriefSheet: View {
    @Bindable var state: BallastAppState
    @Environment(\.dismiss) private var dismiss
    @State private var question = ""
    @State private var answer: BallastEphemeralAnswer?
    @State private var isThinking = false

    private let quickPrompts = [
        "Why is my recovery what it is today?",
        "How hard should I train today?",
        "Which journal habits hurt my HRV most?"
    ]

    var body: some View {
        NavigationStack {
            Form {
                if let brief = state.morningBrief {
                    Section {
                        Text(brief.headline).font(.headline)
                        Text(brief.focusAction)
                        if let caution = brief.caution {
                            Label(caution, systemImage: "exclamationmark.triangle")
                        }
                    } footer: {
                        Text(brief.backend.rawValue)
                    }
                }
                Section {
                    HStack {
                        TextField("Recovery, sleep or habits", text: $question)
                            .submitLabel(.send)
                            .onSubmit { runAsk() }
                        Button {
                            runAsk()
                        } label: {
                            Image(systemName: isThinking ? "hourglass" : "arrow.up.circle.fill")
                                .font(.title3)
                        }
                        .accessibilityLabel("Ask Ballast")
                        .disabled(isThinking || question.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                } header: {
                    Text("Ask Ballast")
                } footer: {
                    Text("Questions and answers clear when you close this sheet.")
                }

                Section("Suggestions") {
                    ForEach(quickPrompts, id: \.self) { prompt in
                        Button(prompt) {
                            question = prompt
                            runAsk()
                        }
                        .font(.subheadline)
                    }
                }

                if let answer {
                    Section("Answer · \(answer.backend.rawValue)") {
                        Text(answer.answer)
                            .font(.subheadline)
                    }
                }
            }
            .navigationTitle("Morning Brief")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }

    private func runAsk() {
        let q = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty, !isThinking else { return }
        isThinking = true
        Task {
            answer = await state.askBoundedQuestion(q)
            isThinking = false
        }
    }
}
