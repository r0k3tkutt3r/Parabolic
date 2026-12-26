import SwiftUI
import ParabolicKit

/// The projects a new chat can work in, newest first, as one plain list. A small ball marks the chosen
/// one. With the keyboard, the arrows move through the rows, Return or Space picks one, and typing goes
/// on in the message box.
struct ProjectPicker: View {
    let folders: [URL]
    let labels: [URL: String]
    let chosen: URL?
    let isCompact: Bool
    /// Where the folders start to scroll.
    let maxHeight: CGFloat
    /// The row to start on, counted from the chosen one, when the keyboard comes in from the message box.
    @Binding var entryStep: Int
    let isFocused: FocusState<Bool>.Binding
    let choose: (URL) -> Void
    let chooseFolder: () -> Void
    /// Back to the message box, with what was typed here.
    let leave: (String) -> Void
    /// The row the arrows are on, counting the folder panel's after the folders.
    @State private var cursor = 0
    /// The row the pointer is on, counted as `cursor` is. One for the list, so a missed exit can't leave a second row lit.
    @State private var hovered: Int?
    @Namespace private var marker
    @Environment(\.theme) private var theme
    @Environment(\.motion) private var motion

    private var chosenRow: Int? { folders.firstIndex { url in chosen.map(url.isSameFile) ?? false } }
    private var rowHeight: CGFloat { isCompact ? 38 : 46 }
    /// More for the chosen row, which shows its path.
    private var pathHeight: CGFloat { 10 }
    private var foldersHeight: CGFloat { CGFloat(folders.count) * rowHeight + (chosenRow == nil ? 0 : pathHeight) }

    var body: some View {
        VStack(alignment: .leading, spacing: isCompact ? 4 : 10) {
            if foldersHeight > maxHeight {
                ScrollViewReader { scroll in
                    ScrollView { rows }
                        .scrollIndicators(.never)
                        .mask { ScrollFade() }
                        .onChange(of: cursor) { if folders.indices.contains(cursor) { scroll.scrollTo(folders[cursor]) } }
                        .onAppear { if let chosenRow { scroll.scrollTo(folders[chosenRow]) } }
                }
                .frame(height: maxHeight)
            } else {
                rows
            }
            ChooseFolderRow(isUnderCursor: isFocused.wrappedValue && cursor == folders.count,
                            isHovered: hovered == folders.count, action: chooseFolder)
                .onHover { hover(folders.count, $0) }
        }
        .onHover { if !$0 { hovered = nil } }
        .animation(motion.spring, value: chosen)
        .animation(motion.spring, value: folders)
        .focusable()
        .focused(isFocused)
        .focusEffectDisabled()
        .onChange(of: isFocused.wrappedValue) { _, isFocused in
            guard isFocused else { return }
            cursor = row(entryStep, from: chosenRow ?? 0)
            entryStep = 0
        }
        .onKeyPress(.upArrow) { move(-1) }
        .onKeyPress(.downArrow) { move(1) }
        .onKeyPress(keys: [.return, .space]) { _ in
            if folders.indices.contains(cursor) { choose(folders[cursor]) } else { chooseFolder() }
            return .handled
        }
        .onKeyPress(.escape) {
            leave("")
            return .handled
        }
        .onKeyPress(characters: .alphanumerics.union(.punctuationCharacters).union(.symbols)) { press in
            guard press.modifiers.isSubset(of: [.shift, .capsLock]) else { return .ignored }
            leave(press.characters)
            return .handled
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Projects")
    }

    private var rows: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(folders.enumerated()), id: \.element) { index, url in
                let isChosen = index == chosenRow
                Row(title: labels[url] ?? url.lastPathComponent,
                    path: (url.path(percentEncoded: false) as NSString).abbreviatingWithTildeInPath,
                    isChosen: isChosen, isUnderCursor: isFocused.wrappedValue && cursor == index,
                    isHovered: hovered == index, isCompact: isCompact, marker: marker) { choose(url) }
                    .onHover { hover(index, $0) }
                    .frame(height: rowHeight + (isChosen ? pathHeight : 0))
            }
        }
    }

    private func hover(_ row: Int, _ isInside: Bool) {
        if isInside { hovered = row } else if hovered == row { hovered = nil }
    }

    private func row(_ step: Int, from row: Int) -> Int { min(max(row + step, 0), folders.count) }

    private func move(_ step: Int) -> KeyPress.Result {
        cursor = row(step, from: cursor)
        hovered = nil
        return .handled
    }

    private struct Row: View {
        let title: String
        let path: String
        let isChosen: Bool
        let isUnderCursor: Bool
        let isHovered: Bool
        let isCompact: Bool
        let marker: Namespace.ID
        let action: () -> Void
        @Environment(\.theme) private var theme
        @Environment(\.chrome) private var chrome

        var body: some View {
            Button(action: action) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(title)
                        .font(chrome.projectName(isCompact: isCompact, isChosen: isChosen))
                        .tracking(isCompact ? -0.25 : -0.5)
                        .foregroundStyle(theme[isChosen || isHovered ? .textPrimary : .textSecondary])
                        .minimumScaleFactor(0.8)
                        .background(alignment: .leading) {
                            if isChosen {
                                Circle()
                                    .fill(theme[.accent])
                                    .frame(width: 9, height: 9)
                                    .matchedGeometryEffect(id: "ball", in: marker)
                                    .offset(x: -22, y: 1)
                            }
                        }
                    if isChosen {
                        Text(path)
                            .font(chrome.status)
                            .foregroundStyle(theme[.textSecondary])
                            .transition(.opacity)
                    }
                }
                .lineLimit(1)
                .truncationMode(.middle)
                .modifier(ListRow(isUnderCursor: isUnderCursor))
            }
            .buttonStyle(PressStyle())
            .help(path)
            .accessibilityLabel(title)
            .accessibilityValue(path)
            .accessibilityAddTraits(isChosen ? .isSelected : [])
        }
    }
}

