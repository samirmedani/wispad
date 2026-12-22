import Foundation
import Testing
@testable import WispadCore

/// Reprises de la synchro après un échec : espacées, bornées, jamais relancées par une dictée.
struct SyncRetryTests {
    private let start = Date(timeIntervalSince1970: 1_800_000_000)

    @Test func eachFailureWaitsLongerThenEveryHour() throws {
        var retry = SyncRetry()
        var now = start
        for minutes in [1.0, 2, 5, 15, 30, 60, 60, 60] {
            retry.failed(.server(502), now: now, chance: 0)
            #expect(retry.pause?.nextAttempt == now.addingTimeInterval(minutes * 60))
            now += minutes * 60
        }
        #expect(retry.pause?.since == start)
        #expect(retry.pause?.attempts == 8)
        // Part de hasard : 10 % de chaque côté.
        for chance in [-1.0, 1] {
            var one = SyncRetry()
            one.failed(.timedOut, now: start, chance: chance)
            #expect(one.pause?.nextAttempt == start.addingTimeInterval(60 + 6 * chance))
        }
    }

    /// L'app réessayait 1 440 fois par jour de panne.
    @Test func aDayWithoutServerCostsAboutThirtyAttempts() {
        var retry = SyncRetry()
        var attempts = 0
        for minute in 0..<(24 * 60) {
            let now = start.addingTimeInterval(Double(minute) * 60)
            guard retry.allows(.timer, now: now) else { continue }
            attempts += 1
            retry.failed(.server(502), now: now)
        }
        #expect((26...32).contains(attempts), "\(attempts) essais")
    }

    @Test func theServerCanAskForAnotherDelayWithinBounds() {
        for (asked, waited) in [(5.0, 60.0), (900, 900), (200_000, 6 * 3_600)] {
            var retry = SyncRetry()
            retry.failed(.server(429), retryAfter: asked, now: start, chance: 1)
            #expect(retry.pause?.nextAttempt == start.addingTimeInterval(waited))
            // Ni le réseau revenu ni le réveil n'écourtent une attente demandée par le serveur ; toi, si.
            #expect(!retry.allows(.wake, now: start) && retry.allows(.user, now: start))
        }
    }

    @Test func nothingIsRetriedAloneWhenOnlyYouCanFixIt() {
        for failure in [SyncFailure.refused(401), .refused(403), .otherVault, .newerVault, .unreadableManifest, .incompleteConfiguration] {
            var retry = SyncRetry()
            retry.failed(failure, retryAfter: 60, now: start)
            let muchLater = start.addingTimeInterval(30 * 86_400)
            #expect(retry.pause?.nextAttempt == nil)
            #expect(!retry.allows(.timer, now: muchLater) && !retry.allows(.wake, now: muchLater) && !retry.allows(.change, now: muchLater))
            #expect(retry.allows(.user, now: start))
        }
    }

    @Test func aDictationNeverShortensTheWaitButWakingUpGivesOneAttempt() {
        var retry = SyncRetry()
        #expect(retry.allows(.change, now: start) && retry.allows(.timer, now: start))
        retry.failed(.offline, now: start, chance: 0)
        #expect(!retry.allows(.change, now: start.addingTimeInterval(3_600)))
        #expect(!retry.allows(.timer, now: start.addingTimeInterval(59)))
        #expect(retry.allows(.timer, now: start.addingTimeInterval(60)))
        #expect(retry.allows(.wake, now: start))
        // Horloge reculée d'un an : l'heure prévue, devenue lointaine, ne bloque pas la synchro un an.
        #expect(retry.allows(.timer, now: start.addingTimeInterval(-365 * 86_400)))
    }

    @Test func onlyStateChangesAreWorthLogging() {
        var retry = SyncRetry()
        #expect(retry.failed(.server(502), now: start) == .paused(.server(502)))
        #expect(retry.failed(.server(502), now: start) == nil)
        #expect(retry.failed(.timedOut, now: start) == .paused(.timedOut))
        #expect(retry.succeeded() == .resumed(attempts: 3))
        #expect(retry.succeeded() == nil)
        #expect(retry.pause == nil)
    }

