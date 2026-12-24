import Foundation
import Testing
@testable import SyncFoldrCore

@Suite("LocalBackend")
struct LocalBackendTests {

    private struct Fixture {
        let workDir: URL
        let sourceDir: URL
        let destDir: URL
        let backend: LocalBackend

        static func make() async throws -> Fixture {
            let workDir = TestUtils.makeTempDir("localbackend")
            let sourceDir = workDir.appendingPathComponent("source")
            let destDir = workDir.appendingPathComponent("dest")
            try FileManager.default.createDirectory(at: sourceDir, withIntermediateDirectories: true)
            let backend = LocalBackend(root: destDir)
            try await backend.connect()
            return Fixture(workDir: workDir, sourceDir: sourceDir, destDir: destDir, backend: backend)
        }

        func cleanup() async {
            await backend.disconnect()
            try? FileManager.default.removeItem(at: workDir)
        }
    }

    @Test func uploadCommitAndHash() async throws {
        let f = try await Fixture.make()
        defer { Task { await f.cleanup() } }
        let local = f.sourceDir.appendingPathComponent("hello.txt")
        try TestUtils.write("hello world", to: local)

        let box = ProgressBox()
        try await f.backend.upload(local, to: "hello.txt", resumeOffset: 0) { written in
            box.append(written)
        }
        // Partial exists, final does not, until commit.
        #expect(!FileManager.default.fileExists(atPath: f.destDir.appendingPathComponent("hello.txt").path))
        #expect(f.backend.partialSize(for: "hello.txt") > 0)
        #expect(f.backend.partialPath(for: "hello.txt") == ".\(FileHasher.partialStem(for: "hello.txt")).syncfoldr-part")

        let partialHash = try await f.backend.sha256(partialFor: "hello.txt")
        let expected = FileHasher.sha256Hex(Data("hello world".utf8))
        #expect(partialHash == expected)

        try await f.backend.commitPartial("hello.txt")
        #expect(FileManager.default.fileExists(atPath: f.destDir.appendingPathComponent("hello.txt").path))
        #expect(f.backend.partialSize(for: "hello.txt") == 0)
        let finalHash = try await f.backend.sha256(of: "hello.txt")
        #expect(finalHash == expected)
        #expect(box.values.last == 11)

        await f.cleanup()
    }

    @Test func uploadResumeFromPartial() async throws {
        let f = try await Fixture.make()
        let local = f.sourceDir.appendingPathComponent("big.bin")
        let data = Data((0..<9000).map { UInt8($0 % 251) })
        try TestUtils.writeData(data, to: local)

        // Simulate an interrupted transfer: partial contains the first 3000 bytes.
        let partialRel = f.backend.partialPath(for: "big.bin")
        let partialURL = try PathValidator.resolve(relativePath: partialRel, under: f.destDir)
        try FSUtility.ensureParentDirectory(forFileAt: partialURL)
        try data.prefix(3000).write(to: partialURL)
        #expect(f.backend.partialSize(for: "big.bin") == 3000)

        try await f.backend.upload(local, to: "big.bin", resumeOffset: 3000) { _ in }
        try await f.backend.commitPartial("big.bin")

        let finalURL = f.destDir.appendingPathComponent("big.bin")
        #expect(try Data(contentsOf: finalURL) == data)
        let hash = try await f.backend.sha256(of: "big.bin")
        #expect(hash == FileHasher.sha256Hex(data))
        await f.cleanup()
    }

    @Test func uploadFreshOverwritesStalePartial() async throws {
        let f = try await Fixture.make()
        let local = f.sourceDir.appendingPathComponent("fresh.txt")
        try TestUtils.write("fresh content", to: local)
        let partialRel = f.backend.partialPath(for: "fresh.txt")
        let partialURL = try PathValidator.resolve(relativePath: partialRel, under: f.destDir)
        try FSUtility.ensureParentDirectory(forFileAt: partialURL)
        try Data("garbage that is longer than the fresh content".utf8).write(to: partialURL)

        try await f.backend.upload(local, to: "fresh.txt", resumeOffset: 0) { _ in }
        try await f.backend.commitPartial("fresh.txt")
        #expect(TestUtils.read(f.destDir.appendingPathComponent("fresh.txt")) == "fresh content")
        await f.cleanup()
    }

