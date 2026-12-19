import Foundation
import Testing
@testable import SyncFoldrCore

@Suite("ConflictResolver")
struct ConflictResolverTests {
    private let fixedDate = Date(timeIntervalSince1970: 1_700_000_000)
    private let utc = TimeZone(identifier: "UTC")!

    private var expectedStamp: String {
        Trash.timestampString(fixedDate, timeZone: utc)
    }

    @Test func conflictCopyNamingWithExtension() {
        let path = ConflictResolver.conflictCopyPath(for: "docs/Report.pdf", date: fixedDate, timeZone: utc)
        #expect(path == "docs/Report (conflict \(expectedStamp)).pdf")
    }

    @Test func conflictCopyNamingWithoutExtensionHasNoTrailingDot() {
        let path = ConflictResolver.conflictCopyPath(for: "README", date: fixedDate, timeZone: utc)
        #expect(path == "README (conflict \(expectedStamp))")
        #expect(!path.hasSuffix("."))
    }

    @Test func conflictCopyNamingMultipleDotsUsesLastExtension() {
        let path = ConflictResolver.conflictCopyPath(for: "archive.tar.gz", date: fixedDate, timeZone: utc)
        #expect(path == "archive.tar (conflict \(expectedStamp)).gz")
    }

    @Test func conflictCopyNamingAvoidsExistingPaths() {
        let first = ConflictResolver.conflictCopyPath(for: "a.txt", date: fixedDate, timeZone: utc)
        let second = ConflictResolver.conflictCopyPath(for: "a.txt", date: fixedDate,
                                                       timeZone: utc, existingPaths: [first])
        #expect(first != second)
        #expect(second.hasSuffix(".txt"))
        #expect(second.contains(" 2 (conflict"))
    }

    @Test func timestampFormat() {
        let stamp = Trash.timestampString(fixedDate, timeZone: utc)
        #expect(stamp.count == 19)
        #expect(stamp.filter { $0 == "-" }.count == 4)
        #expect(stamp.filter { $0 == " " }.count == 1)
    }

    @Test func keepBothPolicy() {
        let srcDate = fixedDate.addingTimeInterval(10)
        let dstDate = fixedDate
        let d = ConflictResolver.decide(policy: .keepBoth, relativePath: "a.txt",
                                        sourceModified: srcDate, destinationModified: dstDate,
                                        date: fixedDate, timeZone: utc)
        #expect(d.mainSide == .source)
        #expect(d.copySide == .destination)
        #expect(d.conflictCopyRelativePath == "a (conflict \(expectedStamp)).txt")
        #expect(d.resolutionLabel == "Kept both")
    }

    @Test func preferSourcePolicy() {
        let d = ConflictResolver.decide(policy: .preferSource, relativePath: "a.txt",
                                        sourceModified: fixedDate, destinationModified: fixedDate.addingTimeInterval(100),
                                        date: fixedDate)
        #expect(d.mainSide == .source)
        #expect(d.conflictCopyRelativePath == nil)
        #expect(d.copySide == nil)
        #expect(d.resolutionLabel == "Took this Mac's version")
    }

    @Test func preferDestinationPolicy() {
        let d = ConflictResolver.decide(policy: .preferDestination, relativePath: "a.txt",
                                        sourceModified: fixedDate.addingTimeInterval(100), destinationModified: fixedDate,
                                        date: fixedDate)
        #expect(d.mainSide == .destination)
        #expect(d.conflictCopyRelativePath == nil)
        #expect(d.copySide == nil)
        #expect(d.resolutionLabel == "Took destination's version")
    }

    @Test func newestWinsSourceNewer() {
        let d = ConflictResolver.decide(policy: .newestWins, relativePath: "a.txt",
                                        sourceModified: fixedDate.addingTimeInterval(50),
                                        destinationModified: fixedDate,
                                        date: fixedDate, timeZone: utc)
        #expect(d.mainSide == .source)
        #expect(d.copySide == .destination)
        #expect(d.conflictCopyRelativePath != nil)
        #expect(d.resolutionLabel == "Newer version wins")
    }

    @Test func newestWinsDestinationNewer() {
        let d = ConflictResolver.decide(policy: .newestWins, relativePath: "a.txt",
                                        sourceModified: fixedDate,
                                        destinationModified: fixedDate.addingTimeInterval(50),
                                        date: fixedDate, timeZone: utc)
        #expect(d.mainSide == .destination)
        #expect(d.copySide == .source)
        #expect(d.conflictCopyRelativePath != nil)
        #expect(d.resolutionLabel == "Newer version wins")
    }

    @Test func newestWinsTieFavorsSource() {
        let d = ConflictResolver.decide(policy: .newestWins, relativePath: "a.txt",
                                        sourceModified: fixedDate, destinationModified: fixedDate, date: fixedDate)
        #expect(d.mainSide == .source)
        #expect(d.copySide == .destination)
    }
}
