import RoteCore
import SwiftUI

/// Shows a span of lines at their cue rungs, takes one recitation (speech,
/// typed text or self-grade) and reports per-line results. Used by acquisition
/// windows, the stumble drill and consolidation.
struct RecitationView: View {
    struct Result {
        var lineResults: [Int: LineResult]
        var mode: InputMode
        var attempt: SpeechAttempt?
    }

    let poem: Poem
    /// Lines shown, in order; context lines render in full and are never asked.
    let lines: [CardLine]
    let rungs: [Int: LadderRung]
    /// The lines just before `lines`, shown dimmed in full as the cue; never
    /// asked or graded. When empty, the title is the cue.
    var leadIn: [CardLine] = []
    /// Consolidation runs show the title only until the attempt is in.
    var hideLinesUntilDone = false
    /// What to recite, shown while the lines are hidden.
    var prompt = "Recite the whole poem from memory."
    var allowSelfGrade = true
    @Binding var mode: InputMode
    let onApply: (Result) -> Void

    @State private var speech: SpeechController
    @State private var typed = ""
    @State private var attempt: SpeechAttempt?
    @State private var selfGraded = false
    @State private var selfGrades: [Int: Int] = [:]
    @State private var peeked = false
    @FocusState private var typingFocused: Bool

    private static let selfGradeAccuracy: [Double] = [1.0, 0.8, 0.5]

    init(poem: Poem, lines: [CardLine], rungs: [Int: LadderRung], leadIn: [CardLine] = [], hideLinesUntilDone: Bool = false,
         prompt: String = "Recite the whole poem from memory.",
         allowSelfGrade: Bool = true, mode: Binding<InputMode>, onApply: @escaping (Result) -> Void) {
        self.poem = poem
        self.lines = lines
        self.rungs = rungs
        self.leadIn = leadIn
        self.hideLinesUntilDone = hideLinesUntilDone
        self.prompt = prompt
        self.allowSelfGrade = allowSelfGrade
        self._mode = mode
        self.onApply = onApply
        let asked = lines.filter { !$0.isContext }.map { (order: $0.order, tokens: $0.tokens) }
        _speech = State(initialValue: SpeechController(lines: asked, locale: poem.locale, vocabulary: poem.vocabulary))
    }

