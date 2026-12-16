import SwiftUI

// Scrolls only when the content is taller than the panel can show.
struct FittedScroll<Content: View>: View {
    var maxHeight: CGFloat = 440
    @ViewBuilder let content: Content
    @State private var height: CGFloat = 0

    var body: some View {
        ScrollView {
            content
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(GeometryReader { proxy in
                    Color.clear.preference(key: ContentHeightKey.self, value: proxy.size.height)
                })
                .background(SlimScrollBars())
        }
        .frame(height: min(max(height, 1), maxHeight))
        .onPreferenceChange(ContentHeightKey.self) { height = $0 }
    }
}

struct ContentHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}
