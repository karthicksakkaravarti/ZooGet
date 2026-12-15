import SwiftUI

enum Brand {
    static let navy = Color(red: 11 / 255, green: 34 / 255, blue: 69 / 255)
    static let gold = Color(red: 245 / 255, green: 160 / 255, blue: 0)
    static let cream = Color(red: 1, green: 248 / 255, blue: 236 / 255)
    static let goldWash = Color(red: 1, green: 240 / 255, blue: 207 / 255)
    static let line = Color(red: 233 / 255, green: 222 / 255, blue: 201 / 255)
    static let muted = Color(red: 84 / 255, green: 98 / 255, blue: 120 / 255)
    static let cartGreen = Color(red: 39 / 255, green: 128 / 255, blue: 40 / 255)
    static let cartDeep = Color(red: 25 / 255, green: 107 / 255, blue: 43 / 255)

    struct Action: ButtonStyle {
        @Environment(\.isEnabled) private var isEnabled
        var fill = Brand.gold

        func makeBody(configuration: Configuration) -> some View {
            configuration.label
                .font(.callout.weight(.bold))
                .multilineTextAlignment(.center)
                .foregroundStyle(Brand.navy)
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .frame(minHeight: 44)
                .background(fill, in: RoundedRectangle(cornerRadius: 12))
                .opacity(isEnabled && !configuration.isPressed ? 1 : 0.6)
        }
    }
}
