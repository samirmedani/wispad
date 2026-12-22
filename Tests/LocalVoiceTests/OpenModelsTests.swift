import Foundation
import os
import Testing
@testable import LocalVoice

/// Fin de l'app : aucun modèle ne reste ouvert, même quand un autre fil est en train d'en ouvrir ou d'en rendre un.
struct OpenModelsTests {
    private final class Model: Sendable {}

    @Test func theEndClosesWhatIsOpen() {
        let models = OpenModels(), model = Model(), id = ObjectIdentifier(model)
        let closed = OSAllocatedUnfairLock(initialState: 0)
        #expect(models.enter())
        #expect(models.register(id) {
            closed.withLock { $0 += 1 }
            models.leave(id)
        })
        models.end(patience: 60)
        #expect(closed.withLock { $0 } == 1)
    }

    /// Le cas du plantage : le modèle n'est plus joignable, sa mémoire se rend encore ailleurs.
    @Test(.timeLimit(.minutes(1))) func theEndWaitsForAModelBeingClosedElsewhere() {
        let models = OpenModels(), model = Model(), id = ObjectIdentifier(model)
        let freed = OSAllocatedUnfairLock(initialState: false)
        #expect(models.enter() && models.register(id) {})
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.1) {
            freed.withLock { $0 = true }
            models.leave(id)
        }
        models.end(patience: 60)
        #expect(freed.withLock { $0 })
        withExtendedLifetime(model) {}
    }

    /// Un modèle qui finit de s'ouvrir après la fin n'est pas gardé, et aucun autre ne s'ouvre.
    @Test func nothingOpensOnceTheAppEnds() {
        let models = OpenModels(), model = Model()
        #expect(models.enter())
        models.end(patience: 0.01)
        #expect(!models.register(ObjectIdentifier(model)) {})
        models.leave()
        #expect(!models.enter())
    }
}
