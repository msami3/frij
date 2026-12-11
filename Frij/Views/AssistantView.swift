import SwiftUI
import AVFoundation

/// The Assistant tab: one place to talk to Frij about the fridge or the recipe.
/// A conversation lasts until the user says they're done (or taps End), even if
/// they switch tabs in between.
struct AssistantView: View {
    @Environment(AssistantHub.self) private var hub

    var body: some View {
        NavigationStack {
            Group {
                if let conversation = hub.conversation {
                    ConversationView(assistant: conversation)
                        .id(conversation.id)
                } else {
                    AssistantStartView()
                }
            }
            .navigationTitle("Assistant")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if hub.conversation != nil {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("End") { hub.end() }
                    }
                }
            }
        }
    }
}

/// Shown when there's no conversation: start one by talking or typing.
private struct AssistantStartView: View {
    @Environment(AssistantHub.self) private var hub
    @Environment(RecipeSuggester.self) private var kitchen
    @State private var typedText = ""
    @FocusState private var isTyping: Bool

    var body: some View {
        VStack(spacing: 20) {
            Spacer()
            Image(systemName: "bubble.left.and.bubble.right.fill")
                .font(.system(size: 56))
                .foregroundStyle(.tint)
            Text("Talk to Frij")
                .font(.title2.bold())
            Text("Add food to your fridges, fix an item, or get help with a recipe.")
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal)

            if let recipe = kitchen.currentRecipe {
                Button {
                    hub.start(.recipe)
                } label: {
                    Label("Help with \(recipe.name)", systemImage: "fork.knife")
                }
                .buttonStyle(.bordered)
            }

            Spacer()

            Button {
                hub.start(.general)
            } label: {
                Image(systemName: "mic.fill")
                    .font(.title)
                    .frame(width: 72, height: 72)
                    .foregroundStyle(.white)
                    .background(Color.accentColor, in: Circle())
            }
            .accessibilityLabel("Start talking")

            HStack {
                TextField("Or type here", text: $typedText)
                    .textFieldStyle(.roundedBorder)
                    .submitLabel(.send)
                    .focused($isTyping)
                    .onSubmit(sendTyped)
                Button("Send", systemImage: "arrow.up.circle.fill", action: sendTyped)
                    .labelStyle(.iconOnly)
                    .font(.title2)
                    .disabled(typedText.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            .padding(.horizontal)
            .padding(.bottom)
        }
        // Tap anywhere outside the text field to put the keyboard away.
        .contentShape(Rectangle())
        .onTapGesture { isTyping = false }
    }

    private func sendTyped() {
        let text = typedText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        typedText = ""
        hub.start(.general, text: text)
    }
}

private struct ConversationView: View {
    @Environment(AssistantHub.self) private var hub
    let assistant: FoodAssistant
    @State private var recognizer = SpeechRecognizer()
    @State private var speaker: Speaker
    @State private var isSpeaking = false
    /// False while another tab is showing: replies still arrive, but aren't spoken
    /// and the microphone stays off until the user comes back.
    @State private var isVisible = false
    @State private var hasMicAccess = true
    @State private var micError: String?
    @State private var typedText = ""
    /// Keeps the keyboard up between typed messages, like a messaging app.
    @FocusState private var isTyping: Bool

    init(assistant: FoodAssistant) {
        self.assistant = assistant
        _speaker = State(initialValue: Speaker(useCloudVoice: CloudVoice.isEnabled))
    }

    var body: some View {
        VStack(spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 12) {
                        ForEach(assistant.messages) { message in
                            MessageRow(
                                message: message,
                                undo: { assistant.undo(message) },
                                showRecipe: { hub.selectedTab = .food }
                            )
                            .id(message.id)
                        }
                        if assistant.isThinking {
                            HStack {
                                ProgressView()
                                Spacer()
                            }
                            .id("thinking")
                        }
                    }
                    .padding()
                }
                // Like a messaging app: drag the chat down, or tap it, to put the
                // keyboard away. Buttons in the messages still get their taps.
                .scrollDismissesKeyboard(.interactively)
                .onTapGesture { isTyping = false }
                .onChange(of: assistant.messages.count) {
                    withAnimation { proxy.scrollTo(assistant.messages.last?.id, anchor: .bottom) }
                }
            }

