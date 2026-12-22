import Foundation
import QuartzCore
import WispadCore
import os

/// Une écoute, du premier essai d'ouverture à la fermeture du micro.
///
/// CoreAudio peut bloquer sans limite, à l'ouverture comme à la fermeture. Chaque micro essayé a donc sa propre file, et
/// personne ne l'attend sans délai : un appel qui ne rend pas la main ne retient que lui, l'écoute passe au micro
/// suivant, et la dictée d'après repart de zéro. S'il finit par revenir, il se referme seul.
///
/// Le micro ouvert reste le même jusqu'au bout, même si celui du système change (des écouteurs qui se connectent). S'il
/// disparaît ou se tait, un autre prend la suite dans la même dictée.
final class MicrophoneLine: @unchecked Sendable {
    struct Candidate: Sendable {
        var source: any MicrophoneSource
        /// File de ce micro : son ouverture et sa fermeture s'y suivent.
        var queue: DispatchQueue
        var uid: String?
        /// Branchement, pour le journal : jamais le nom du micro.
        var kind: String
        /// Temps laissé à l'ouverture, puis au premier paquet, avant d'essayer le micro suivant.
        var limit: TimeInterval
        /// Ce micro n'a pas pu s'ouvrir.
        var refused: @Sendable () -> Void = {}
    }

    struct Limits: Sendable {
        /// Lecture de la liste des micros.
        var search = 0.8
        /// Sans un seul paquet pendant ce temps, un micro ouvert est tenu pour perdu (il en livre 50 par seconde).
        var gap = 1.0
        var check = 0.25
        /// Reprises dans une même écoute : bornées, pour ne jamais boucler.
        var reopenings = 5
        /// La fin d'une écoute n'attend pas davantage un micro qui ne se ferme pas.
        var release = 1.0
    }

    private enum Phase { case idle, opening, open, closed }

    private struct State {
        var phase = Phase.idle
        /// Essai en cours : tout ce qui vient d'un essai précédent est ignoré.
        var number = 0
        var holder: Candidate?
        var waiter: CheckedContinuation<Void, Error>?
        var reopenings = 0
        var silences: [String: Int] = [:]
        var lastSound: TimeInterval = 0
        /// Un paquet est arrivé du micro de cet essai.
        var delivering = false
        /// Un paquet est arrivé depuis le début de l'écoute, quel que soit le micro.
        var heard = false
        var interrupted = false
    }

    private static let log = Logger.wispad("audio")
    private static let timers = DispatchQueue(label: "com.yatofix.wispad.micro.delais", qos: .userInitiated)
    /// Appels à CoreAudio abandonnés qui n'ont toujours pas rendu la main, toutes écoutes confondues.
    private static let stuckCalls = OSAllocatedUnfairLock(initialState: 0)
    static var stuck: Int { stuckCalls.withLock { $0 } }

    private let state = OSAllocatedUnfairLock(uncheckedState: State())
    private let limits: Limits
    private let candidates: @Sendable (_ excluded: Set<String>) -> [Candidate]
    private let consume: @Sendable (UnsafeBufferPointer<Float>, Int, Double) -> Void
    private let interrupted: @Sendable () -> Void
    private let closing = DispatchGroup()

    /// - Parameters:
    ///   - candidates: micros à essayer, du meilleur au dernier recours, sans ceux qui se sont tus. Peut bloquer.
    ///   - consume: son du micro ouvert, un paquet à la fois.
    ///   - interrupted: plus aucun micro ne répond en pleine écoute ; signalé une fois.
    init(limits: Limits = Limits(), candidates: @escaping @Sendable (Set<String>) -> [Candidate],
         consume: @escaping @Sendable (UnsafeBufferPointer<Float>, Int, Double) -> Void,
         interrupted: @escaping @Sendable () -> Void = {}) {
        self.limits = limits
        self.candidates = candidates
        self.consume = consume
        self.interrupted = interrupted
    }

    /// Un paquet est arrivé depuis le début de l'écoute.
    var heard: Bool { state.withLock { $0.heard } }

