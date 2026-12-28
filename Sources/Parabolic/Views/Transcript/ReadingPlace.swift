import SwiftUI
import ParabolicKit

/// Where the reader is in a transcript. Not observed: nothing is drawn from it.
final class ReadingPlace {
    var following = EndFollowing()
    /// What was asked for and centered, until the reader scrolls on.
    var centered: String?
    /// Where the transcript ends, from the top of what's on screen.
    var end: CGFloat = 0
    /// The pane has just appeared, and SwiftUI may put the scroll anywhere for a moment.
    fileprivate(set) var isNew = true
    /// Read while waiting, when a view's own copy would be out of date.
    fileprivate var isScrolling = false
    static let endID = "transcript-end"
}

/// Keeps the end, or the row that was asked for, in view once the pane has changed size. One request to
/// scroll isn't enough: rows are still finding their heights.
struct KeepsPlace: ViewModifier {
    let place: ReadingPlace
    let isScrolling: Bool
    /// Not a `ScrollPosition`, which ignores a request equal to the one before.
    let proxy: ScrollViewProxy
    @State private var size = CGSize.zero

    func body(content: Content) -> some View {
        content
            .onChange(of: isScrolling, initial: true) { place.isScrolling = isScrolling }
            .onScrollGeometryChange(for: CGSize.self, of: \.containerSize) { size = $1 }
            .task(id: size) { await settle() }
            // The way to a row asked for goes by guesses too, and a new size meanwhile finds it still scrolling.
            .task(id: isScrolling) {
                if place.centered != nil { await settle() }
            }
    }

    private func settle() async {
        defer { if !Task.isCancelled { place.isNew = false } }
        for wait in [20, 40, 60, 80, 120, 160] {
            try? await Task.sleep(for: .milliseconds(wait))
            guard !Task.isCancelled, !place.isScrolling else { return }
            restore()
        }
    }

    private func restore() {
        if place.following.isOn {
            guard abs(place.end - size.height) > 2 else { return }
            proxy.scrollTo(ReadingPlace.endID, anchor: .bottom)
        } else if let centered = place.centered {
            proxy.scrollTo(centered, anchor: .center)
        }
    }
}
