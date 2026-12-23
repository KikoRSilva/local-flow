import Testing
@testable import LocalFlowCore

@Suite struct PieceListTests {
    // MARK: Phrases next to a cut

    @Test(arguments: ["Não, espera, quarta-feira", "não espera", "Aliás, quero", "quer dizer, às quatro",
                      "Ou melhor, amanhã", "No, wait, Wednesday", "actually Friday", "I mean the other",
                      "NAO ESPERA", "alias, quero", "... aliás, quero", "— “Actually”, Friday", "  No wait",
                      "Na\u{0303}o, espera", "Actually", "Novo parágrafo.", "new line and then"])
    func detectsPhraseAfterCut(_ text: String) {
        #expect(BoundaryPhrase.links("a", text))
    }

    @Test(arguments: ["Não mexas nisso", "Esperamos por ti", "No problem", "Actual numbers", "", "...",
                      "Não esperamos", "No waiting", "I meant that", "Não", "I", "Marca, aliás, quarta"])
    func ignoresOthersAfterCut(_ text: String) {
        #expect(!BoundaryPhrase.links("a", text))
    }

    @Test(arguments: ["Marca terça, não, espera...", "terça. Quer dizer", "Tuesday, I mean,", "fim, novo parágrafo."])
    func detectsPhraseBeforeCut(_ text: String) {
        #expect(BoundaryPhrase.links(text, "a"))
    }

    @Test(arguments: ["não espera por ti", "What do I mean by that", "um parágrafo", ""])
    func ignoresOthersBeforeCut(_ text: String) {
        #expect(!BoundaryPhrase.links(text, "a"))
    }

    // MARK: Pending work

    @Test func emptyListHasNothing() {
        let list = PieceList()
        #expect(list.pending == nil && list.rawText == "" && list.text == "")
    }

    @Test func blankTextIsNotAdded() {
        let list = PieceList().appending(raw: "").appending(raw: " \n ").appending(raw: " olá ")
        #expect(list.pending == PendingWork(range: 0..<1, raw: "olá", before: ""))
        #expect(list.rawText == "olá")
    }

    @Test func fullyCleanedHasNoPending() {
        let list = PieceList().appending(raw: "a").appending(raw: "b").cleaned(0..<2, as: "A b.")
        #expect(list.pending == nil && list.text == "A b." && list.rawText == "a b")
    }

    @Test func pendingMergesAllUncleaned() {
        let list = PieceList().appending(raw: "a").cleaned(0..<1, as: "A.")
            .appending(raw: "b").appending(raw: "c")
        #expect(list.pending == PendingWork(range: 1..<3, raw: "b c", before: "A."))
    }

    @Test func pendingRunsToTheEndOverLaterCleanedPieces() {
        let list = PieceList().appending(raw: "a").appending(raw: "b").cleaned(1..<2, as: "B.")
        #expect(list.pending == PendingWork(range: 0..<2, raw: "a b", before: ""))
        #expect(list.text == "a B.")
    }

    @Test func correctionReopensPreviousUnit() {
        let list = PieceList().appending(raw: "marca terça").cleaned(0..<1, as: "Marca terça.")
            .appending(raw: "não, espera, quarta")
        #expect(list.pending?.range == 0..<2)
        #expect(list.pending?.raw == "marca terça não, espera, quarta")
        #expect(list.cleaned(0..<2, as: "Marca quarta.").text == "Marca quarta.")
    }

    @Test func correctionReopensOnlyTheWholeUnitBefore() {
        let list = PieceList().appending(raw: "a").cleaned(0..<1, as: "A.")
            .appending(raw: "b").appending(raw: "c").cleaned(1..<3, as: "B c.")
            .appending(raw: "actually d")
        #expect(list.pending == PendingWork(range: 1..<4, raw: "b c actually d", before: "A."))
        #expect(list.text == "A. B c. actually d")
    }

    @Test func firstPieceCorrectionHasNothingToReopen() {
        #expect(PieceList().appending(raw: "aliás, quarta").pending?.range == 0..<1)
    }

    // MARK: Cleaned results

    @Test func uncleanedFallsBackToRaw() {
        let list = PieceList().appending(raw: "a").cleaned(0..<1, as: "A-clean").appending(raw: "B-raw")
        #expect(list.text == "A-clean B-raw")
    }

    @Test func recleaningReplacesEveryUnitInside() {
        let list = PieceList().appending(raw: "a").cleaned(0..<1, as: "A.")
            .appending(raw: "b").cleaned(1..<2, as: "B.").appending(raw: "c")
            .cleaned(0..<3, as: "All.")
        #expect(list.text == "All." && list.pending == nil)
    }

    @Test func partlyReplacedUnitFallsBackToRaw() {
        let list = PieceList().appending(raw: "a").appending(raw: "b").cleaned(0..<2, as: "A b.")
            .cleaned(1..<2, as: "B.")
        #expect(list.text == "a B.")
    }

    @Test func emptyCleanedResultCountsAsCleaned() {
        let first = PieceList().appending(raw: "hum").cleaned(0..<1, as: "")
        #expect(first.pending == nil && first.text == "" && first.rawText == "hum")
        let next = first.appending(raw: "olá")
        #expect(next.pending == PendingWork(range: 1..<2, raw: "olá", before: ""))
        #expect(next.text == "olá")
        #expect(first.appending(raw: "aliás, olá").pending?.range == 0..<2)
    }

    @Test func emptyResultLeavesNoDoubleSpace() {
        let list = PieceList().appending(raw: "a").cleaned(0..<1, as: "A.")
            .appending(raw: "hum").cleaned(1..<2, as: " ").appending(raw: "c")
        #expect(list.text == "A. c" && list.pending?.before == "A.")
    }

    @Test func lateResultKeepsPiecesAddedMeanwhile() {
        let list = PieceList().appending(raw: "a").appending(raw: "b").cleaned(0..<1, as: "A.")
        #expect(list.text == "A. b" && list.pending?.range == 1..<2)
    }

    @Test(arguments: [0..<0, 0..<2, 5..<6, -1..<1])
    func invalidRangeChangesNothing(_ range: Range<Int>) {
        let list = PieceList().appending(raw: "a").cleaned(range, as: "X")
        #expect(list.text == "a" && list.pending?.range == 0..<1)
    }

    @Test func originalIsUnchanged() {
        let list = PieceList().appending(raw: "a")
        _ = list.appending(raw: "b").cleaned(0..<2, as: "X")
        #expect(list.text == "a" && list.pending?.range == 0..<1)
    }
}
