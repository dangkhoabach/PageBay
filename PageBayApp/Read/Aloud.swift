import AVFoundation
import NaturalLanguage
import Observation
import PageBayCore
import PDFKit
import SwiftUI

/// Reads a document out loud, a sentence at a time, and shows which one.
@MainActor
@Observable
final class Aloud: NSObject {
    static let shared = Aloud()

    struct Sentence: Equatable { let range: NSRange, words: String }

    private(set) var isOn = false
    private(set) var isPaused = false
    private(set) var page = 1
    /// Why nothing is to be heard.
    private(set) var trouble: LocalizedStringKey?
    var speed = UserDefaults.standard.object(forKey: "readerSpeed") as? Double ?? 1 {
        didSet {
            UserDefaults.standard.set(speed, forKey: "readerSpeed")
            if isOn { speak(from: next - 1) }
        }
    }
    static let speeds = [0.8, 1, 1.2, 1.5, 1.8]

    @ObservationIgnored private var paper: Reading.Paper?
    @ObservationIgnored private var sentences: [Sentence] = []
    /// The sentence after the one that is being read.
    @ObservationIgnored private var next = 0
    @ObservationIgnored private var voice: AVSpeechSynthesisVoice?
    @ObservationIgnored private var spoken: AVSpeechUtterance?
    @ObservationIgnored private lazy var synthesizer = {
        let synthesizer = AVSpeechSynthesizer()
        synthesizer.delegate = self
        return synthesizer
    }()

    // MARK: - Commands

    /// From the words that are chosen, or from the top of the page.
    func start() {
        let work = Reading.shared
        guard let paper = work.paper else { return }
        stop()
        (self.paper, trouble, isOn) = (paper, nil, true)
        let chosen = work.reader?.currentSelection, first = chosen?.pages.first
        let page = first.map { paper.document.index(for: $0) + 1 } ?? Stage.shared.page
        let place = first.flatMap { page in chosen.flatMap { $0.numberOfTextRanges(on: page) > 0 ? $0.range(at: 0, on: page).location : nil } } ?? 0
        turn(to: page)
        speak(from: sentences.firstIndex { NSMaxRange($0.range) > place } ?? 0)
    }

    func pause() {
        guard isOn else { return }
        if isPaused { synthesizer.continueSpeaking() } else { synthesizer.pauseSpeaking(at: .word) }
        isPaused.toggle()
    }

    func stop() {
        spoken = nil
        synthesizer.stopSpeaking(at: .immediate)
        (isOn, isPaused, paper, sentences, voice, trouble) = (false, false, nil, [], nil, nil)
    }

    // MARK: - From sentence to sentence

    private func turn(to page: Int) {
        self.page = page
        sentences = Self.sentences(in: paper?.document.page(at: page - 1)?.string ?? "")
        // A page of another language gets a voice of its own.
        if !sentences.isEmpty { voice = Self.voice(for: sentences.map(\.words).joined(separator: " ")) ?? nil }
        if !sentences.isEmpty, Stage.shared.entry?.id == paper?.id, Stage.shared.page != page { Stage.shared.turn(to: page) }
    }

    private func speak(from index: Int) {
        guard let paper else { return }
        var index = max(0, index)
        while index >= sentences.count {
            guard page < paper.document.pageCount else {
                if spoken == nil { trouble = "There are no words to read. A scan has to be read first, on the page Text." } else { stop() }
                return
            }
            turn(to: page + 1)
            index = 0
        }
        guard let voice else {
            trouble = "macOS has no voice for this language. Add one in System Settings, under Accessibility, Spoken Content."
            return
        }
        let sentence = sentences[index], utterance = AVSpeechUtterance(string: sentence.words)
        (utterance.voice, utterance.rate) = (voice, AVSpeechUtteranceDefaultSpeechRate * Float(0.5 + speed / 2))
        #if DEBUG
        if Rehearsal.value("do") != nil { utterance.volume = 0 }
        #endif
        (next, isPaused, spoken) = (index + 1, false, utterance)
        synthesizer.stopSpeaking(at: .immediate)
        synthesizer.speak(utterance)
        if Reading.shared.paper === paper, let reader = Reading.shared.reader, let selection = paper.document.page(at: page - 1)?.selection(for: sentence.range) {
            reader.setCurrentSelection(selection, animate: false)
            reader.scrollSelectionToVisible(nil)
        }
    }