    /// Ouvre le premier micro qui répond ; pendant une écoute, en ouvre un autre à la place de l'actuel.
    func open() async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            let accepted = state.withLockUnchecked { current -> Bool in
                guard current.phase != .closed, current.waiter == nil else { return false }
                current.waiter = continuation
                return true
            }
            guard accepted else {
                continuation.resume(throwing: CancellationError())
                return
            }
            search()
        }
    }

    /// Fin de l'écoute : ce qui est déjà capté est remis, puis plus rien. Rend la main sans attendre le micro.
    func close() {
        let holder = state.withLockUnchecked { $0.holder }
        holder?.source.drain()
        let (waiter, held) = state.withLockUnchecked { current -> (CheckedContinuation<Void, Error>?, Candidate?) in
            defer {
                current.phase = .closed
                current.number += 1
                current.waiter = nil
                current.holder = nil
            }
            return (current.waiter, current.holder)
        }
        waiter?.resume(throwing: CancellationError())
        if let held { release(held) }
    }

    /// Une fois le micro rendu à macOS, ou au bout d'une seconde s'il ne se ferme pas.
    func afterClose(_ work: @escaping @Sendable () -> Void) {
        let done = OSAllocatedUnfairLock(initialState: false)
        let once: @Sendable () -> Void = {
            let first = done.withLock { finished -> Bool in
                defer { finished = true }
                return !finished
            }
            if first { work() }
        }
        closing.notify(queue: Self.timers, execute: once)
        Self.timers.asyncAfter(deadline: .now() + limits.release, execute: once)
    }

    // MARK: - Recherche d'un micro

    private func search() {
        let (number, previous, mute) = state.withLockUnchecked { current -> (Int?, Candidate?, Set<String>) in
            guard current.phase != .closed else { return (nil, nil, []) }
            current.number += 1
            current.phase = .opening
            defer { current.holder = nil }
            // Deux silences du même micro : il ne reviendra pas pendant cette écoute.
            return (current.number, current.holder, Set(current.silences.filter { $0.value >= 2 }.keys))
        }
        if let previous { release(previous) }
        guard let number else { return }
        let returned = expire(number, after: limits.search) { line in
            Self.log.error("liste des micros : CoreAudio ne répond pas")
            line.conclude(number, .failure(AudioCaptureError.stalled))
        }
        DispatchQueue(label: "com.yatofix.wispad.micro.recherche", qos: .userInitiated).async { [self] in
            let found = candidates(mute)
            returned()
            attempt(found[...], after: number, failure: AudioCaptureError.noInput)
        }
    }

    private func attempt(_ remaining: ArraySlice<Candidate>, after previous: Int, failure: Error) {
        guard let candidate = remaining.first else {
            conclude(previous, .failure(failure))
            return
        }
        guard let number = advance(from: previous) else { return }
        let rest = remaining.dropFirst()
        let returned = expire(number, after: candidate.limit) { line in
            Self.log.error("micro \(candidate.kind, privacy: .public) : ouverture sans réponse")
            candidate.refused()
            line.attempt(rest, after: number, failure: AudioCaptureError.stalled)
        }
        candidate.queue.async { [self] in
            // Déjà remplacé pendant l'attente de sa file : rien n'est ouvert.
            guard isOpening(number) else {
                returned()
                return
            }
            let sink = MicrophoneSink(
                samples: { [weak self] samples, channels, rate in
                    guard let self, self.accepts(number) else { return }
                    self.consume(samples, channels, rate)
                },
                lost: { [weak self] in self?.reopen(after: number, reason: "perdu") }
            )
            do {
                try candidate.source.open(sink)
                returned()
            } catch {
                returned()
                guard isOpening(number) else { return }
                Self.log.error("micro \(candidate.kind, privacy: .public) refusé")
                candidate.refused()
                attempt(rest, after: number, failure: error)
                return
            }
            guard adopt(candidate, number) else {
                candidate.source.close()
                return
            }
            conclude(number, .success(()))
            watch(number, first: max(candidate.limit, limits.gap))
        }
    }

    /// Exécute `late` si l'essai est toujours en cours passé ce délai. La fonction rendue note que l'appel est revenu.
    private func expire(_ number: Int, after limit: TimeInterval,
                        _ late: @escaping @Sendable (MicrophoneLine) -> Void) -> @Sendable () -> Void {
        // 0 : en cours ; 1 : revenu ; 2 : abandonné, compté comme bloqué.
        let call = OSAllocatedUnfairLock(initialState: 0)
        Self.timers.asyncAfter(deadline: .now() + limit) { [weak self] in
            guard let self, self.isOpening(number) else { return }
            let abandoned = call.withLock { status -> Bool in
                guard status == 0 else { return false }
                status = 2
                return true
            }
            guard abandoned else { return }
            Self.stuckCalls.withLock { $0 += 1 }
            late(self)
        }
        return {
            let wasStuck = call.withLock { status -> Bool in
                defer { status = 1 }
                return status == 2
            }
            if wasStuck { Self.stuckCalls.withLock { $0 -= 1 } }
        }
    }

    private func conclude(_ number: Int, _ result: Result<Void, Error>) {
        let (waiter, signal) = state.withLockUnchecked { current -> (CheckedContinuation<Void, Error>?, Bool) in
            guard current.number == number, current.phase != .closed else { return (nil, false) }
            defer { current.waiter = nil }
            guard case .failure = result else { return (current.waiter, false) }
            current.phase = .idle
            // Personne n'attend cette ouverture : c'est une écoute en cours qui vient de perdre son micro.
            guard current.waiter == nil, !current.interrupted else { return (current.waiter, false) }
            current.interrupted = true
            return (nil, true)
        }
        waiter?.resume(with: result)
        if signal { interrupted() }
    }

    // MARK: - Micro ouvert

    private func adopt(_ candidate: Candidate, _ number: Int) -> Bool {
        state.withLockUnchecked { current in
            guard current.number == number, current.phase == .opening else { return false }
            current.phase = .open
            current.holder = candidate
            current.lastSound = CACurrentMediaTime()
            return true
        }
    }

    private func advance(from previous: Int) -> Int? {
        state.withLockUnchecked { current in
            guard current.number == previous, current.phase == .opening else { return nil }
            current.number += 1
            current.delivering = false
            return current.number
        }
    }

    private func isOpening(_ number: Int) -> Bool {
        state.withLockUnchecked { $0.number == number && $0.phase == .opening }
    }

    /// Un paquet peut précéder le retour de l'ouverture : il compte déjà.
    private func accepts(_ number: Int) -> Bool {
        let now = CACurrentMediaTime()
        return state.withLockUnchecked { current in
            guard current.number == number, current.phase == .open || current.phase == .opening else { return false }
            current.lastSound = now
            current.delivering = true
            current.heard = true
            return true
        }
    }

    /// Aucun paquet depuis trop longtemps : le micro s'est arrêté sans le dire. `first` : temps laissé au premier.
    private func watch(_ number: Int, first: TimeInterval) {
        Self.timers.asyncAfter(deadline: .now() + limits.check) { [weak self] in
            guard let self else { return }
            let now = CACurrentMediaTime()
            let silent = self.state.withLockUnchecked { current -> Bool? in
                guard current.number == number, current.phase == .open else { return nil }
                return now - current.lastSound > (current.delivering ? self.limits.gap : first)
            }
            guard let silent else { return }
            if silent {
                self.reopen(after: number, reason: "muet")
            } else {
                self.watch(number, first: first)
            }
        }
    }

    private func reopen(after number: Int, reason: String) {
        let (again, holder) = state.withLockUnchecked { current -> (Bool?, Candidate?) in
            guard current.number == number, current.phase == .open else { return (nil, nil) }
            if let uid = current.holder?.uid { current.silences[uid, default: 0] += 1 }
            current.reopenings += 1
            return (current.reopenings <= limits.reopenings, current.holder)
        }
        guard let again else { return }
        // Ce qu'il avait déjà capté compte encore.
        holder?.source.drain()
        guard again else {
            Self.log.error("micro \(reason, privacy: .public) trop de fois : écoute arrêtée")
            conclude(number, .failure(AudioCaptureError.stalled))
            return
        }
        Self.log.notice("micro \(reason, privacy: .public) pendant l'écoute : reprise")
        search()
    }

    private func release(_ candidate: Candidate) {
        closing.enter()
        let started = CACurrentMediaTime()
        candidate.queue.async { [closing] in
            candidate.source.close()
            let elapsed = Int((CACurrentMediaTime() - started) * 1_000)
            if elapsed > 500 { Self.log.error("arrêt du micro lent : \(elapsed, privacy: .public) ms") }
            closing.leave()
        }
    }
}
