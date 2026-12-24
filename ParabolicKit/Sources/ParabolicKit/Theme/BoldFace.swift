/// One face of an installed font family, weighted on `NSFontManager`'s scale: 5 is regular, 9 bold.
public struct FontMember: Sendable {
    public let name: String
    public let weight: Int
    public let isUpright: Bool

    public init(name: String, weight: Int, isUpright: Bool = true) {
        self.name = name
        self.weight = weight
        self.isUpright = isUpright
    }
}

/// What bold text is set in. SwiftUI draws it regular in a family with no bold face.
public enum BoldFace: Equatable, Sendable {
    /// The font bolds itself: the system font, or a family with a bold face.
    case own
    /// The family's heaviest face, by PostScript name.
    case face(String)
    /// The family has nothing heavier than regular, so the system font stands in.
    case system

    /// From a family's installed faces; no faces means the system font is drawing anyway.
    public init(members: [FontMember]) {
        let upright = members.filter(\.isUpright)
        if upright.isEmpty || upright.contains(where: { $0.weight >= 9 }) {
            self = .own
        } else if let heaviest = upright.max(by: { $0.weight < $1.weight }), heaviest.weight > 5 {
            self = .face(heaviest.name)
        } else {
            self = .system
        }
    }
}
