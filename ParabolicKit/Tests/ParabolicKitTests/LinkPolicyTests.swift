import Foundation
import Testing
@testable import ParabolicKit

@Suite struct LinkPolicyTests {
    @Test(arguments: ["https://example.com/a?b=c", "http://localhost:3000", "mailto:a@b.dev", "HTTPS://EXAMPLE.COM"])
    func webAndMailLinksStayClickable(destination: String) {
        #expect(LinkPolicy.url(destination)?.absoluteString == destination)
    }

    @Test(arguments: ["file:///etc/passwd", "javascript:alert(1)", "x-apple.systempreferences:com.apple.preference",
                      "vscode://file/tmp/a", "ssh://host", "relative/path", "#anchor", "", "http//missing-colon"])
    func everythingElseRendersAsPlainText(destination: String) {
        #expect(LinkPolicy.url(destination) == nil)
    }

    @Test func aMissingDestinationIsNotALink() {
        #expect(LinkPolicy.url(nil) == nil)
    }
}