    @Test func uploadInSubdirectory() async throws {
        let f = try await Fixture.make()
        let local = f.sourceDir.appendingPathComponent("deep/file.txt")
        try TestUtils.write("nested", to: local)
        try await f.backend.upload(local, to: "a/b/c/file.txt", resumeOffset: 0) { _ in }
        #expect(f.backend.partialPath(for: "a/b/c/file.txt").hasPrefix("a/b/c/."))
        try await f.backend.commitPartial("a/b/c/file.txt")
        #expect(TestUtils.read(f.destDir.appendingPathComponent("a/b/c/file.txt")) == "nested")
        await f.cleanup()
    }

    @Test func downloadAndResume() async throws {
        let f = try await Fixture.make()
        let local = f.sourceDir.appendingPathComponent("src.bin")
        let data = Data((0..<12000).map { UInt8(($0 * 7) % 256) })
        try TestUtils.writeData(data, to: local)
        try await f.backend.upload(local, to: "copy.bin", resumeOffset: 0) { _ in }
        try await f.backend.commitPartial("copy.bin")
        try FileManager.default.removeItem(at: local)

        // Interrupted download: temp holds the first 5000 bytes.
        let temp = f.sourceDir.appendingPathComponent(".copy.bin.syncfoldr-part")
        try data.prefix(5000).write(to: temp)
        try await f.backend.download("copy.bin", to: temp, resumeOffset: 5000) { _ in }
        #expect(try Data(contentsOf: temp) == data)
        // Download never moves the temp into place itself.
        #expect(!FileManager.default.fileExists(atPath: local.path))
        await f.cleanup()
    }

    @Test func downloadFreshFromScratch() async throws {
        let f = try await Fixture.make()
        let local = f.sourceDir.appendingPathComponent("x.txt")
        try TestUtils.write("destination body", to: local)
        try await f.backend.upload(local, to: "x.txt", resumeOffset: 0) { _ in }
        try await f.backend.commitPartial("x.txt")
        let temp = f.sourceDir.appendingPathComponent(".x.txt.syncfoldr-part")
        try TestUtils.write("stale", to: temp)
        try await f.backend.download("x.txt", to: temp, resumeOffset: 0) { _ in }
        #expect(TestUtils.read(temp) == "destination body")
        await f.cleanup()
    }

    @Test func moveRemoveDirectoriesAndListTree() async throws {
        let f = try await Fixture.make()
        try TestUtils.write("one", to: f.destDir.appendingPathComponent("a/one.txt"))
        try TestUtils.write("two", to: f.destDir.appendingPathComponent("b/two.txt"))
        try TestUtils.write("hidden", to: f.destDir.appendingPathComponent(".hidden"))
        try TestUtils.write("junk", to: f.destDir.appendingPathComponent("a/._junk"))

        let tree = try await f.backend.listTree()
        #expect(tree.map(\.relativePath) == [".hidden", "a/one.txt", "b/two.txt"])

        try await f.backend.createDirectory("new/dir")
        var isDir: ObjCBool = false
        #expect(FileManager.default.fileExists(atPath: f.destDir.appendingPathComponent("new/dir").path, isDirectory: &isDir))
        #expect(isDir.boolValue)

        try await f.backend.moveItem(from: "a/one.txt", to: "moved/one.txt")
        #expect(!FileManager.default.fileExists(atPath: f.destDir.appendingPathComponent("a/one.txt").path))
        #expect(TestUtils.read(f.destDir.appendingPathComponent("moved/one.txt")) == "one")

        try await f.backend.removeItem("b/two.txt")
        #expect(!FileManager.default.fileExists(atPath: f.destDir.appendingPathComponent("b/two.txt").path))
        try await f.backend.removeDirectory("b")
        #expect(!FileManager.default.fileExists(atPath: f.destDir.appendingPathComponent("b").path))
        await f.cleanup()
    }

