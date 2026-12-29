import SwiftUI
import Testing

@testable import DictationSession

@MainActor
struct SettingsMenuWidthTests {
    private static let long = "Polish: Formal letter to the committee of the building association"

    private func menu(_ title: String) -> some View {
        SettingsMenu(
            identifier: "menu", label: Text(verbatim: "Menu"), selection: .constant(1),
            options: [.init(value: 1, title: title)])
    }

    private func width(_ view: some View, in room: CGFloat) -> CGFloat {
        NSHostingController(rootView: view).sizeThatFits(in: CGSize(width: room, height: 100)).width
    }

    @Test func threeMenusShareOneRowOfACard() {
        let row = HStack(spacing: 6) { menu("Predeterminado"); menu(Self.long); menu("Predeterminado") }
        #expect(width(row, in: 494) <= 494)
        #expect(width(row, in: 494) > 440, "The long one still uses the room the others leave")
    }

    @Test func aLongChoiceStopsAtItsLimitAndAShortOneHugs() {
        #expect((200...250).contains(width(menu(Self.long), in: 494)))
        #expect(width(menu("30 days"), in: 494) < 100)
    }
}
