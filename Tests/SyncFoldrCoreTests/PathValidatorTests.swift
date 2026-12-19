import Foundation
import Testing
@testable import SyncFoldrCore

@Suite("PathValidator")
struct PathValidatorTests {

    @Test func rejectsEmptyAndMissingSource() {
        let dest = Destination(kind: .local, localPath: "/tmp")
        #expect(throws: (any Error).self) { try PathValidator.validate(sourcePath: "", destination: dest) }
        #expect(throws: (any Error).self) { try PathValidator.validate(sourcePath: "   ", destination: dest) }

        let missing = "/tmp/syncfoldr-missing-\(UUID().uuidString)"
        #expect(throws: PathValidationError.self) {
            try PathValidator.validate(sourcePath: missing, destination: dest)
        }
        do {
            try PathValidator.validate(sourcePath: missing, destination: dest)
            Issue.record("Expected sourceNotFound")
        } catch let error as PathValidationError {
            guard case .sourceNotFound = error else {
                Issue.record("Unexpected error: \(error)")
                return
            }
        } catch {
            Issue.record("Unexpected error type: \(error)")
        }
    }

    @Test func rejectsSourceNotDirectory() throws {
        let root = TestUtils.makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("file.txt")
        try TestUtils.write("x", to: file)
        let dest = Destination(kind: .local, localPath: root.appendingPathComponent("dest").path)
        do {
            try PathValidator.validate(sourcePath: file.path, destination: dest)
            Issue.record("Expected sourceNotDirectory")
        } catch let error as PathValidationError {
            guard case .sourceNotDirectory = error else {
                Issue.record("Unexpected error: \(error)")
                return
            }
        }
    }

    @Test func rejectsSourceEqualsDestination() throws {
        let root = TestUtils.makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }
        let dest = Destination(kind: .local, localPath: root.path)
        do {
            try PathValidator.validate(sourcePath: root.path, destination: dest)
            Issue.record("Expected sourceEqualsDestination")
        } catch let error as PathValidationError {
            guard case .sourceEqualsDestination = error else {
                Issue.record("Unexpected error: \(error)")
                return
            }
        }
        // Different spelling of the same folder.
        let dotted = root.path + "/./"
        #expect(throws: PathValidationError.self) {
            try PathValidator.validate(sourcePath: root.path, destination: Destination(kind: .local, localPath: dotted))
        }
    }

    @Test func rejectsDestinationInsideSource() throws {
        let root = TestUtils.makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }
        let nested = root.appendingPathComponent("sub/deeper")
        do {
            try PathValidator.validate(sourcePath: root.path,
                                       destination: Destination(kind: .local, localPath: nested.path))
            Issue.record("Expected destinationInsideSource")
        } catch let error as PathValidationError {
            guard case .destinationInsideSource = error else {
                Issue.record("Unexpected error: \(error)")
                return
            }
        }
    }

    @Test func rejectsSourceInsideDestination() throws {
        let root = TestUtils.makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("inner")
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        do {
            try PathValidator.validate(sourcePath: source.path,
                                       destination: Destination(kind: .local, localPath: root.path))
            Issue.record("Expected sourceInsideDestination")
        } catch let error as PathValidationError {
            guard case .sourceInsideDestination = error else {
                Issue.record("Unexpected error: \(error)")
                return
            }
        }
    }

    @Test func allowsSiblingFoldersWithSharedPrefix() throws {
        let root = TestUtils.makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("Docs")
        let dest = root.appendingPathComponent("Docs Backup")
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        // Destination does not exist yet; validator should accept a not-yet-created folder.
        try PathValidator.validate(sourcePath: source.path,
                                   destination: Destination(kind: .local, localPath: dest.path))
    }

    @Test func rejectsDestinationThatIsAFile() throws {
        let root = TestUtils.makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }
        let destFile = root.appendingPathComponent("dest.txt")
        try TestUtils.write("x", to: destFile)
        do {
            try PathValidator.validate(sourcePath: root.path,
                                       destination: Destination(kind: .local, localPath: destFile.path))
            Issue.record("Expected destinationNotDirectory")
        } catch let error as PathValidationError {
            guard case .destinationNotDirectory = error else {
                Issue.record("Unexpected error: \(error)")
                return
            }
        }
    }

    @Test func rejectsMissingSMBFields() throws {
        let root = TestUtils.makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }

        #expect(throws: PathValidationError.self) {
            try PathValidator.validate(sourcePath: root.path, destination: Destination(kind: .smb))
        }
        #expect(throws: PathValidationError.self) {
            try PathValidator.validate(sourcePath: root.path,
                destination: Destination(kind: .smb, smb: SMBConfig(host: "", share: "s", username: "u")))
        }
        #expect(throws: PathValidationError.self) {
            try PathValidator.validate(sourcePath: root.path,
                destination: Destination(kind: .smb, smb: SMBConfig(host: "h", share: "", username: "u")))
        }
        #expect(throws: PathValidationError.self) {
            try PathValidator.validate(sourcePath: root.path,
                destination: Destination(kind: .smb, smb: SMBConfig(host: "h", share: "s", username: "")))
        }
        #expect(throws: PathValidationError.self) {
            try PathValidator.validate(sourcePath: root.path,
                destination: Destination(kind: .smb, smb: SMBConfig(host: "h", share: "s", username: "u", subpath: "../escape")))
        }

        try PathValidator.validate(sourcePath: root.path,
            destination: Destination(kind: .smb, smb: SMBConfig(host: "nas.local", share: "Share", username: "u", subpath: "sub/dir")))
    }

    @Test func rejectsMissingSFTPFields() throws {
        let root = TestUtils.makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }

        #expect(throws: PathValidationError.self) {
            try PathValidator.validate(sourcePath: root.path, destination: Destination(kind: .sftp))
        }
        #expect(throws: PathValidationError.self) {
            try PathValidator.validate(sourcePath: root.path,
                destination: Destination(kind: .sftp, sftp: SFTPConfig(host: "", username: "u", remotePath: "/r")))
        }
        #expect(throws: PathValidationError.self) {
            try PathValidator.validate(sourcePath: root.path,
                destination: Destination(kind: .sftp, sftp: SFTPConfig(host: "h", username: "", remotePath: "/r")))
        }
        #expect(throws: PathValidationError.self) {
            try PathValidator.validate(sourcePath: root.path,
                destination: Destination(kind: .sftp, sftp: SFTPConfig(host: "h", username: "u", remotePath: "relative")))
        }
        #expect(throws: PathValidationError.self) {
            try PathValidator.validate(sourcePath: root.path,
                destination: Destination(kind: .sftp, sftp: SFTPConfig(host: "h", username: "u", remotePath: "/r/../etc")))
        }
        #expect(throws: PathValidationError.self) {
            try PathValidator.validate(sourcePath: root.path,
                destination: Destination(kind: .sftp, sftp: SFTPConfig(host: "h", port: 0, username: "u", remotePath: "/r")))
        }

        try PathValidator.validate(sourcePath: root.path,
            destination: Destination(kind: .sftp, sftp: SFTPConfig(host: "h", port: 2222, username: "u", remotePath: "/srv/backup", identityFile: "~/.ssh/id_ed25519")))
    }

    @Test func safeRelativePath() {
        #expect(PathValidator.isSafeRelativePath("a.txt"))
        #expect(PathValidator.isSafeRelativePath("dir/sub/a.txt"))
        #expect(!PathValidator.isSafeRelativePath(""))
        #expect(!PathValidator.isSafeRelativePath("/abs/path"))
        #expect(!PathValidator.isSafeRelativePath("../escape"))
        #expect(!PathValidator.isSafeRelativePath("a/../b"))
        #expect(!PathValidator.isSafeRelativePath("a/./b"))
        #expect(!PathValidator.isSafeRelativePath("a//b"))
        #expect(!PathValidator.isSafeRelativePath("a/b/"))
        #expect(!PathValidator.isSafeRelativePath("a\0b"))
        #expect(!PathValidator.isSafeRelativePath(".."))
    }

    @Test func resolveRejectsTraversal() throws {
        let root = TestUtils.makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }
        _ = try PathValidator.resolve(relativePath: "dir/file.txt", under: root)
        #expect(throws: PathValidationError.self) {
            _ = try PathValidator.resolve(relativePath: "../outside", under: root)
        }
        #expect(throws: PathValidationError.self) {
            _ = try PathValidator.resolve(relativePath: "/etc/passwd", under: root)
        }
        #expect(throws: PathValidationError.self) {
            _ = try PathValidator.resolve(relativePath: "a/../../b", under: root)
        }
    }
}
