import Testing
@testable import LocalFlowCore

@Suite struct InventedEndingTests {
    @Test(arguments: [
        ("começa pelos pontos positivos e só depois falar.", "Começa pelos pontos positivos e só depois falar dos negativos.",
         "Começa pelos pontos positivos e só depois falar."),
        ("porque os restaurantes estão", "Porque os restaurantes estão fechados.", "Porque os restaurantes estão"),
        ("tonight so the designer...", "Tonight, so the designer can use it.", "Tonight, so the designer..."),
    ])
    func dropsWordsAddedAfterTheLastOneSaid(raw: String, output: String, expected: String) {
        #expect(InventedEnding.removing(from: output, transcript: raw) == expected)
        #expect(CleanupPrompt.sanitize(output: output, transcript: raw) == expected)
    }

    @Test(arguments: [
        // Nothing added.
        ("vamos à praia amanhã", "Vamos à praia amanhã."),
        ("vamos à praia amanhã question mark", "Vamos à praia amanhã?"),
        // A false start at the end, dropped by the model: the words after it were said.
        ("eu quero ir à praia amanhã eu quero ir", "Eu quero ir à praia amanhã."),
        ("vamos na terça não espera na quarta", "Vamos na quarta."),
        // Too short to be sure.
        ("depois falar", "Depois falar dos negativos."),
        ("um dois três", ""),
    ])
    func keepsEverythingElse(raw: String, output: String) {
        #expect(InventedEnding.removing(from: output, transcript: raw) == output)
    }
}
