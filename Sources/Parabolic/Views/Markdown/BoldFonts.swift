import SwiftUI
import AppKit
import ParabolicKit

extension FontChoice {
    @MainActor private static var faces: [String: BoldFace] = [:]

    @MainActor private var boldFace: BoldFace {
        guard let family else { return .own }
        if let face = Self.faces[family] { return face }
        let members = (NSFontManager.shared.availableMembers(ofFontFamily: family) ?? []).compactMap { member -> FontMember? in
            // PostScript name, style name, weight, traits.
            guard member.count == 4, let name = member[0] as? String, let weight = member[2] as? Int,
                  let traits = member[3] as? UInt else { return nil }
            return FontMember(name: name, weight: weight,
                              isUpright: !NSFontTraitMask(rawValue: traits).contains(.italicFontMask))
        }
        let face = BoldFace(members: members)
        Self.faces[family] = face
        return face
    }

    /// The font bold text takes in this one's place; nil where this one bolds itself.
    @MainActor func boldStandIn(scale: Double = 1, weight: Font.Weight = .bold) -> Font? {
        let size = (size * scale).rounded()
        return switch boldFace {
        case .own: nil
        case .face(let name): .custom(name, fixedSize: size)
        case .system: .system(size: size, weight: weight)
        }
    }
}
