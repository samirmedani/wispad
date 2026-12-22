import Foundation
import Testing
@testable import WispadApp
@testable import WispadCore

/// Rejeu de dictées entières, à la vitesse de la parole : voix, flux, secondes écoutes et correction simulés, avec les délais mesurés
/// en décembre 2026. Dit combien de temps passe entre l'arrêt et le collage, et combien de corrections partent. Les tirages ne
/// changent pas d'une fois à l'autre : deux versions du code se comparent sur les mêmes dictées. Phrases inventées, aucun réseau.
///
///     WISPAD_REPLAY=60 swift test --filter DictationReplayTests     # 60 dictées, environ une minute
@MainActor
@Suite(.enabled(if: ProcessInfo.processInfo.environment["WISPAD_REPLAY"] != nil), .timeLimit(.minutes(5)))
struct DictationReplayTests {
    /// Quantiles à intervalles réguliers, du plus petit au plus grand.
    private enum Measured {
        /// Mots d'une dictée. Bornés à 180, une minute de parole.
        static let words = [1.0, 6, 9, 11, 14, 16, 19, 22, 25, 28, 32, 37, 42, 48, 54, 63, 74, 90, 120, 160, 180]
        static let wordsPerSecond = [2.2, 2.6, 2.9, 3.1, 3.28, 3.5, 3.8, 4.2, 4.6]
        /// Texte final de xAI après `finalize`, en ms.
        static let streamEnd = [97.0, 166, 178, 187, 195, 204, 214, 230, 252, 278, 430]
        /// Part fixe d'une correction de DeepSeek Flash, en ms ; chaque jeton de la réponse en ajoute 3,5.
        static let cleanup = [300.0, 470, 537, 586, 638, 694, 756, 839, 952, 1_114, 2_000]
        /// Un service lent le reste un moment : les durées de deux appels d'une même dictée sont liées (corrélation de 0,45).
        static let sameMoment = 0.67
        /// Transcription de l'enregistrement, en ms, selon sa durée (moins de 5, 10, 20, 40 et 80 s).
        static let file = [385.0, 530, 758, 1_000, 1_485]
        /// Silence avant l'arrêt, en s : au moins 0,15 pour 53 % des dictées, c'est mesuré ; plus de 0,35 pour 35 %, c'est supposé.
        static let silence = [0.0, 0.03, 0.06, 0.09, 0.12, 0.17, 0.26, 0.42, 0.7, 1.0, 1.6]
        /// Micro, fichier, bulle et son, sur le fil principal à l'arrêt, en s.
        static let stop = 0.086
        /// Dictées où la seconde écoute contredit le flux : le fichier tranche.
        static let divergent = 0.09
    }

    nonisolated private static let sentences = [
        "Le plombier passe euh jeudi matin pour réparer la fuite de la cuisine.",
        "Les voisins gardent les clés de la maison jusqu'à dimanche prochain.",
        "Je te rappelle demain soir pour en parler avec toute la famille.",
        "On a choisi la peinture blanche pour le couloir et euh le bleu clair pour la chambre du fond.",
        "La livraison des meubles est prévue mardi en début de matinée.",
        "Est-ce que tu peux prévenir le gardien que le portail restera ouvert toute la journée ?",
        "Pense à vider le garage avant leur arrivée.",
        "Le train arrive un peu tard, donc on dînera directement à la gare.",
        "J'ai imprimé les billets et rangé la carte de réduction dans la pochette rouge.",
        "On doit encore commander euh des étagères pour la cave.",
        "Si la météo reste mauvaise, on déplacera la promenade au week-end suivant.",
        "Le jardinier a taillé la haie et ramassé toutes les feuilles mortes."
    ]

    nonisolated private static func cleaned(_ text: String) -> String { text.replacingOccurrences(of: "euh ", with: "") }

    // MARK: Tirages

    private struct Dice {
        var state: UInt64
        /// Nombre entre 0 et 1 (SplitMix64).
        mutating func roll() -> Double {
            state &+= 0x9E37_79B9_7F4A_7C15
            var mixed = (state ^ (state >> 30)) &* 0xBF58_476D_1CE4_E5B9
            mixed = (mixed ^ (mixed >> 27)) &* 0x94D0_49BB_1331_11EB
            return Double((mixed ^ (mixed >> 31)) >> 11) / Double(1 << 53)
        }

        mutating func draw(_ quantiles: [Double], at share: Double? = nil) -> Double {
            let place = min(share ?? roll(), 0.999_999) * Double(quantiles.count - 1), low = Int(place)
            return quantiles[low] + (quantiles[low + 1] - quantiles[low]) * (place - Double(low))
        }
    }

