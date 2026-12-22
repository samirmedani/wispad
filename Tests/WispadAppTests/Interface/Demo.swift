import AVFoundation
import Foundation
@testable import WispadApp
@testable import WispadCore

/// Trois semaines de dictées inventées, pour les images des écrans.
@MainActor
enum Demo {
    struct Line {
        var text: String
        var said: String?
        var app: String
        var bundle: String
        var status: InsertionStatus = .inserted
        var seconds: Double = 6
        var hasAudio = false
    }

    static var lines: [Line] { Snapshot.isEnglish ? english : french }

    static let french: [Line] = [
        Line(text: "Salut Camille, la maquette de la page d'accueil est prête. Je te l'envoie ce soir avec deux variantes pour le titre, et on en parle demain matin autour d'un café.",
             said: "euh salut Camille la maquette de la page d'accueil est prête je te l'envoie ce soir avec deux variantes pour le titre et on en parle demain matin autour d'un café",
             app: "Messages", bundle: "com.apple.MobileSMS", seconds: 11.4, hasAudio: true),
        Line(text: "Ajoute un test pour le cas où la liste est vide, puis renomme la fonction en loadInvoices.",
             said: "ajoute un test pour le cas où la liste est vide puis renomme la fonction en load invoices",
             app: "Terminal", bundle: "com.apple.Terminal", seconds: 5.2),
        Line(text: "Bonjour,\n\nMerci pour votre retour rapide. Voici les points à valider avant vendredi :\n\n- le devis du carreleur\n- la date de livraison des fenêtres\n- la couleur du portail\n\nBelle journée,",
             said: "bonjour merci pour votre retour rapide voici les points à valider avant vendredi le devis du carreleur la date de livraison des fenêtres la couleur du portail belle journée",
             app: "Mail", bundle: "com.apple.mail", seconds: 16.8, hasAudio: true),
        Line(text: "Le train de 18 h 42 est supprimé, je prends le suivant.", app: "WhatsApp", bundle: "net.whatsapp.WhatsApp", seconds: 3.4),
        Line(text: "Idée pour l'article : commencer par la scène du marché, puis revenir trois jours en arrière.",
             app: "Notes", bundle: "com.apple.Notes", status: .noTarget, seconds: 6.1, hasAudio: true),
        Line(text: "", said: "", app: "Safari", bundle: "com.apple.Safari", status: .transcriptionFailed, seconds: 8, hasAudio: true),
        Line(text: "Can you double-check the numbers on slide twelve before the call? The total looks off by ten percent.",
             app: "Keynote", bundle: "com.apple.iWork.Keynote", seconds: 5.9),
        Line(text: "Réserver le gîte pour le week-end du 14 mars, deux chambres, chien accepté.", app: "Rappels", bundle: "com.apple.reminders", seconds: 4.8),
    ]

    static let english: [Line] = [
        Line(text: "Hi Emma, the homepage mockup is ready. I'll send it tonight with two options for the headline, and we can talk it over tomorrow morning.",
             said: "um hi Emma the homepage mockup is ready I'll send it tonight with two options for the headline and we can talk it over tomorrow morning",
             app: "Messages", bundle: "com.apple.MobileSMS", seconds: 11.4, hasAudio: true),
        Line(text: "Add a test for when the list is empty, then rename the function to loadInvoices.",
             said: "add a test for when the list is empty then rename the function to load invoices",
             app: "Terminal", bundle: "com.apple.Terminal", seconds: 5.2),
        Line(text: "Hello,\n\nThanks for getting back to me so quickly. Three things to settle before Friday:\n\n- the tiler's quote\n- the delivery date for the windows\n- the color of the gate\n\nBest,",
             said: "hello thanks for getting back to me so quickly three things to settle before Friday the tiler's quote the delivery date for the windows the color of the gate best",
             app: "Mail", bundle: "com.apple.mail", seconds: 16.8, hasAudio: true),
        Line(text: "The 6:42 PM train is canceled, I'll take the next one.", app: "WhatsApp", bundle: "net.whatsapp.WhatsApp", seconds: 3.4),
        Line(text: "Idea for the article: open on the market scene, then go back three days.",
             app: "Notes", bundle: "com.apple.Notes", status: .noTarget, seconds: 6.1, hasAudio: true),
        Line(text: "", said: "", app: "Safari", bundle: "com.apple.Safari", status: .transcriptionFailed, seconds: 8, hasAudio: true),
        Line(text: "Can you double-check the numbers on slide twelve before the call? The total looks off by ten percent.",
             app: "Keynote", bundle: "com.apple.iWork.Keynote", seconds: 5.9),
        Line(text: "Book the cabin for the weekend of March 14, two bedrooms, dog allowed.", app: "Reminders", bundle: "com.apple.reminders", seconds: 4.8),
    ]