    @Test func diskSpace() async throws {
        let f = try await Fixture.make()
        let space = try await f.backend.diskSpace()
        #expect(space.totalBytes > 0)
        #expect(space.freeBytes >= 0)
        #expect(space.freeBytes <= space.totalBytes)
        await f.cleanup()
    }

    @Test func missingPartialHashAndMissingFileErrors() async throws {
        let f = try await Fixture.make()
        do {
            _ = try await f.backend.sha256(partialFor: "nope.txt")
            Issue.record("Expected missing partial error")
        } catch let error as BackendError {
            #expect(error == .missingPartial("nope.txt"))
        }
        do {
            _ = try await f.backend.sha256(of: "nope.txt")
            Issue.record("Expected missing file error")
        } catch let error as BackendError {
            #expect(error == .missingFile("nope.txt"))
        }
        await f.cleanup()
    }

    @Test func unsafeRelativePathsRejected() async throws {
        let f = try await Fixture.make()
        let local = f.sourceDir.appendingPathComponent("x.txt")
        try TestUtils.write("x", to: local)
        do {
            try await f.backend.upload(local, to: "../escape.txt", resumeOffset: 0) { _ in }
            Issue.record("Expected invalid path error")
        } catch let error as BackendError {
            #expect(error == .invalidRelativePath("../escape.txt"))
        }
        await f.cleanup()
    }

    @Test func cancellationLeavesResumablePartial() async throws {
        let f = try await Fixture.make()
        let local = f.sourceDir.appendingPathComponent("cancel.bin")
        let data = Data(repeating: 0x5A, count: 4 * 1024 * 1024)
        try TestUtils.writeData(data, to: local)
        let control = RunControl()
        f.backend.cancellationCheck = { control.shouldInterrupt() }
        control.cancel()
        do {
            try await f.backend.upload(local, to: "cancel.bin", resumeOffset: 0) { _ in }
            Issue.record("Expected cancellation")
        } catch is SyncCancelledError {
            // Expected.
        }
        // Final file must not exist.
        #expect(!FileManager.default.fileExists(atPath: f.destDir.appendingPathComponent("cancel.bin").path))
        let partial = f.backend.partialSize(for: "cancel.bin")
        #expect(partial >= 0)
        // Resume with cancellation cleared.
        f.backend.cancellationCheck = nil
        try await f.backend.upload(local, to: "cancel.bin", resumeOffset: partial) { _ in }
        try await f.backend.commitPartial("cancel.bin")
        #expect(try Data(contentsOf: f.destDir.appendingPathComponent("cancel.bin")) == data)
        await f.cleanup()
    }

    @Test func notConnectedBackendThrows() async {
        let backend = LocalBackend(root: TestUtils.makeTempDir("notconnected"))
        do {
            _ = try await backend.listTree()
            Issue.record("Expected notConnected")
        } catch let error as BackendError {
            #expect(error == .notConnected)
        } catch {
            Issue.record("Unexpected error: \(error)")
        }
    }