    /// Une dictée : ce que le micro et le flux donnent, à chaque instant.
    private struct Script {
        var text = ""
        var words = 0
        var voice: [Range<Double>] = []
        /// Provisoire chaque seconde ; texte figé 0,3 s après le début d'une pause, et toutes les 4 s de parole. 80 ms de réseau.
        var heard: [(at: Double, text: String, settled: Bool)] = []
        var silence = 0.0
        var release = 0.0
        var streamEnd = 0.0
        var isDivergent = false
        private var seed: UInt64
        private var moment: Double

        init(_ index: Int, of count: Int) {
            seed = UInt64(index) &* 7_919 &+ 1
            var dice = Dice(state: seed)
            // Longueurs, silences et lenteur du service couvrent chacun toute leur plage, sans lien entre eux.
            func share(_ step: Int) -> Double { (Double(index * step % count) + 0.5) / Double(count) }
            moment = share(53)
            let pace = dice.draw(Measured.wordsPerSecond)
            var spoken: [String] = [], sentence = Int(dice.roll() * 12)
            let wanted = min(Int(dice.draw(Measured.words, at: share(1)).rounded()), Int(pace * 58))
            while spoken.count < wanted {
                spoken += DictationReplayTests.sentences[sentence % 12].split(separator: " ").map(String.init)
                sentence += 1
            }
            // Une dictée finit avec une phrase : le mot en trop est au début.
            spoken = Array(spoken.suffix(wanted))
            text = spoken.joined(separator: " ")
            words = wanted
            silence = dice.draw(Measured.silence, at: share(37))
            var now = 0.0, ends: [Double] = [], settled = 0.0
            func before(_ time: Double) -> String { spoken.prefix(ends.filter { $0 <= time }.count).joined(separator: " ") }
            for (place, word) in spoken.enumerated() {
                let start = now
                // Le quart restant du temps, ce sont les pauses.
                now += 0.76 / pace * Double(word.count + 3) / 8
                voice.append(start..<now)
                ends.append(now)
                let isLast = place == spoken.count - 1
                let pause = isLast ? silence
                    : ".?".contains(word.last!) ? dice.draw([0.05, 0.2, 0.45, 0.7, 1.3]) : dice.roll() < 0.06 ? dice.draw([0.35, 0.5, 0.8]) : 0
                if pause >= 0.35 {
                    heard.append((now + 0.38, before(now), true))
                    settled = now
                } else if now - settled > 4 {
                    heard.append((now + 0.08, before(now - 0.1), true))
                    settled = now
                }
                now += pause
            }
            release = now
            for second in stride(from: 1.0, to: release, by: 1) { heard.append((second + 0.08, before(second - 0.1), false)) }
            heard.removeAll { $0.text.isEmpty || $0.at > release }
            heard.sort { $0.at < $1.at }
            streamEnd = dice.draw(Measured.streamEnd)
            isDivergent = share(23) < Measured.divergent
        }

        /// Durée d'une correction, en ms. Le même texte a la même durée dans les deux versions comparées.
        func cleanup(_ text: String) -> Double {
            var dice = Dice(state: text.utf8.reduce(seed) { ($0 ^ UInt64($1)) &* 0x100_0000_01B3 })
            let fixed = dice.roll() < Measured.sameMoment ? dice.draw(Measured.cleanup, at: moment) : dice.draw(Measured.cleanup)
            return fixed + 3.5 * Double(text.utf8.count) / 3.3
        }
    }

    // MARK: Rejeu

    /// Une dictée prête à jouer : tout est créé d'avance, pour ne pas retarder celles qui finissent.
    @MainActor
    private final class Play {
        let script: Script
        private(set) var milliseconds = 0.0
        private(set) var sent = 0
        private(set) var finished = 0
        private let clock = ContinuousClock()
        private let hearing = EndHearing()
        private var pasted: ContinuousClock.Instant?
        private var f: EndFixture!

        init(_ script: Script) throws {
            self.script = script
            f = try EndFixture(settings: { $0.verifyWithFile = true }, dependencies: { dependencies in
                dependencies.makeLocalHearing = { [hearing] _ in hearing }
                dependencies.transcribe = { _, _ in
                    let place = [5.0, 10, 20, 40].firstIndex { script.release < $0 } ?? 4
                    try await Task.sleep(for: .milliseconds(Measured.file[place]))
                    return script.text
                }
                let insert = dependencies.insert
                dependencies.insert = { [weak self, clock] in
                    self?.pasted = clock.now
                    return await insert($0, $1, $2, $3)
                }
            })
            f.correct = { [weak self] text, _ in await self?.correct(text) ?? CleanupOutcome(text: text) }
            f.audio.tail = max(0, 0.15 - script.silence)
            f.audio.closeFile = { Thread.sleep(forTimeInterval: Measured.stop) }
            f.stream.text = script.text
            let final = AsyncResult<Void>()
            f.stream.hold = final
            f.stream.onFinish = {
                Task.detached {
                    try? await Task.sleep(for: .milliseconds(script.streamEnd))
                    final.resolve(.success(()))
                }
            }
        }

