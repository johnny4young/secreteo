import Testing

@testable import DictationSession

struct DictationHistoryRowActionsTests {
    private func shows(
        reached: Bool = false, busy: Bool = false, notDelivered: Bool = false, contrast: Bool = false
    ) -> Bool {
        DictationHistoryRow.showsActions(
            isReached: reached, isBusy: busy, isNotDelivered: notDelivered, increasedContrast: contrast)
    }

    @Test func aQuietRowShowsItsActionsOnlyWhenReached() {
        #expect(!shows())
        #expect(shows(reached: true))
    }

    @Test func aRowThatNeedsAttentionKeepsItsActionsInView() {
        #expect(shows(busy: true), "An open popover or a fresh answer stays visible after the pointer leaves")
        #expect(shows(notDelivered: true), "Copy is how a dictation that was not delivered is recovered")
        #expect(shows(contrast: true), "Increase Contrast asks for nothing to hide")
    }
}
