import Testing
@testable import ParabolicKit

@Suite struct BoldFaceTests {
    private let regular = FontMember(name: "Mono-Regular", weight: 5)
    private let medium = FontMember(name: "Mono-Medium", weight: 6)
    private let bold = FontMember(name: "Mono-Bold", weight: 9)

    @Test func aFamilyWithABoldFaceIsLeftToBoldItself() {
        #expect(BoldFace(members: [regular, medium, bold]) == .own)
    }

    @Test func aFamilyWithoutOneGetsItsHeaviestUprightFace() {
        let slantedBold = FontMember(name: "Mono-BoldItalic", weight: 9, isUpright: false)
        #expect(BoldFace(members: [regular, medium, slantedBold]) == .face("Mono-Medium"))
    }

    @Test func aFamilyWithNothingHeavierThanRegularBorrowsTheSystemBold() {
        #expect(BoldFace(members: [regular]) == .system)
    }

    @Test func theSystemFontAndAMissingFamilyAreLeftAlone() {
        #expect(BoldFace(members: []) == .own)
    }
}