    static func model(_ settings: AppSettings = Snapshot.existing, days: Int = 21, keys: [String: String] = [:],
                      voice: @escaping @MainActor (URL) -> VoiceEngine = { FakeVoice.engine(in: $0) }) throws -> AppModel {
        let model = try Snapshot.model(settings, keys: keys, voice: voice)
        let calendar = Calendar.current
        let audio = try sound(in: model.audioDirectory)
        // La journée en cours tient entre minuit et maintenant, quelle que soit l'heure du test.
        let midnight = calendar.startOfDay(for: Date())
        let elapsed = Date().timeIntervalSince(midnight)
        let evening = calendar.date(bySettingHour: 18, minute: 12, second: 0, of: Date()) ?? Date()
        var records: [DictationRecord] = []
        for day in 0..<days where ![5, 6, 12].contains(day) {
            let count = day == 0 ? 6 : 3 + (day * 7) % 5
            for index in 0..<count {
                let line = lines[(day * 3 + index) % lines.count]
                let start = calendar.date(byAdding: .day, value: -day, to: evening) ?? evening
                let date = day == 0
                    ? midnight.addingTimeInterval(elapsed * (0.96 - Double(index) * 0.13))
                    : start.addingTimeInterval(-Double(index) * 4_100 - Double((day * 37 + index * 13) % 40) * 60)
                guard day == 0 || !line.text.isEmpty else { continue }
                // Des journées plus ou moins chargées, au même débit.
                let volume = day == 0 ? 1 : 2 + (day * 5) % 9
                records.append(DictationRecord(
                    id: "demo-\(day)-\(index)", createdAt: date, finalText: line.text, rawText: line.said ?? line.text,
                    durationSeconds: line.seconds * Double(volume), wordCount: WordCount.count(line.text) * volume, provider: "mac", model: "cohere-2",
                    targetApp: line.app, targetBundle: line.bundle, insertionStatus: line.status.rawValue,
                    audioPath: line.hasAudio ? audio.path : nil))
            }
        }
        for record in records { try model.store.insert(record) }
        model.reload()
        return model
    }

    /// Une fausse voix : des bouffées de son séparées par des silences. Seulement dessinée, jamais jouée.
    static func sound(in folder: URL) throws -> URL {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent("demo.wav")
        guard !FileManager.default.fileExists(atPath: url.path) else { return url }
        let rate = 16_000.0, seconds = 11.0
        let format = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: rate, channels: 1, interleaved: true)!
        let file = try AVAudioFile(forWriting: url, settings: format.settings, commonFormat: .pcmFormatFloat32, interleaved: false)
        let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(rate * seconds))!
        buffer.frameLength = buffer.frameCapacity
        let samples = buffer.floatChannelData![0]
        for index in 0..<Int(buffer.frameLength) {
            let time = Double(index) / rate
            let phrase = max(0, sin(time * 1.15 + 0.4)) * max(0.12, abs(sin(time * 5.3)))
            samples[index] = Float(sin(time * 2 * .pi * 170) * phrase * 0.35)
        }
        try file.write(from: buffer)
        return url
    }
}