            Divider()
            controls
                .padding()

            Label("Processed by Google Gemini", systemImage: "cloud")
            .font(.caption2)
            .foregroundStyle(.secondary)
            .padding(.bottom, speaker.hasNaturalVoice ? 8 : 4)

            if !speaker.hasNaturalVoice {
                // Apps can't download voices themselves, so point the user to Settings.
                Text("For a more natural voice, download an Enhanced or Premium voice in Settings › Accessibility › Spoken Content › Voices.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal)
                    .padding(.bottom, 8)
            }
        }
        .onAppear { isVisible = true }
        .task { await begin() }
        .onDisappear(perform: pause)
    }

    private var controls: some View {
        VStack(spacing: 12) {
            if let message = micError ?? recognizer.errorMessage {
                Text(message)
                    .font(.footnote)
                    .foregroundStyle(.red)
            } else if !hasMicAccess {
                Text("Allow microphone and speech recognition in Settings to talk, or type below.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            } else {
                Text(statusText)
                    .font(.callout)
                    .foregroundStyle(recognizer.isListening ? .primary : .secondary)
                    .lineLimit(2)
                    .frame(minHeight: 44)
            }

            if hasMicAccess {
                Button(action: micTapped) {
                    Image(systemName: recognizer.isListening ? "stop.fill" : "mic.fill")
                        .font(.title)
                        .frame(width: 72, height: 72)
                        .foregroundStyle(.white)
                        .background(recognizer.isListening ? Color.red : Color.accentColor, in: Circle())
                        .symbolEffect(.pulse, isActive: recognizer.isListening)
                }
                .disabled(assistant.isThinking)
                .accessibilityLabel(recognizer.isListening ? "Stop listening" : "Talk")
            }

            HStack {
                TextField("Or type here", text: $typedText)
                    .textFieldStyle(.roundedBorder)
                    .submitLabel(.send)
                    .focused($isTyping)
                    .onSubmit(sendTyped)
                Button("Send", systemImage: "arrow.up.circle.fill", action: sendTyped)
                    .labelStyle(.iconOnly)
                    .font(.title2)
                    .disabled(typedText.trimmingCharacters(in: .whitespaces).isEmpty || assistant.isThinking)
            }
        }
    }

    private var statusText: String {
        if recognizer.isListening {
            return recognizer.transcript.isEmpty ? "Listening…" : recognizer.transcript
        }
        if assistant.isThinking { return "Thinking…" }
        if isSpeaking { return "" }
        return "Tap the mic to talk"
    }

    // MARK: - Conversation loop

    private func begin() async {
        recognizer.onUtterance = { text in
            Task { await handle(text) }
        }
        hasMicAccess = await SpeechRecognizer.requestPermissions()
        // Coming back from another tab: carry on where it left off, without
        // greeting again or switching the microphone on by surprise.
        guard !assistant.hasStarted else { return }

        assistant.start()
        // Set the audio route before the greeting, so the first line and every reply
        // after it go to the same place (headphones if connected).
        try? ConversationAudio.activate()
        if let text = hub.takePendingText() {
            // Started by typing: answer that instead of speaking the greeting, and
            // keep the keyboard up for the next message.
            isTyping = true
            await handle(text, typed: true)
        } else {
            await say(assistant.greeting)
            listen()
        }
    }

    /// `typed` is true when the user typed rather than spoke: the reply is still
    /// spoken, but the microphone stays off so it doesn't listen while they type.
    private func handle(_ text: String, typed: Bool = false) async {
        // No filler like "Got it" while waiting: replies often open with the same
        // words, so the assistant ended up saying them twice. "Thinking…" shows instead.
        guard let reply = await assistant.send(text) else {
            // The user said they're done: close the conversation.
            pause()
            hub.end()
            return
        }
        await say(reply)
        // Keep a spoken conversation going hands-free. The recognizer stops by
        // itself if the user doesn't say anything.
        if !typed { listen() }
    }

    private func say(_ text: String) async {
        await say(await speaker.prepare(text))
    }

    private func say(_ speech: Speaker.PreparedSpeech) async {
        guard isVisible else { return }
        isSpeaking = true
        await speaker.play(speech)
        isSpeaking = false
    }

    private func listen() {
        guard isVisible, hasMicAccess, !recognizer.isListening else { return }
        do {
            micError = nil
            try recognizer.start()
        } catch {
            micError = "Couldn't start the microphone: \(error.localizedDescription)"
        }
    }

    private func micTapped() {
        if recognizer.isListening {
            recognizer.finish()
        } else {
            speaker.stop()
            isTyping = false
            listen()
        }
    }

    private func sendTyped() {
        let text = typedText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !assistant.isThinking else { return }
        typedText = ""
        recognizer.cancel()
        speaker.stop()
        // Return ends editing, which would hide the keyboard; bring it back.
        isTyping = true
        Task { await handle(text, typed: true) }
    }

    /// Stops listening and speaking when the user leaves (another tab, or the
    /// conversation ended). The conversation itself carries on.
    private func pause() {
        isVisible = false
        recognizer.cancel()
        speaker.stop()
        ConversationAudio.deactivate()
    }
}