    private var asked: [CardLine] { lines.filter { !$0.isContext } }
    private var done: Bool { attempt != nil || selfGraded }

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 6) {
                    if hideLinesUntilDone, !done {
                        Text(poem.title).font(.system(.title2, design: .serif)).italic().foregroundStyle(.secondary)
                        Text(prompt).font(.callout).foregroundStyle(.secondary).padding(.top, 8)
                        if !leadIn.isEmpty { leadInBlock.padding(.top, 12) }
                    } else {
                        if !hideLinesUntilDone || !leadIn.isEmpty { leadInBlock }
                        linesBlock
                    }
                    if mode == .speech, !speech.transcript.isEmpty, attempt == nil {
                        Text(speech.transcript).font(.callout).foregroundStyle(.secondary).padding(.top, 12)
                    }
                }
                .frame(maxWidth: 640, alignment: .leading)
                .padding(24)
            }
            Divider()
            controls.padding(16).frame(maxWidth: .infinity)
        }
        .onChange(of: mode) { _, _ in reset() }
        .onAppear {
            if !allowSelfGrade, mode == .selfGrade { mode = .firstLetterTyping }
            if mode == .speech { Task { await speech.prepare() } }
            #if DEBUG
            if ProcessInfo.processInfo.environment["ROTE_AUTO_RECITED"] != nil, mode == .selfGrade { selfGraded = true }
            if ProcessInfo.processInfo.environment["ROTE_AUTO_SPEAK"] != nil {
                mode = .speech
                Task { await speech.prepare(); await speech.record() }
            }
            #endif
        }
    }

    // MARK: Lines

    /// Expected-word offset of each asked line within the attempt.
    private var firstExpectedByOrder: [Int: Int] {
        var result: [Int: Int] = [:]
        var offset = 0
        for line in lines where !line.isContext {
            result[line.order] = offset
            offset += line.tokens.filter(\.isWord).count
        }
        return result
    }

    @ViewBuilder private var leadInBlock: some View {
        if leadIn.isEmpty {
            Text(poem.title).font(.system(.title3, design: .serif)).italic().foregroundStyle(.secondary).padding(.bottom, 6)
        } else {
            ForEach(leadIn, id: \.order) { line in
                stanzaGap(before: line)
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    Text("\(line.order + 1)")
                        .font(.caption.monospacedDigit()).foregroundStyle(.tertiary)
                        .frame(width: 28, alignment: .trailing)
                    Text(line.text)
                        .font(.system(.title3, design: .serif)).italic(line.isContext)
                        .foregroundStyle(line.isContext ? .tertiary : .secondary)
                }
                .padding(.vertical, 2)
            }
        }
    }

    /// Stanza breaks are drawn when they fall inside the shown span.
    @ViewBuilder private func stanzaGap(before line: CardLine) -> some View {
        let shown = leadIn + lines
        if let i = shown.firstIndex(where: { $0.order == line.order }), i > 0, shown[i - 1].stanzaIndex != line.stanzaIndex {
            Spacer().frame(height: 18)
        }
    }

    private var linesBlock: some View {
        let offsets = firstExpectedByOrder
        return ForEach(lines, id: \.order) { line in
            let firstExpected = offsets[line.order] ?? 0
            stanzaGap(before: line)
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text("\(line.order + 1)")
                    .font(.caption.monospacedDigit()).foregroundStyle(.tertiary)
                    .frame(width: 28, alignment: .trailing)
                if line.isContext {
                    Text(line.text).font(.system(.title3, design: .serif)).italic().foregroundStyle(.tertiary)
                } else if let attempt {
                    DiffLineView(line: line, attempt: attempt, firstExpectedIndex: firstExpected) { attemptToggle($0) }
                } else if done || peeked {
                    Text(line.text).font(.system(.title3, design: .serif))
                } else {
                    cue(for: line)
                }
                if done, !line.isContext, mode == .selfGrade {
                    Spacer()
                    Picker("", selection: Binding(get: { selfGrades[line.order] }, set: { if let g = $0 { mark(line.order, g) } })) {
                        Image(systemName: "checkmark").accessibilityLabel("Right").tag(Int?.some(0))
                        Text("~").accessibilityLabel("Mostly right").tag(Int?.some(1))
                        Image(systemName: "xmark").accessibilityLabel("Wrong").tag(Int?.some(2))
                    }
                    .pickerStyle(.segmented).labelsHidden().frame(width: 120)
                }
            }
            .padding(.vertical, 2)
        }
    }

    @ViewBuilder private func cue(for line: CardLine) -> some View {
        let rung = rungs[line.order] ?? .full
        if rung == .blank {
            Rectangle().fill(.tertiary).frame(height: 1).padding(.top, 14)
        } else {
            Text(CueRenderer.render(line, rung: rung)).font(.system(.title3, design: .serif))
        }
    }

    private func attemptToggle(_ expectedIndex: Int) {
        attempt?.toggleCorrection(expectedIndex: expectedIndex)
    }

    // MARK: Controls

    @ViewBuilder private var controls: some View {
        VStack(spacing: 12) {
            if !done {
                Picker("Mode", selection: $mode) {
                    Text("Speak").tag(InputMode.speech)
                    Text("Type").tag(InputMode.firstLetterTyping)
                    if allowSelfGrade { Text("Self-grade").tag(InputMode.selfGrade) }
                }
                .pickerStyle(.segmented).labelsHidden().frame(maxWidth: 360)
            }
            if done {
                HStack {
                    if let attempt {
                        Text(String(format: "%.0f%% · %d errors · %d extra", attempt.accuracy * 100, attempt.errors, attempt.alignment.insertions))
                            .font(.caption).foregroundStyle(.secondary)
                    } else if peeked {
                        Text("Peeked: no rung steps down this time").font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Try again") { reset() }.keyboardShortcut("r", modifiers: [])
                    // Self-grade moves on once every line is marked; this is the
                    // shortcut for the unmarked ones. Speech and typing keep a
                    // separate step so a misheard word can be corrected first.
                    Button(attempt != nil ? "Apply" : asked.count == 1 ? "Correct" : selfGrades.isEmpty ? "All correct" : "Rest correct") { apply() }
                        .buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
                }
            } else {
                switch mode {
                case .speech: speechControls
                case .firstLetterTyping: typingControls
                case .selfGrade:
                    HStack {
                        peekButton
                        Spacer()
                        Button("I've recited it") { selfGraded = true }
                            .buttonStyle(.borderedProminent).keyboardShortcut(.space, modifiers: [])
                    }
                }
            }
        }
    }

    private var peekButton: some View {
        Button { peeked = true } label: { Label(peeked ? "Peeking" : "Peek", systemImage: "eye") }
            .disabled(peeked || hideLinesUntilDone)
            .keyboardShortcut("p", modifiers: [])
    }

    @ViewBuilder private var speechControls: some View {
        HStack(spacing: 12) {
            switch speech.status {
            case .unavailable(let message):
                Text(message).font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Type instead") { mode = .firstLetterTyping }
            case .preparing:
                ProgressView().controlSize(.small)
                Text("Preparing speech…").font(.caption).foregroundStyle(.secondary)
                Spacer()
            default:
                peekButton
                Spacer()
                Button {
                    speech.toggle()
                } label: {
                    Label(speech.isRecording ? "Stop" : "Record", systemImage: speech.isRecording ? "stop.circle.fill" : "mic.circle.fill")
                }
                .buttonStyle(.borderedProminent)
                .tint(speech.isRecording ? .red : .accentColor)
                .disabled(speech.status == .idle)
                .keyboardShortcut("r", modifiers: [])
            }
        }
        .onChange(of: speech.status) { _, status in
            if status == .finished, let a = speech.attempt {
                attempt = a
                #if DEBUG
                if ProcessInfo.processInfo.environment["ROTE_AUTO_APPLY"] != nil { apply() }
                #endif
            }
        }
    }

    @ViewBuilder private var typingControls: some View {
        VStack(spacing: 8) {
            TextEditor(text: $typed)
                .font(.system(.body, design: .serif))
                .frame(minHeight: 60, maxHeight: 140)
                .focused($typingFocused)
                .autocorrectionDisabled()
                .overlay(alignment: .topLeading) {
                    if typed.isEmpty {
                        Text("Type the lines from memory").foregroundStyle(.tertiary).padding(8).allowsHitTesting(false)
                    }
                }
            HStack {
                peekButton
                Spacer()
                Button("Check") {
                    attempt = SpeechAttempt(lines: asked.map { ($0.order, $0.tokens) }, transcript: typed, locale: poem.locale)
                }
                .buttonStyle(.borderedProminent)
                .disabled(typed.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .keyboardShortcut(.return, modifiers: .command)
            }
        }
        .onAppear { typingFocused = true }
    }

    /// Records a self-grade; marking the last line applies the result.
    private func mark(_ order: Int, _ grade: Int) {
        selfGrades[order] = grade
        if asked.allSatisfy({ selfGrades[$0.order] != nil }) { apply() }
    }

    private func apply() {
        var results: [Int: LineResult] = [:]
        if let attempt {
            for line in attempt.perLine() {
                results[line.lineOrder] = LineResult(accuracy: line.accuracy, hintUsed: peeked)
            }
        } else {
            for line in asked {
                let g = selfGrades[line.order] ?? 0
                results[line.order] = LineResult(accuracy: Self.selfGradeAccuracy[g], hintUsed: peeked)
            }
        }
        let mode: InputMode = attempt == nil ? .selfGrade : (self.mode == .speech ? .speech : .firstLetterTyping)
        onApply(Result(lineResults: results, mode: mode, attempt: attempt))
    }

    private func reset() {
        attempt = nil
        selfGraded = false
        selfGrades = [:]
        peeked = false
        typed = ""
        if mode == .speech { Task { await speech.prepare() } }
        if mode == .firstLetterTyping { typingFocused = true }
    }
}
