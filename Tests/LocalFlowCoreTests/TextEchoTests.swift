import Testing
@testable import LocalFlowCore

@Suite struct TextEchoTests {
    private let before = "Bom dia. O almoço vem de casa, porque há filas."

    @Test func removesRepeatedEnding() {
        let output = "O almoço vem de casa, porque há filas. Procura um percurso fácil."
        #expect(TextEcho.removing(before, from: output, transcript: "procura um percurso fácil") == "Procura um percurso fácil.")
    }

    @Test func removesTheWholeTextBefore() {
        #expect(TextEcho.removing(before, from: before + "\n\nProcura.", transcript: "procura") == "Procura.")
    }

    @Test func onlyRepeatingLeavesNothing() {
        #expect(TextEcho.removing(before, from: before, transcript: "procura um percurso") == "")
        #expect(CleanupPrompt.sanitize(output: before, transcript: "procura um percurso", before: before) == nil)
    }

    @Test func keepsWordsTheUserSaidAgain() {
        let output = "De casa, porque há filas, repito."
        #expect(TextEcho.removing(before, from: output, transcript: "de casa porque há filas repito") == output)
    }

    @Test(arguments: ["Há filas. Procura.", "Procura um percurso fácil.", "", "O almoço vem de casa amanhã."])
    func keepsTextThatIsNotARepeat(_ output: String) {
        #expect(TextEcho.removing(before, from: output, transcript: "procura") == output)
        #expect(TextEcho.removing("", from: output, transcript: "procura") == output)
    }
}
