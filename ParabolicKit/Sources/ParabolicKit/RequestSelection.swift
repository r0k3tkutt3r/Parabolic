import Foundation

/// Which pending permission card the keyboard has been moved to. Only then do Return and Escape
/// answer it. It holds the card's row and the requests pending when it was chosen: any change to
/// that set, an answer or a new arrival, ends it, so a key can't land on a different request than
/// the one the user was looking at.
public struct RequestSelection: Equatable, Sendable {
    private var row: String?
    private var pendingAtSelection: [String] = []

    public init() {}

    /// What Return does in an empty message box while requests wait: show the oldest permission
    /// request and select it, or else the oldest request of any kind, selecting nothing.
    /// Returns the row to bring into view.
    public mutating func review(_ pending: [PendingRequest]) -> String? {
        guard let target = pending.first(where: { $0.kind == .permission }) ?? pending.first else {
            clear()
            return nil
        }
        if target.kind == .permission {
            row = target.id
            pendingAtSelection = pending.map(\.id)
        } else {
            clear()
        }
        return target.id
    }

    /// The row the keys answer right now, if the selection still holds.
    public func target(in pending: [PendingRequest]) -> String? {
        guard let row, pending.map(\.id) == pendingAtSelection,
              pending.contains(where: { $0.id == row && $0.kind == .permission }) else { return nil }
        return row
    }

    /// Forgets a selection that no longer holds, so it can't come back if the requests do.
    public mutating func reconcile(_ pending: [PendingRequest]) {
        if row != nil, target(in: pending) == nil { clear() }
    }

    public mutating func clear() {
        row = nil
        pendingAtSelection = []
    }
}

public struct KeyModifiers: OptionSet, Sendable {
    public let rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }
    public static let command = KeyModifiers(rawValue: 1)
    public static let option = KeyModifiers(rawValue: 2)
    public static let control = KeyModifiers(rawValue: 4)
    public static let shift = KeyModifiers(rawValue: 8)
}

/// A key pressed while a permission card holds the keyboard.
public enum CardKey: Sendable {
    case returnKey, escape, tab, other

    public enum Action: Equatable, Sendable {
        case answer(ApprovalDecision)
        /// Give the keyboard back to the message box.
        case leave
        /// Hand the key to the message box: the user is typing.
        case type
        case ignore
    }

    public static func action(_ key: CardKey, modifiers: KeyModifiers, isRepeat: Bool) -> Action {
        switch key {
        case .returnKey, .escape:
            guard modifiers.isEmpty else { return .type }
            // A key still held from selecting the card must not go on to answer it.
            guard !isRepeat else { return .ignore }
            return .answer(key == .escape ? .deny : .allowOnce)
        case .tab: return .leave
        case .other: return .type
        }
    }
}

/// What a Return key press does in the message box.
public enum ReturnKey {
    public enum Action: Equatable, Sendable {
        case send
        /// Bring the waiting request into view and move the keyboard to it. Answers nothing.
        case reviewRequest
        /// Not ours: the text view inserts a newline, or its input method takes the key.
        case leaveToTextView
    }

    public static func action(modifiers: KeyModifiers, hasMarkedText: Bool, isEmpty: Bool,
                              returnSends: Bool, hasRequest: Bool) -> Action {
        // Return that confirms an input method's candidate is never ours, whichever send key is set.
        guard !hasMarkedText else { return .leaveToTextView }
        if modifiers.isEmpty, isEmpty, hasRequest { return .reviewRequest }
        if modifiers.contains(.command) { return modifiers.contains(.option) ? .leaveToTextView : .send }
        if returnSends, modifiers.isDisjoint(with: [.shift, .option, .control]) { return .send }
        return .leaveToTextView
    }
}