private struct MessageRow: View {
    let message: FoodAssistant.Message
    let undo: () -> Void
    let showRecipe: () -> Void

    var body: some View {
        switch message.kind {
        case .user(let text):
            HStack {
                Spacer(minLength: 48)
                Text(text)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .foregroundStyle(.white)
                    .background(Color.accentColor, in: RoundedRectangle(cornerRadius: 18))
            }
        case .assistant(let text):
            HStack {
                Text(text)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 18))
                Spacer(minLength: 48)
            }
        case let .added(name, date, isFrozen, fridgeName, itemID):
            HStack(spacing: 12) {
                Image(systemName: itemID == nil ? "arrow.uturn.backward.circle" : "checkmark.circle.fill")
                    .font(.title2)
                    .foregroundStyle(itemID == nil ? Color.secondary : Color.green)
                VStack(alignment: .leading, spacing: 2) {
                    ItemName(name: name, isFrozen: isFrozen)
                        .strikethrough(itemID == nil)
                    Text(itemID == nil ? "Removed" : detail(date: date, fridgeName: fridgeName))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if itemID != nil {
                    Button("Undo", action: undo)
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                }
            }
            .padding(12)
            .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 14))
        case let .edited(name, date, isFrozen):
            HStack(spacing: 12) {
                Image(systemName: "pencil.circle.fill")
                    .font(.title2)
                    .foregroundStyle(.tint)
                VStack(alignment: .leading, spacing: 2) {
                    ItemName(name: name, isFrozen: isFrozen)
                    Text(date.map { "Updated · expires \($0.formatted(date: .abbreviated, time: .omitted))" } ?? "Updated")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }
            .padding(12)
            .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 14))
        case .recipeUpdated(let name):
            HStack(spacing: 12) {
                Image(systemName: "fork.knife.circle.fill")
                    .font(.title2)
                    .foregroundStyle(.tint)
                VStack(alignment: .leading, spacing: 2) {
                    Text(name)
                        .font(.headline)
                    Text("Recipe updated")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("View", action: showRecipe)
                    .buttonStyle(.bordered)
                    .controlSize(.small)
            }
            .padding(12)
            .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 14))
        }
    }

    private func detail(date: Date?, fridgeName: String?) -> String {
        let when = date.map { "Expires \($0.formatted(date: .abbreviated, time: .omitted))" } ?? "Added to Other"
        return fridgeName.map { "\(when) · \($0)" } ?? when
    }
}

/// An item's name on a chat card, with a snowflake when it's frozen.
private struct ItemName: View {
    let name: String
    let isFrozen: Bool

    var body: some View {
        HStack(spacing: 4) {
            Text(name)
                .font(.headline)
            if isFrozen {
                Image(systemName: "snowflake")
                    .font(.caption)
                    .foregroundStyle(.cyan)
                    .accessibilityLabel("Frozen")
            }
        }
    }
}
