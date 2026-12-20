import Foundation
import Testing
@testable import SyncFoldrCore

@Suite("Trash")
struct TrashTests {

    @Test func destinationTrashRelativePathLayout() {
        let rel = Trash.destinationTrashRelativePath(jobName: "My Docs", timestamp: "2026-12-19 17-00-00",
                                                     relativePath: "sub/file.txt")
        #expect(rel == "_SyncFoldr Trash/My Docs/2026-12-19 17-00-00/sub/file.txt")
    }

    @Test func destinationTrashSanitizesJobName() {
        let rel = Trash.destinationTrashRelativePath(jobName: "a/b:c", timestamp: "ts", relativePath: "f.txt")
        #expect(rel == "_SyncFoldr Trash/a-b-c/ts/f.txt")
        let empty = Trash.destinationTrashRelativePath(jobName: "   ", timestamp: "ts", relativePath: "f.txt")
        #expect(empty == "_SyncFoldr Trash/Sync/ts/f.txt")
        let dots = Trash.destinationTrashRelativePath(jobName: "..", timestamp: "ts", relativePath: "f.txt")
        #expect(dots == "_SyncFoldr Trash/Sync/ts/f.txt")
    }

    @Test func sourceTrashURL() {
        let base = URL(fileURLWithPath: "/tmp/base")
        let id = UUID()
        let url = Trash.sourceTrashURL(baseDirectory: base, jobID: id, timestamp: "2026-01-02 03-04-05",
                                       relativePath: "dir/x.txt")
        #expect(url.path == "/tmp/base/trash/\(id.uuidString)/2026-01-02 03-04-05/dir/x.txt")
    }

    @Test func moveLocalSourceFilePreservesContentAndNeverClobbers() throws {
        let base = TestUtils.makeTempDir("trash-base")
        let source = TestUtils.makeTempDir("trash-src")
        defer {
            try? FileManager.default.removeItem(at: base)
            try? FileManager.default.removeItem(at: source)
        }
        let file = source.appendingPathComponent("nested/doc.txt")
        try TestUtils.write("important data", to: file)
        let id = UUID()
        let moved = try Trash.moveLocalSourceFile(from: file, baseDirectory: base, jobID: id,
                                                  timestamp: "2026-12-19 17-00-00", relativePath: "nested/doc.txt")
        #expect(!FileManager.default.fileExists(atPath: file.path))
        #expect(FileManager.default.fileExists(atPath: moved.path))
        #expect(TestUtils.read(moved) == "important data")
        #expect(moved.path.contains("/trash/\(id.uuidString)/2026-12-19 17-00-00/nested/doc.txt"))

        try TestUtils.write("second", to: file)
        let moved2 = try Trash.moveLocalSourceFile(from: file, baseDirectory: base, jobID: id,
                                                   timestamp: "2026-12-19 17-00-00", relativePath: "nested/doc.txt")
        #expect(moved.path != moved2.path)
        #expect(TestUtils.read(moved) == "important data")
        #expect(TestUtils.read(moved2) == "second")
    }

    @Test func moveRejectsUnsafeRelativePath() throws {
        let base = TestUtils.makeTempDir("trash-base")
        let source = TestUtils.makeTempDir("trash-src")
        defer {
            try? FileManager.default.removeItem(at: base)
            try? FileManager.default.removeItem(at: source)
        }
        let file = source.appendingPathComponent("x.txt")
        try TestUtils.write("x", to: file)
        #expect(throws: PathValidationError.self) {
            try Trash.moveLocalSourceFile(from: file, baseDirectory: base, jobID: UUID(),
                                          timestamp: "ts", relativePath: "../escape.txt")
        }
    }
}
