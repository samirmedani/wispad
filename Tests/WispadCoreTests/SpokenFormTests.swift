import Foundation
import Testing
@testable import WispadCore

/// La forme dite d'un texte : deux écritures de la même parole donnent les mêmes jetons.
struct SpokenFormTests {
    private func keys(_ text: String) -> [String] { SpokenForm(text).tokens.map(\.key) }

    @Test(arguments: [
        ("rendez-vous à quatorze heures trente", "Rendez-vous à 14 h 30."),
        ("t'as vu c'est cassé", "Tu as vu, c'est cassé !"),
        ("je sais pas", "Je ne sais pas."),
        ("n'oublie pas", "Oublie pas"),
        ("ça coûte douze euros", "Ça coûte 12 €"),
        ("douze pour cent de remise", "12 % de remise"),
        ("cent pour cent coton", "100% coton"),
        ("douze mille cinq cents habitants", "12 500 habitants"),
        ("cinquante mille euros", "50 k€"),
        ("quatre-vingt-quinze", "95"),
        ("nonante-cinq", "95"),
        ("la vingt et unième édition", "la 21e édition"),
        ("le premier mai", "le 1er mai"),
        ("zéro six douze trente-quatre", "06 12 34"),
        ("deux virgule cinq", "2,5".replacingOccurrences(of: ",", with: " virgule ")),
        ("s'il vous plaît", "SVP"),
        ("numéro quatre", "n° 4"),
        ("I don't know", "I do not know"),
        ("we can't wait", "We cannot wait."),
        ("it's eight o'clock", "It is 8 h"),
        ("at eight a.m.", "at 8 AM"),
        ("I'm gonna call", "I am going to call"),
        ("euh du coup euh oui", "Du coup, oui."),
        ("cinq kilomètres", "5 km"),
        ("trente secondes", "30 s"),
        ("une seconde", "1 seconde"),
        ("l'adresse est lea arobase exemple", "l'adresse est lea@exemple"),
        ("il fait moins six degrés", "il fait -6°"),
        ("plus trente-trois six douze", "+33 6 12"),
        ("zéro zéro trente-six", "00 36"),
        ("12 pour 100", "12 %"),
        ("deux millions cinq cent mille euros", "2,5 M€"),
        ("deux virgule cinq millions d'euros", "2 500 000 d'euros"),
        ("un million et demi", "1,5 million"),
        ("trois milliards", "3 000 000 000"),
        ("mille cinq cents euros", "1,5 k€"),
    ])
    func sameSpeech(_ said: String, _ written: String) {
        #expect(keys(said) == keys(written))
    }

    @Test(arguments: [
        ("trois cartons", "treize cartons"),
        ("quatorze heures", "15 h"),
        ("je veux partir", "je ne veux pas partir"),
        ("pour cent euros", "100 % euros"),
        ("quatre, vingt", "80"),
        ("garde -6 degrés", "garde six degrés"),
        ("de dix à douze", "de 10 à -12"),
        ("deux millions", "2"),
        ("deux millions cinq cent mille", "2,05 millions"),
    ])
    func differentSpeech(_ said: String, _ written: String) {
        #expect(keys(said) != keys(written))
    }

    /// Chaque jeton sait où il est écrit : une réparation ne touche que lui.
    @Test func placeOfEachToken() {
        let text = "Départ à 15h30, quai n° 4 : 12 500 places."
        let form = SpokenForm(text)
        let places = form.tokens.map { (text as NSString).substring(with: $0.range) }
        #expect(places == ["Départ", "à", "15", "h", "30", "quai", "n°", "4", "12 500", "places"])
        #expect(form.tokens.map(\.isNumber) == [false, false, true, false, true, false, false, true, true, false])
    }

    @Test func aNumberStopsAtTheEndOfItsLine() {
        #expect(SpokenForm("On part à trente\ncinq personnes").tokens.filter(\.isNumber).map(\.digits) == ["30", "5"])
    }

    @Test func sentencesAndNegations() {
        let form = SpokenForm("Je n'irai pas. Demain, il ne pleut plus ?\nOui")
        #expect(form.particles.map(\.next) == [1, 5])
        #expect(form.tokens.indices.filter(form.opensSentence) == [0, 3, 7])
    }
}
