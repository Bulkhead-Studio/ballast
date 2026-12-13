// ChatGPTSettingsSection — Explicit sign-in, disclosure, model selection and disconnection.
// INVARIANT: Invalid custom client settings fail closed; default builds use OpenAI's OSS sign-in flow.
// WHY: The user authorizes account usage separately from permissions to run Ballast tools.
import SwiftUI

struct ChatGPTSettingsSection: View {
    let client: ChatGPTClient
    @State private var consent = false
    @State private var freshSignIn = false
    @State private var welcome = false
    @State private var message: String?
    @AppStorage("ballast.chatgpt.welcome") private var welcomed = false

    var body: some View {
        Section {
            if !client.isConfigured {
                Label("ChatGPT isn’t configured in this build.", systemImage: "info.circle")
            } else if let account = client.accountLabel {
                Text(account).privacySensitive()
                if let selected = client.model, !client.models.isEmpty {
                    Picker("Model", selection: Binding(get: { selected }, set: { slug in
                        do { try client.selectModel(slug) } catch { message = error.localizedDescription }
                    })) {
                        ForEach(client.models) { Text($0.display_name).tag($0.slug) }
                    }.disabled(client.busy)
                } else {
                    Button("Load models") { perform { try await client.refreshModels() } }.disabled(client.busy)
                }
                Link("Manage usage", destination: URL(string: "https://chatgpt.com/settings/usage")!)
                Button("Disconnect ChatGPT", role: .destructive) { perform { try await client.disconnect() } }
            } else {
                Button("Continue with ChatGPT") {
                    freshSignIn = false
                    consent = true
                }.disabled(client.busy)
                if client.hasSavedRegistration {
                    Button("Use a different ChatGPT account") {
                        freshSignIn = true
                        consent = true
                    }.disabled(client.busy)
                }
            }
            if client.busy {
                Button("Cancel", role: .cancel) { client.cancel() }
            }
            if let message { Text(message).font(.footnote).foregroundStyle(.secondary) }
        } header: {
            Text(client.isSignedIn ? "Using ChatGPT plan" : "ChatGPT")
        } footer: {
            if client.isConfigured {
                Text("Eligible requests use your ChatGPT plan or available credits. OpenAI processes the prompt and results from tools you allow.")
            } else {
                Text("This requires an approved iOS sign-in client with plan access. You can use another provider or an external agent.")
            }
        }
        .alert("Use your ChatGPT plan?", isPresented: $consent) {
            Button("Cancel", role: .cancel) {}
            Button("Continue with ChatGPT") {
                let fresh = freshSignIn
                perform {
                    try await client.signIn(freshRegistration: fresh)
                    if !welcomed { welcome = true }
                }
            }
        } message: {
            Text("OpenAI receives your prompts and permitted tool results. Eligible requests use your plan or credits. You can disconnect at any time.")
        }
        .alert("You’re using your ChatGPT plan", isPresented: $welcome) {
            Button("Got it") { welcomed = true }
        } message: {
            Text("Manage Ballast usage in ChatGPT settings.")
        }
    }

    private func perform(_ work: @escaping @MainActor () async throws -> Void) {
        message = nil
        Task {
            do { try await work() }
            catch is CancellationError { return }
            catch { message = error.localizedDescription }
        }
    }
}