    private func isDone(_ utterance: ObjectIdentifier) {
        guard isOn, let spoken, ObjectIdentifier(spoken) == utterance else { return }
        // The file was closed, or changed on the disk.
        guard let paper, FileShelf.shared.entries.contains(where: { $0.id == paper.id && $0.added == paper.added }) else { return stop() }
        speak(from: next)
    }

    // MARK: - Words

    /// With the places they have in the text of the page.
    static func sentences(in text: String) -> [Sentence] {
        var letters = Array(text.utf16)
        // A line ends where the paper does, a sentence only seldom: when what
        // follows starts anew.
        for (index, letter) in letters.enumerated() where letter == 10 || letter == 13 {
            let rest = letters[(index + 1)...].prefix(8), start = String(decoding: rest, as: UTF16.self).drop(while: \.isWhitespace).first
            if start?.isLowercase == true { letters[index] = 32 }
        }
        let flat = String(decoding: letters, as: UTF16.self), tokenizer = NLTokenizer(unit: .sentence)
        tokenizer.string = flat
        var found: [Sentence] = []
        tokenizer.enumerateTokens(in: flat.startIndex..<flat.endIndex) { range, _ in
            let words = MacFault.mended(flat[range].split(whereSeparator: \.isWhitespace).joined(separator: " ").precomposedStringWithCanonicalMapping)
            // A row of dots to write on is nothing to be read.
            if words.contains(where: { $0.isLetter || $0.isNumber }) { found.append(Sentence(range: NSRange(range, in: flat), words: words.replacing(/[.…_]{4,}/, with: " "))) }
            return true
        }
        return found
    }

    static func voice(for text: String) -> AVSpeechSynthesisVoice? {
        guard let language = NLLanguageRecognizer.dominantLanguage(for: String(text.prefix(2000)))?.rawValue else { return nil }
        let voices = AVSpeechSynthesisVoice.speechVoices().filter { $0.language.hasPrefix(language) }
        // The one the user has chosen for the language, if it is one of them.
        return AVSpeechSynthesisVoice(language: voices.first?.language ?? language) ?? voices.max { $0.quality.rawValue < $1.quality.rawValue }
    }
}

extension Aloud: AVSpeechSynthesizerDelegate {
    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        let id = ObjectIdentifier(utterance)
        Task { @MainActor in self.isDone(id) }
    }
}

/// Under the document while it is read out loud.
struct AloudBar: View {
    @Bindable var aloud: Aloud

    var body: some View {
        HStack(spacing: 12) {
            if let trouble = aloud.trouble {
                Label { Text(trouble) } icon: { Image(systemName: "speaker.slash") }.font(.system(size: 12.5)).foregroundStyle(Theme.warning)
            } else {
                Button(aloud.isPaused ? "Go On" : "Pause", systemImage: aloud.isPaused ? "play.fill" : "pause.fill") { aloud.pause() }.labelStyle(.iconOnly).buttonStyle(.borderless).help(aloud.isPaused ? "Go On" : "Pause")
                Text("Reading aloud, page \(aloud.page)").font(.system(size: 12.5)).foregroundStyle(Theme.text).monospacedDigit()
            }
            Spacer(minLength: 0)
            if aloud.trouble == nil {
                Picker("Speed", selection: $aloud.speed) { ForEach(Aloud.speeds, id: \.self) { Text(verbatim: $0.formatted() + "×").tag($0) } }.labelsHidden().pickerStyle(.menu).buttonStyle(.borderless).fixedSize().help("Speed")
            }
            Button("Stop") { aloud.stop() }.sideButton()
        }
        .barStyle()
    }
}
