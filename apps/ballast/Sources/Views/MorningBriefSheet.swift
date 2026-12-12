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

    private var quickPrompts: [String] {
        var questions: [String] = []
        if state.features.training {
            questions.append("What is planned for my next session?")
            questions.append("How did the last session compare with the plan?")
        }
        if state.features.nutrition == .points {
            questions.append("How do I estimate portions in a mixed meal?")
        }
        if state.features.recovery && state.config.aiMode != .chatGPT {
            questions.append("Which readings affected my recovery today?")
            if state.config.scopes.journal { questions.append("How do my habits relate to my sleep?") }
        }
        return questions
    }

    var body: some View {
        NavigationStack {
            Form {
                if state.features.recovery, let brief = state.morningBrief {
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
                if state.inAppAgentEnabled {
                    if let review = state.lastReview {
                        Section("Latest workout · \(review.backend.rawValue)") { Text(review.answer) }
                    }
                    Section {
                    HStack {
                        TextField("Ask a question", text: $question)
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
                    if state.config.aiMode == .chatGPT {
                        Text("Using ChatGPT plan")
                        Link("Manage usage", destination: URL(string: "https://chatgpt.com/settings/usage")!)
                    }
                    Text("Questions and answers clear when you close this sheet.")
                }

                if !quickPrompts.isEmpty { Section("Suggestions") {
                    ForEach(quickPrompts, id: \.self) { prompt in
                        Button(prompt) {
                            question = prompt
                            runAsk()
                        }
                        .font(.subheadline)
                    }
                } }

                if let answer {
                    Section("Answer · \(answer.backend.rawValue)") {
                        Text(answer.answer)
                            .font(.subheadline)
                    }
                }
                }
            }
            .onDisappear { state.assistantTask?.cancel() }
            .navigationTitle(state.inAppAgentEnabled ? "Ask Ballast" : "Morning Brief")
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