    @Test func localScannerFlagsSymlinksAndSkipsDirectories() throws {
        let root = TestUtils.makeTempDir("scanner")
        defer { try? FileManager.default.removeItem(at: root) }
        try TestUtils.write("data", to: root.appendingPathComponent("dir/a.txt"))
        try TestUtils.write("hidden", to: root.appendingPathComponent(".hidden"))
        try TestUtils.write("ds", to: root.appendingPathComponent(".DS_Store"))
        try TestUtils.write("part", to: root.appendingPathComponent("x.syncfoldr-part"))
        try TestUtils.write("ad", to: root.appendingPathComponent("._a.txt"))
        let linkTarget = root.appendingPathComponent("dir/a.txt")
        try FileManager.default.createSymbolicLink(atPath: root.appendingPathComponent("link.txt").path,
                                                   withDestinationPath: linkTarget.path)

        let scanned = try LocalScanner.scan(root: root, excludedPatterns: JobOptions().excludedPatterns)
        #expect(scanned.contains { $0.relativePath == "dir/a.txt" && !$0.isSymlink })
        #expect(scanned.contains { $0.relativePath == ".hidden" })
        #expect(scanned.contains { $0.relativePath == "link.txt" && $0.isSymlink })
        #expect(!scanned.contains { $0.relativePath == ".DS_Store" })
        #expect(!scanned.contains { $0.relativePath == "x.syncfoldr-part" })
        #expect(!scanned.contains { $0.relativePath == "._a.txt" })
        #expect(!scanned.contains { $0.isDirectory })

        let tree = try LocalScanner.scanTree(root: root)
        #expect(tree.contains { $0.relativePath == ".DS_Store" })
        #expect(!tree.contains { $0.relativePath == "x.syncfoldr-part" })
    }

    @Test func localScannerMissingRootIsEmpty() throws {
        let missing = URL(fileURLWithPath: "/tmp/syncfoldr-scan-missing-\(UUID().uuidString)")
        #expect(try LocalScanner.scan(root: missing, excludedPatterns: []).isEmpty)
        #expect(try LocalScanner.scanTree(root: missing).isEmpty)
    }

    @Test func backendFactoryErrorsAndKinds() throws {
        #expect(throws: BackendError.self) {
            _ = try BackendFactory.make(for: Destination(kind: .local))
        }
        #expect(throws: BackendError.self) {
            _ = try BackendFactory.make(for: Destination(kind: .smb))
        }
        #expect(throws: BackendError.self) {
            _ = try BackendFactory.make(for: Destination(kind: .sftp))
        }
        let local = try BackendFactory.make(for: Destination(kind: .local, localPath: "/tmp/x"))
        #expect(local.kind == .local)
        #expect(local.displayPath.hasSuffix("/tmp/x"))
        let smb = try BackendFactory.make(for: Destination(kind: .smb, smb: SMBConfig(host: "h", share: "s", username: "u")))
        #expect(smb.kind == .smb)
        #expect(smb.displayPath == "smb://h/s")
        let sftp = try BackendFactory.make(for: Destination(kind: .sftp, sftp: SFTPConfig(host: "h", username: "u", remotePath: "/r")))
        #expect(sftp.kind == .sftp)
        #expect(sftp.displayPath == "u@h:/r")
    }

    @Test func transferWorkerRetriesOnChecksumMismatchAndVerifies() async throws {
        let f = try await Fixture.make()
        let local = f.sourceDir.appendingPathComponent("verified.bin")
        let data = Data((0..<50_000).map { UInt8($0 % 200) })
        try TestUtils.writeData(data, to: local)

        // A flaky backend that corrupts the partial hash on the first attempt.
        let flaky = FlakyBackend(inner: f.backend)
        let control = RunControl()
        let worker = TransferWorker(backend: flaky, sourceRoot: f.sourceDir, control: control,
                                    verifyChecksums: true, maxRetries: 2)
        let outcome = try await worker.upload(relativePath: "verified.bin", archiveTo: "_SyncFoldr Versions/v")
        #expect(outcome.sha256 == FileHasher.sha256Hex(data))
        #expect(flaky.hashCalls == 2, "Expected one mismatch then success")
        #expect(try Data(contentsOf: f.destDir.appendingPathComponent("verified.bin")) == data)
        await f.cleanup()
    }

    @Test func transferWorkerFailsAfterMaxRetries() async throws {
        let f = try await Fixture.make()
        let local = f.sourceDir.appendingPathComponent("bad.bin")
        try TestUtils.writeData(Data(repeating: 1, count: 1024), to: local)
        let alwaysBroken = FlakyBackend(inner: f.backend, corruptEveryHash: true)
        let worker = TransferWorker(backend: alwaysBroken, sourceRoot: f.sourceDir, control: RunControl(),
                                    verifyChecksums: true, maxRetries: 2)
        do {
            _ = try await worker.upload(relativePath: "bad.bin", archiveTo: "_SyncFoldr Versions/b")
            Issue.record("Expected checksum failure")
        } catch is TransferVerificationError {
            // Expected.
        }
        // Final destination must never be committed when verification fails.
        #expect(!FileManager.default.fileExists(atPath: f.destDir.appendingPathComponent("bad.bin").path))
        #expect(alwaysBroken.hashCalls == 3, "1 initial + 2 retries")
        await f.cleanup()
    }
}

