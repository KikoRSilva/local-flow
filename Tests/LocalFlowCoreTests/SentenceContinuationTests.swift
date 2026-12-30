import Testing
@testable import LocalFlowCore

@Suite struct SentenceContinuationTests {
    @Test(arguments: ["combina mais", "combina mais ", "azul,", "sala 2"])
    func undoesTheCapitalInsideASentence(_ before: String) {
        #expect(TextPostProcessor.continuing("Com o chão.", raw: "com o chão", after: before) == "com o chão.")
    }

    @Test(arguments: ["", "Acabou.", "Acabou. ", "Uma linha\n", "Uma linha\n  ", "Pronto?", "user@mac ~ % "])
    func keepsTheCapitalElsewhere(_ before: String) {
        #expect(TextPostProcessor.continuing("Com o chão.", raw: "com o chão", after: before) == "Com o chão.")
    }

    @Test func keepsCapitalsWhisperHeardToo() {
        #expect(TextPostProcessor.continuing("Lisboa é longe.", raw: "Lisboa é longe", after: "acho que") == "Lisboa é longe.")
    }

    @Test(arguments: ["API nova.", "Portanto, chão.", "É", ""])
    func keepsTextThatStartsDifferently(_ text: String) {
        #expect(TextPostProcessor.continuing(text, raw: "api com o chão", after: "combina mais") == text)
    }
}
