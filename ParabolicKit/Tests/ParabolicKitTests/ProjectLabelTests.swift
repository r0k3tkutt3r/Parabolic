import Foundation
import Testing
@testable import ParabolicKit

@Suite struct ProjectLabelTests {
    private func labels(_ paths: String...) -> [String] {
        let folders = paths.map { URL(filePath: $0, directoryHint: .isDirectory) }
        let labels = ProjectLabel.labels(for: folders)
        return folders.map { labels[$0] ?? "?" }
    }

    @Test func aNameNoOtherFolderHasIsEnough() {
        #expect(labels("/Users/a/api", "/Users/a/web") == ["api", "web"])
    }

    @Test func sharedNamesGrowUntilTheyDiffer() {
        #expect(labels("/code/acme/api", "/code/other/api", "/code/web") == ["acme/api", "other/api", "web"])
        #expect(labels("/x/one/src/app", "/x/two/src/app") == ["one/src/app", "two/src/app"])
    }

    @Test func aPathThatEndsAnotherShowsWhole() {
        #expect(labels("/x/app", "/home/x/app") == ["/x/app", "home/x/app"])
    }

    @Test func theSameFolderTwiceIsOneName() {
        #expect(labels("/a/app", "/a/app") == ["app", "app"])
        #expect(labels().isEmpty)
    }
}