// MARK: - Test doubles

final class ProgressBox: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [Int64] = []
    func append(_ value: Int64) {
        lock.lock(); storage.append(value); lock.unlock()
    }
    var values: [Int64] {
        lock.lock(); defer { lock.unlock() }; return storage
    }
}

/// Wraps a LocalBackend and corrupts the reported partial hash to exercise verification/retry.
final class FlakyBackend: SyncBackend, @unchecked Sendable {
    let inner: LocalBackend
    let corruptEveryHash: Bool
    private let queue = DispatchQueue(label: "flaky")
    private var _hashCalls = 0

    var hashCalls: Int { queue.sync { _hashCalls } }

    init(inner: LocalBackend, corruptEveryHash: Bool = false) {
        self.inner = inner
        self.corruptEveryHash = corruptEveryHash
    }

    var kind: DestinationKind { inner.kind }
    var displayPath: String { inner.displayPath }

    func connect() async throws { try await inner.connect() }
    func disconnect() async { await inner.disconnect() }
    func listTree(excluding patterns: [String]) async throws -> [FileEntry] { try await inner.listTree(excluding: patterns) }
    func diskSpace() async throws -> DiskSpace { try await inner.diskSpace() }
    func partialPath(for relativePath: String) -> String { inner.partialPath(for: relativePath) }
    func partialSize(for relativePath: String) -> Int64 { inner.partialSize(for: relativePath) }
    func upload(_ localURL: URL, to relativePath: String, resumeOffset: Int64,
                progress: @escaping @Sendable (Int64) -> Void) async throws {
        try await inner.upload(localURL, to: relativePath, resumeOffset: resumeOffset, progress: progress)
    }
    func download(_ relativePath: String, to localTempURL: URL, resumeOffset: Int64,
                  progress: @escaping @Sendable (Int64) -> Void) async throws {
        try await inner.download(relativePath, to: localTempURL, resumeOffset: resumeOffset, progress: progress)
    }
    func sha256(partialFor relativePath: String) async throws -> String {
        let callNumber: Int = queue.sync {
            _hashCalls += 1
            return _hashCalls
        }
        let real = try await inner.sha256(partialFor: relativePath)
        if corruptEveryHash || callNumber == 1 {
            return String(repeating: "0", count: 64)
        }
        return real
    }
    func sha256(of relativePath: String) async throws -> String { try await inner.sha256(of: relativePath) }
    func commitPartial(_ relativePath: String) async throws { try await inner.commitPartial(relativePath) }
    func moveItem(from: String, to: String) async throws { try await inner.moveItem(from: from, to: to) }
    func removeItem(_ relativePath: String) async throws { try await inner.removeItem(relativePath) }
    func createDirectory(_ relativePath: String) async throws { try await inner.createDirectory(relativePath) }
    func removeDirectory(_ relativePath: String) async throws { try await inner.removeDirectory(relativePath) }
}