        private func correct(_ text: String) async -> CleanupOutcome {
            sent += 1
            func usage(_ cause: APIFailureCause?) -> UsageEvent {
                UsageEvent(api: .deepSeekCleanup, model: CleanupModel.deepSeek, costUSD: 0.0002, succeeded: cause == nil, failureCause: cause)
            }
            do {
                try await Task.sleep(for: .milliseconds(script.cleanup(text)))
            } catch {
                return CleanupOutcome(text: text, usage: usage(.cancelled))
            }
            finished += 1
            var outcome = CleanupOutcome(text: cleaned(text), usage: usage(nil))
            outcome.draft = outcome.text
            return outcome
        }

        /// La parole commence assez tôt pour que l'arrêt tombe à l'instant voulu.
        func run(releasing release: ContinuousClock.Instant) async throws {
            defer { f.dispose() }
            let began = release - .seconds(script.release)
            try await clock.sleep(until: began - .milliseconds(300))
            try await f.begin()
            var heard = script.heard[...], tick = 0.04
            while tick <= script.release {
                try await clock.sleep(until: began + .seconds(tick))
                // Deux paquets de 20 ms.
                if script.voice.contains(where: { $0.contains(tick - 0.02) }) { f.audio.speak(0.04) } else { f.audio.pause(0.04) }
                while let event = heard.first, event.at <= tick {
                    heard.removeFirst()
                    if event.settled { f.stream.onSettled?(event.text) } else { f.stream.onPartial?(event.text) }
                    // La seconde écoute a une phrase de retard.
                    if !script.isDivergent, let end = event.text.lastIndex(where: { ".?".contains($0) }) {
                        hearing.text = String(event.text[...end])
                    }
                }
                tick += 0.04
            }
            try await clock.sleep(until: release)
            if !script.isDivergent { hearing.text = script.text }
            let released = clock.now
            await f.coordinator.end()
            milliseconds = released.duration(to: try #require(pasted)) / .milliseconds(1)
            #expect(f.inserted == [cleaned(script.text)])
        }
    }

    @Test func fromReleaseToPaste() async throws {
        let count = try #require(ProcessInfo.processInfo.environment["WISPAD_REPLAY"].flatMap(Int.init))
        let plays = try (0..<count).map { try Play(Script($0, of: count)) }.sorted { $0.script.release < $1.script.release }
        var lags: [Double] = []
        let watch = Task { @MainActor in
            // Retard du fil principal, que toutes les dictées se partagent : au-delà de quelques ms, le rejeu se fausse lui-même.
            while !Task.isCancelled {
                let asked = ContinuousClock.now
                try? await Task.sleep(for: .milliseconds(20))
                lags.append(asked.duration(to: .now) / .milliseconds(1) - 20)
            }
        }
        // Les arrêts se suivent à intervalles réguliers : une dictée qui finit n'en gêne pas une autre.
        let start = ContinuousClock.now
        var slot = 1.0
        let runs = plays.map { play in
            slot = max(slot + 0.6, play.script.release + 1)
            return Task { @MainActor [slot] in try await play.run(releasing: start + .seconds(slot)) }
        }
        for run in runs { try await run.value }
        watch.cancel()

        func line(_ title: String, _ kept: [Play]) {
            guard !kept.isEmpty else { return }
            let times = kept.map(\.milliseconds).sorted(), total = Double(kept.count)
            func at(_ share: Double) -> Int { Int(times[min(times.count - 1, Int(share * total))]) }
            let sent = Double(kept.map(\.sent).reduce(0, +)) / total, finished = Double(kept.map(\.finished).reduce(0, +)) / total
            print(String(format: "REJEU %@ : %d dictées, médiane %d ms, p90 %d ms, moyenne %d ms ; %.2f corrections envoyées, %.2f finies",
                         title, kept.count, at(0.5), at(0.9), Int(times.reduce(0, +) / total), sent, finished))
        }
        line("toutes", plays)
        line("moins de 25 mots", plays.filter { $0.script.words < 25 })
        line("25 à 60 mots", plays.filter { (25...60).contains($0.script.words) })
        line("plus de 60 mots", plays.filter { $0.script.words > 60 })
        line("arrêt sur la voix", plays.filter { $0.script.silence < 0.35 })
        line("arrêt après un silence", plays.filter { $0.script.silence >= 0.35 })
        line("écoutes en désaccord", plays.filter(\.script.isDivergent))
        // Dans le même ordre d'une fois à l'autre : la différence dictée par dictée est bien plus sûre que celle des médianes.
        print("REJEU une par une :", plays.map { String(Int($0.milliseconds)) }.joined(separator: " "))
        lags.sort()
        print(String(format: "REJEU fil principal : retard médian %.1f ms, p95 %.1f ms", lags[lags.count / 2], lags[lags.count * 95 / 100]))
    }
}
