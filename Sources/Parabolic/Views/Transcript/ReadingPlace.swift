import SwiftUI

/// Where the reader is in a transcript. Not observed: it changes with every scroll, and nothing is
/// drawn from it.
final class ReadingPlace {
    /// The rows on screen, in no set order.
    var visible: Set<String> = []
    /// The first row that began on screen when the reader stopped scrolling.
    var row: String?
    /// What was asked for and centered, until the reader scrolls on.
    var centered: String?
    /// Where the view under the last row is, from the top of what's on screen.
    var end: CGFloat = 0
    static let endID = "transcript-end"

    func settle(on rows: [String]) {
        centered = nil
        let shown = rows.filter(visible.contains)
        row = shown.dropFirst().first ?? shown.first
    }
}

/// Puts the reader back where they were once the pane has changed size. SwiftUI guesses the heights
/// of rows it hasn't drawn, and a new width changes them all, so the scroll view can land pages away.
/// One request to scroll isn't enough either: it goes by the same guesses.
struct KeepsPlace: ViewModifier {
    let place: ReadingPlace
    let followsEnd: Bool
    let isScrolling: Bool
    /// Not a `ScrollPosition`, which ignores a request equal to the one before.
    let proxy: ScrollViewProxy
    @State private var size = CGSize.zero

    func body(content: Content) -> some View {
        content
            .onScrollTargetVisibilityChange(idType: String.self, threshold: 0.01) { [place] in place.visible = Set($0) }
            .onScrollGeometryChange(for: CGSize.self, of: \.containerSize) { size = $1 }
            .task(id: size) { await settle() }
            // The way to a row asked for goes by the same guesses, and a new size meanwhile finds it still scrolling.
            .task(id: isScrolling) {
                if place.centered != nil { await settle() }
            }
    }

    private func settle() async {
        for wait in [20, 40, 60, 80, 120, 160] {
            try? await Task.sleep(for: .milliseconds(wait))
            guard !Task.isCancelled, !isScrolling else { return }
            restore()
        }
    }

    private func restore() {
        if followsEnd {
            // The padding under the last row may be in view or not.
            guard !(-Layout.transcriptEnd - 2...2).contains(place.end - size.height) else { return }
            proxy.scrollTo(ReadingPlace.endID, anchor: .bottom)
        } else if let centered = place.centered {
            proxy.scrollTo(centered, anchor: .center)
        } else if let row = place.row, !place.visible.contains(row) {
            proxy.scrollTo(row, anchor: .top)
        }
    }
}
