import Testing
@testable import WispadCore

/// « Three.js » mal entendu, et tout ce qui lui ressemble sans l'être.
@Suite struct ThreeJSTests {
    @Test(arguments: [
        ("La maquette tourne avec FreeJS.", "La maquette tourne avec Three.js."),
        ("Free.js, c'est prêt.", "Three.js, c'est prêt."),
        ("On passe à free js pour la scène du musée.", "On passe à Three.js pour la scène du musée."),
        ("Avec Free JS, le code du globe est plus court.", "Avec Three.js, le code du globe est plus court."),
        ("ThreeJS et React affichent le globe.", "Three.js et React affichent le globe."),
        ("Le globe utilise Three Jews et TypeScript.", "Le globe utilise Three.js et TypeScript."),
        ("We render the globe with Three Jews and WebGL.", "We render the globe with Three.js and WebGL."),
    ])
    func aMisheardLibraryTakesItsName(heard: String, written: String) {
        #expect(FranglaisNormalizer.normalize(heard, language: .auto) == written)
        #expect(FranglaisNormalizer.normalize(written, language: .auto) == written)
    }

    @Test(arguments: [
        "Mon forfait Free marche bien.", "J'ai une Freebox et du code à écrire.", "The library is free and the code is short.",
        "This is a free JS library for charts.", "I opened three JS files in the browser.", "Three Jews from Vienna wrote the play.",
        "Three Jews who write JavaScript run the shop.", "Three Jews.", "Le roman raconte la vie de Three Jews à New York.",
        "Le fichier free.js est vide.", "Le chemin est src/free.js dans le code.", "La doc est sur threejs.org.",
        "Le site de Free est en panne.", "Feel free, JS is fun.",
    ])
    func everythingElseStays(text: String) {
        #expect(FranglaisNormalizer.normalize(text, language: .auto) == text)
    }

    @Test func theLibraryIsKnownWithoutADictionary() {
        #expect(RecognitionHints.keyterms(dictionary: [], context: []).contains("Three.js"))
    }
}