private struct ChooseFolderRow: View {
    let isUnderCursor: Bool
    let isHovered: Bool
    let action: () -> Void
    @Environment(\.theme) private var theme
    @Environment(\.chrome) private var chrome

    var body: some View {
        Button(action: action) {
            Label("Choose Folder…", systemImage: "folder.badge.plus")
                .labelIconToTitleSpacing(8)
                .font(chrome.name)
                .foregroundStyle(theme[isHovered ? .textPrimary : .textSecondary])
                .modifier(ListRow(isUnderCursor: isUnderCursor))
        }
        .buttonStyle(PressStyle())
        .frame(height: 36)
    }
}

/// A row's room for the ball, the outline that shows where the keyboard is, and a click anywhere across it.
private struct ListRow: ViewModifier {
    let isUnderCursor: Bool
    @Environment(\.theme) private var theme

    func body(content: Content) -> some View {
        content
            .frame(maxHeight: .infinity)
            .padding(.leading, 26)
            .padding(.trailing, 14)
            .overlay {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(theme[.accent], lineWidth: 2)
                    .opacity(isUnderCursor ? 1 : 0)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(.rect)
    }
}

/// Fades a scrolling list out at both ends.
private struct ScrollFade: View {
    var body: some View {
        VStack(spacing: 0) {
            LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom).frame(height: 14)
            Color.black
            LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom).frame(height: 28)
        }
    }
}

/// Answers on the way down, and springs back.
struct PressEffect: ViewModifier {
    let isPressed: Bool
    @Environment(\.motion) private var motion

    func body(content: Content) -> some View {
        content
            .opacity(isPressed ? 0.65 : 1)
            .scaleEffect(isPressed && !motion.reduced ? 0.97 : 1, anchor: .leading)
            .animation(isPressed ? nil : motion.spring, value: isPressed)
    }
}

private struct PressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.modifier(PressEffect(isPressed: configuration.isPressed))
    }
}

extension URL {
    func isSameFile(as other: URL) -> Bool { standardizedFileURL.path == other.standardizedFileURL.path }
}