    @Test func anOutageKeepsItsStartAcrossLaunches() {
        var retry = SyncRetry(pausedSince: start)
        #expect(retry.pause == nil && retry.allows(.timer, now: start.addingTimeInterval(86_400)))
        retry.failed(.server(502), now: start.addingTimeInterval(86_400))
        #expect(retry.pause?.since == start)
        retry.succeeded()
        let next = start.addingTimeInterval(2 * 86_400)
        retry.failed(.server(502), now: next)
        #expect(retry.pause?.since == next)
    }

    @Test func causesComeFromErrorsWithoutTheAddress() throws {
        let url = try #require(URL(string: "https://nas.exemple.invalid/coffre"))
        func answer(_ code: Int, _ headers: [String: String] = [:]) -> any Error {
            do {
                try SyncTransportError.check(#require(HTTPURLResponse(url: url, statusCode: code, httpVersion: nil, headerFields: headers)))
                return CancellationError()
            } catch { return error }
        }
        #expect(SyncFailure(answer(502)) == .server(502))
        #expect(SyncFailure(answer(401)) == .refused(401))
        #expect(SyncFailure(SyncInterrupted(partial: SyncReport(), underlying: answer(403))) == .refused(403))
        #expect(SyncFailure(URLError(.notConnectedToInternet)) == .offline)
        #expect(SyncFailure(URLError(.timedOut)) == .timedOut)
        #expect(SyncFailure(URLError(.cannotFindHost, userInfo: [NSURLErrorFailingURLErrorKey: url])) == .unreachable)
        #expect(SyncFailure(SyncEngineError.vaultMismatch(expected: "a", found: "b")) == .otherVault)
        #expect(SyncFailure(SyncTransportError.folderUnavailable) == .folderMissing)
        #expect(SyncFailure(CocoaError(.fileWriteNoPermission)) == .folderUnusable)
        #expect(SyncFailure(StoreError.message("database is locked")) == .localStore)
        #expect(SyncFailure.server(502).label == "http 502")

        // `Retry-After` : en secondes ou en date, et seulement là où il a un sens.
        #expect(SyncTransportError.requestedDelay(answer(503, ["Retry-After": "120"])) == 120)
        #expect(SyncTransportError.requestedDelay(answer(502, ["Retry-After": "120"])) == nil)
        #expect(SyncTransportError.requestedDelay(answer(429)) == nil)
        let date = Date(timeIntervalSince1970: 1_800_000_000)
        #expect(SyncTransportError.delay("Fri, 15 Jan 2027 08:10:00 GMT", now: date) == 600)
        #expect(SyncTransportError.delay("bientôt") == nil)
    }

    // MARK: Tant que tout va bien

    @Test func quietPassesSpaceOutAndComeBackAtTheFirstMove() {
        var pace = SyncPace(), now = Date(timeIntervalSince1970: 1_800_000_000), waits: [TimeInterval] = []
        for moved in [true, false, false, false, false, true, false] {
            pace.began()
            pace.passed(moved: moved, now: now)
            waits.append(pace.next!.timeIntervalSince(now) / 60)
            now = pace.next!
        }
        #expect(waits == [5, 5, 10, 15, 15, 5, 5])
    }

    @Test func aBurstLeavesTogetherWithinThirtySecondsOfItsFirstChange() {
        var pace = SyncPace()
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        pace.passed(moved: false, now: now)
        for second in stride(from: 0.0, through: 24, by: 4) { pace.changed(now: now.addingTimeInterval(second)) }
        #expect(pace.next == now.addingTimeInterval(SyncPace.grouping))
        #expect(SyncPace.grouping <= 30)
        // Un changement pendant un passage n'en fera peut-être pas partie : il garde son heure.
        pace.began()
        pace.changed(now: now.addingTimeInterval(40))
        pace.passed(moved: true, now: now.addingTimeInterval(50))
        #expect(pace.next == now.addingTimeInterval(65))
    }

    @Test func aFlickeringNetworkDoesNotMultiplyPasses() {
        var pace = SyncPace()
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        #expect(pace.wakes(now: now))
        pace.passed(moved: false, now: now)
        #expect(!pace.wakes(now: now.addingTimeInterval(60)))
        #expect(pace.wakes(now: now.addingTimeInterval(5 * 60)))
        // Horloge du Mac reculée : rien n'est bloqué.
        #expect(pace.wakes(now: now.addingTimeInterval(-3_600)))
    }
}
