import Foundation
import WispadCore

/// Un texte à lire à voix haute, phrase par phrase. Sans nombre ni date : leur écriture vient des réglages, pas de la voix.
struct VoicePassage: Equatable {
    enum Subject { case familiar, work, tech, own }
    var subject: Subject
    var sentences: [String]

    var title: String {
        switch subject {
        case .familiar: String(localized: "Comme à un ami")
        case .work: String(localized: "Au travail")
        case .tech: String(localized: "Côté informatique")
        case .own: String(localized: "Tes mots à toi")
        }
    }

    /// Langue des textes ; nil : aucun texte n'est prévu pour elle.
    @MainActor static func language(for chosen: DictationLanguage) -> DictationLanguage? {
        switch chosen {
        case .french, .english: chosen
        case .auto: AppModel.likelyLanguage() == "en" ? .english : .french
        default: nil
        }
    }

    static func all(in language: DictationLanguage, own words: [String]) -> [VoicePassage] {
        let english = language == .english
        var passages = english ? Self.english : french
        if !words.isEmpty {
            let frames = english ? englishFrames : frenchFrames
            passages.insert(VoicePassage(subject: .own, sentences: words.enumerated().map { index, word in
                frames[index % frames.count].replacingOccurrences(of: "%", with: word)
            }), at: 0)
        }
        return passages
    }

    // Dans la langue de la dictée, pas dans celle de l'interface.
    private static let french = [
        VoicePassage(subject: .familiar, sentences: [
            "Franchement, ce resto est giga bon.", "Le serveur était un peu chelou, mais le dessert était une dinguerie.",
            "J'ai la flemme de cuisiner ce soir.", "On a kiffé la terrasse, même si le parking est relou.", "Il a le seum parce qu'il a raté le concert.",
        ]),
        VoicePassage(subject: .work, sentences: [
            "Le meeting est décalé, je te propose un call demain.", "Le client attend le brief et le feedback de l'équipe.",
            "J'ai mis la deadline dans Notion et le planning sur Slack.", "Peux-tu checker le document avant le workshop ?",
        ]),
        VoicePassage(subject: .tech, sentences: [
            "J'ai push le fix sur GitHub ce matin.", "Le site tourne sur Vercel et le backend dans Docker.",
            "Le webhook ne répond plus, je regarde les logs.", "Demande à Claude de relire la pull request avec TypeScript.",
        ]),
    ]

    private static let english = [
        VoicePassage(subject: .familiar, sentences: [
            "Honestly, that ramen place is ridiculously good.", "The waiter was kinda sketchy, but the dessert was a banger.",
            "I'm gonna stay home tonight, I'm wiped out.", "We should grab brunch with the neighbors soon.",
        ]),
        VoicePassage(subject: .work, sentences: [
            "The kickoff got pushed, so let's sync tomorrow.", "The client is waiting for the brief and the team's feedback.",
            "I put the deadline in Notion and the schedule on Slack.", "Could you proofread the onboarding deck before the workshop?",
        ]),
        VoicePassage(subject: .tech, sentences: [
            "I pushed the fix to GitHub this morning.", "The site runs on Vercel and the backend in Docker.",
            "The webhook stopped responding, so I'm checking the logs.", "Ask Claude to review the pull request with TypeScript.",
        ]),
    ]

    private static let frenchFrames = ["Je voulais te parler de % ce matin.", "On a encore besoin de % cette semaine.", "J'ai pensé à % en rentrant.", "Il faut noter % dans le compte rendu."]
    private static let englishFrames = ["I wanted to tell you about % this morning.", "We still need % this week.", "I thought about % on the way home.", "Please add % to the notes."]
}
