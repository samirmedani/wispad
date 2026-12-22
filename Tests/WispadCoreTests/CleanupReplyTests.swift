import Foundation
import Testing
@testable import WispadCore

/// Lecture d'une réponse de correction : elle ne sert que finie, et chaque erreur garde sa cause.
struct CleanupReplyTests {
    private func reply(_ lines: [String], anthropic: Bool = false) throws -> CleanupReply {
        var reply = CleanupReply(anthropic: anthropic)
        for line in lines where try reply.read(line) { break }
        return reply
    }

    private func cause(_ body: () throws -> Void) -> APIFailureCause? {
        do { try body() } catch { return APIFailureCause.classify(error) }
        return nil
    }

    @Test func aReplyWithoutItsEndIsNeverUsed() throws {
        let chat = try reply(CleanupServiceStub.chat("Le train part à midi.", stop: nil))
        let messages = try reply(CleanupServiceStub.messages("Le train part à midi.", stop: nil), anthropic: true)
        for cut in [chat, messages] {
            #expect(cut.isWriting && !cut.isComplete)
            // Même un contrôle, qui se contente du début, ne prend pas une connexion coupée pour une réponse.
            for allowTruncated in [false, true] {
                #expect(cause { _ = try cut.result(allowTruncated: allowTruncated) } == .badResponse)
            }
        }
        #expect(try reply(CleanupServiceStub.chat("Le train part à midi.")).result(allowTruncated: false).content == "Le train part à midi.")
    }

    /// OpenRouter garde la connexion avec des lignes « : OPENROUTER PROCESSING » : ni du texte, ni un signe de vie du modèle.
    @Test func commentsAndEventNamesSayNothing() throws {
        var waiting = CleanupReply(anthropic: false)
        for line in [": OPENROUTER PROCESSING", "", "event: message_start", "data: pas du JSON"] {
            #expect(try !waiting.read(line))
        }
        #expect(!waiting.started && waiting.moves == 0)
        let lines = [": OPENROUTER PROCESSING"] + CleanupServiceStub.chat("Bonjour Paul.").flatMap { [$0, ": OPENROUTER PROCESSING"] }
        #expect(try reply(lines).result(allowTruncated: false).content == "Bonjour Paul.")
    }

    @Test(arguments: ["content_filter", "insufficient_system_resource", "error", "refusal"])
    func aRefusedReplyIsNotAText(_ reason: String) throws {
        let refused = try reply(CleanupServiceStub.chat("Je ne peux pas", stop: reason))
        #expect(cause { _ = try refused.result(allowTruncated: true) } == .badResponse)
    }

    @Test(arguments: ["length", "max_tokens", "model_context_window_exceeded"])
    func aTruncatedReplyOnlySatisfiesACheck(_ reason: String) throws {
        let short = try reply(CleanupServiceStub.chat("Le début", stop: reason))
        #expect(cause { _ = try short.result(allowTruncated: false) } == .badResponse)
        #expect(try short.result(allowTruncated: true).content == "Le début")
    }

    @Test func anErrorAnnouncedInTheReplyKeepsItsCause() {
        let chat: [([String: Any], APIFailureCause)] = [
            (["code": 502, "message": "x"], .serverError), (["code": 429], .rateLimited), (["code": 402], .keyRejected),
            (["type": "server_error"], .serverError), (["code": "rate_limit_exceeded"], .rateLimited),
            (["type": "invalid_request_error"], .refused)
        ]
        for (error, expected) in chat {
            let line = CleanupServiceStub.line(["error": error, "choices": [["delta": ["content": ""], "finish_reason": "error"]]])
            #expect(cause { _ = try reply([line]) } == expected)
        }
        for (type, expected) in [("overloaded_error", APIFailureCause.serverError), ("rate_limit_error", .rateLimited), ("invalid_request_error", .refused)] {
            let line = CleanupServiceStub.line(["type": "error", "error": ["type": type]])
            #expect(cause { _ = try reply([line], anthropic: true) } == expected)
        }
    }

    @Test func thinkingIsASignOfLifeWithoutText() throws {
        for field in ["reasoning_content", "reasoning"] {
            let thinking = try reply([CleanupServiceStub.line(["choices": [["delta": [field: "Voyons"]]]])])
            #expect(thinking.started && !thinking.isWriting)
        }
    }
}
