import SwiftUI
import WispadCore

/// Une phrase dite, et ce qu'en fait Wispad avec les réglages du moment. Écrite par le vrai code, sans rien envoyer.
struct WritingSample: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let sample = Self.make(model.settings)
        VStack(alignment: .leading, spacing: 14) {
            Text(DictationExcerpt.said(sample.said))
                .font(.system(size: 13.5))
                .foregroundStyle(.secondary)
                .lineSpacing(3)
                .padding(.leading, 14)
                .overlay(alignment: .leading) { Capsule().fill(Palette.voice).frame(width: 2.5) }
            Text(DictationExcerpt.written(sample.written))
                .font(.system(size: 19))
                .lineSpacing(5)
                .contentTransition(.opacity)
        }
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
        .animation(Motion.fade, value: sample)
        .accessibilityElement(children: .combine)
    }

    static func make(_ settings: AppSettings) -> SaidAndWritten {
        let language = settings.language == .auto ? interfaceLanguage : settings.language
        let said = phrases[language] ?? ""
        var request = CorrectionRequest(transcript: said, structureDictation: settings.structureDictation, language: language)
        request.textBeforeCursor = ""
        (request.dateFormat, request.numberFormat) = (settings.dateFormat, settings.numberFormat)
        request.speakerAgreement = settings.speakerAgreement
        let finished = settings.cleanupEnabled ? TextCleaner.withoutCorrection(said, request: request).text : TextCleaner.asSaid(said, request: request)
        return SaidAndWritten(said: said, written: SpeakerAgreementRule.apply(finished, agreement: settings.speakerAgreement, language: request.language))
    }

    /// Langue détectée toute seule : l'exemple parle celle de l'app.
    private static let interfaceLanguage: DictationLanguage =
        Bundle.main.preferredLocalizations.first?.hasPrefix("en") == true ? .english : .french

    // Dans la langue de la dictée, pas dans celle de l'interface.
    private static let phrases: [DictationLanguage: String] = [
        .french: "Euh, je suis rentré le trois novembre à quatorze heures trente, et j'ai pas reçu les deux mille cinq cents euros.",
        .english: "Um, I got back on November third at two thirty PM, and I still haven't received the two thousand five hundred dollars.",
        .german: "ähm, ich bin gestern Abend in Köln angekommen, und, äh, das Paket war schon da.",
        .spanish: "ehm, ayer llegué a Sevilla por la noche y, ehm, el paquete ya estaba allí.",
        .italian: "ehm, ieri sera sono arrivata a Torino e, ehm, il pacco era già lì.",
        .portuguese: "hum, ontem à noite cheguei a Coimbra e, hum, a encomenda já lá estava.",
        .dutch: "eh, ik ben gisteravond in Utrecht aangekomen en, ehm, het pakket was er al.",
        .polish: "yyy, wczoraj wieczorem dotarłam do Gdańska i, eee, paczka już tam była.",
        .greek: "εεε, χθες το βράδυ έφτασα στα Χανιά και, εμμ, το δέμα ήταν ήδη εκεί.",
        .arabic: "اممم، وصلت أمس مساءً إلى مراكش، وكان الطرد هناك.",
        .chinese: "呃，我昨天晚上到了杭州，呃，包裹已经到了。",
        .japanese: "えーと、昨日の夜、京都に着きました。えーと、荷物はもう届いていました。",
        .korean: "음음, 어제저녁에 부산에 도착했는데, 으음, 택배가 벌써 와 있었어요.",
        .vietnamese: "ờm, tối qua tôi đến Đà Nẵng và, ừm, gói hàng đã ở đó rồi.",
    ]
}
