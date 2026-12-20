import Foundation
import Testing
@testable import SyncFoldrCore

@Suite("SFTPCommandBuilder")
struct SFTPCommandBuilderTests {

    @Test func shellQuote() {
        #expect(SFTPCommandBuilder.shellQuote("/tmp/a b.txt") == "'/tmp/a b.txt'")
        #expect(SFTPCommandBuilder.shellQuote("it's.txt") == "'it'\\''s.txt'")
        #expect(SFTPCommandBuilder.shellQuote("$(rm -rf /)") == "'$(rm -rf /)'")
        #expect(SFTPCommandBuilder.shellQuote("a;b") == "'a;b'")
    }

    @Test func sftpQuote() {
        #expect(SFTPCommandBuilder.sftpQuote("/a/b.txt") == "\"/a/b.txt\"")
        #expect(SFTPCommandBuilder.sftpQuote("/a/\"q\"\\b") == "\"/a/\\\"q\\\"\\\\b\"")
    }

    @Test func commonOptionsAndPorts() {
        let defaultConfig = SFTPConfig(host: "h", username: "u", remotePath: "/r")
        let ssh = SFTPCommandBuilder.sshArguments(config: defaultConfig, remoteCommand: "echo hi")
        #expect(Array(ssh.prefix(4)) == ["-o", "BatchMode=yes", "-o", "ConnectTimeout=10"])
        #expect(!ssh.contains("-p"))
        #expect(!ssh.contains("-i"))
        #expect(Array(ssh.suffix(2)) == ["u@h", "echo hi"])

        let custom = SFTPConfig(host: "h", port: 2222, username: "u", remotePath: "/r", identityFile: "/keys/id_ed25519")
        let sshCustom = SFTPCommandBuilder.sshArguments(config: custom, remoteCommand: "ls")
        #expect(sshCustom.contains("-p"))
        #expect(sshCustom.contains("2222"))
        #expect(sshCustom.contains("-i"))
        #expect(sshCustom.contains("/keys/id_ed25519"))
        #expect(sshCustom.last == "ls")

        // sftp uses -P for port and -b - for stdin batch.
        let sftpArgs = SFTPCommandBuilder.sftpArguments(config: custom)
        #expect(sftpArgs.contains("-P"))
        #expect(sftpArgs.contains("2222"))
        #expect(sftpArgs.contains("BatchMode=yes"))
        #expect(sftpArgs[sftpArgs.count - 3] == "-b")
        #expect(sftpArgs[sftpArgs.count - 2] == "-")
        #expect(sftpArgs.last == "u@h")
        #expect(!sftpArgs.contains("-p"))
    }

    @Test func remotePathJoin() {
        #expect(SFTPCommandBuilder.remotePath(root: "/srv/backup", relativePath: "a/b.txt") == "/srv/backup/a/b.txt")
        #expect(SFTPCommandBuilder.remotePath(root: "/srv/backup/", relativePath: "a/b.txt") == "/srv/backup/a/b.txt")
    }

    @Test func uploadDownloadCommitBatches() {
        let upload = SFTPCommandBuilder.uploadBatch(remotePartialPath: "/r/dir/.abc.syncfoldr-part",
                                                    localSourcePath: "/Local/My File.txt")
        #expect(upload.contains("-mkdir \"/r/dir\""))
        #expect(upload.contains("reput \"/Local/My File.txt\" \"/r/dir/.abc.syncfoldr-part\""))
        #expect(upload.hasSuffix("\n"))

        let download = SFTPCommandBuilder.downloadBatch(remotePath: "/r/a b.txt", localTempPath: "/tmp/x")
        #expect(download == "reget \"/r/a b.txt\" \"/tmp/x\"\n")

        let commit = SFTPCommandBuilder.commitBatch(remotePartialPath: "/r/.p.syncfoldr-part", remoteFinalPath: "/r/f.txt")
        #expect(commit == "rename \"/r/.p.syncfoldr-part\" \"/r/f.txt\"\n")
    }

    @Test func shasumAndStatAndCommands() {
        #expect(SFTPCommandBuilder.shasumCommand(path: "/r/a'b").contains("'\\''"))
        #expect(SFTPCommandBuilder.shasumCommand(path: "/r/a").contains("shasum -a 256 --"))
        #expect(SFTPCommandBuilder.partialStatCommand(path: "/r/p").contains("wc -c"))
        #expect(SFTPCommandBuilder.dfCommand(path: "/r").contains("df -kP -- '/r'"))
        #expect(SFTPCommandBuilder.mvCommand(from: "/r/a b", to: "/r/c d").contains("mv -f -- '/r/a b' '/r/c d'"))
        #expect(SFTPCommandBuilder.rmCommand(path: "/r/x").hasPrefix("rm -f -- "))
        #expect(SFTPCommandBuilder.mkdirCommand(directory: "/r/x").hasPrefix("mkdir -p -- "))
        #expect(SFTPCommandBuilder.rmdirCommand(path: "/r/x").hasPrefix("rm -rf -- "))
    }

    @Test func parseShasum() {
        let hash = String(repeating: "a", count: 64)
        #expect(SFTPCommandBuilder.parseShasum("\(hash)  /remote/file.txt\n") == hash)
        #expect(SFTPCommandBuilder.parseShasum("\(hash.uppercased())  /file") == hash)
        #expect(SFTPCommandBuilder.parseShasum("not a hash") == nil)
        #expect(SFTPCommandBuilder.parseShasum("") == nil)
    }

    @Test func parseListOutput() {
        let root = "/srv/backup"
        let output = """
        12|1700000000|/srv/backup/a.txt
        34|1700000100|/srv/backup/dir/b c.txt
        56|1700000200|/srv/backup/z.txt
        """
        let entries = SFTPCommandBuilder.parseListOutput(output, root: root)
        #expect(entries.count == 3)
        #expect(entries[0].relativePath == "a.txt")
        #expect(entries[0].size == 12)
        #expect(entries[0].modified == Date(timeIntervalSince1970: 1700000000))
        #expect(entries[1].relativePath == "dir/b c.txt")
        #expect(entries[2].relativePath == "z.txt")
    }

    @Test func parseListOutputIgnoresGarbage() {
        let output = """
        garbage line
        12|1700000000|/r/a.txt
        13|notanumber|/r/b.txt
        """
        let entries = SFTPCommandBuilder.parseListOutput(output, root: "/r")
        #expect(entries.map(\.relativePath) == ["a.txt"])
    }

    @Test func parseDFOutput() {
        let output = """
        Filesystem 1024-blocks      Used Available Capacity Mounted on
        /dev/disk3s1  1000000  400000    600000      40% /System/Volumes/Data
        """
        let space = SFTPCommandBuilder.parseDFOutput(output)
        let expectedTotal: Int64 = 1_000_000 * 1024
        let expectedFree: Int64 = 600_000 * 1024
        #expect(space?.totalBytes == expectedTotal)
        #expect(space?.freeBytes == expectedFree)
        #expect(SFTPCommandBuilder.parseDFOutput("nonsense") == nil)
    }

    @Test func parseDFOutputRealSample() {
        // Real macOS `df -kP` output uses a different column width.
        let output = "Filesystem 1024-blocks      Used Available Capacity Mounted on\n/dev/disk3s1  1000000  400000    600000      40% /System/Volumes/Data\n"
        let space = SFTPCommandBuilder.parseDFOutput(output)
        let expectedTotal: Int64 = 1_000_000 * 1024
        let expectedFree: Int64 = 600_000 * 1024
        #expect(space?.totalBytes == expectedTotal)
        #expect(space?.freeBytes == expectedFree)
    }

    @Test func authFailureDetection() {
        #expect(SFTPCommandBuilder.isAuthFailure("Permission denied (publickey)."))
        #expect(SFTPCommandBuilder.isAuthFailure("Host key verification failed."))
        #expect(!SFTPCommandBuilder.isAuthFailure("No such file or directory"))
    }

    @Test func smbHelpers() {
        #expect(SMBBackend.parseIsMounted(mountOutput: "//u@h/s on /Users/x/Library/Application Support/SyncFoldr/mounts/abc (smbfs, nodev, nosuid, mounted by x)",
                                          mountPoint: "/Users/x/Library/Application Support/SyncFoldr/mounts/abc"))
        #expect(!SMBBackend.parseIsMounted(mountOutput: "//u@h/s on /other (smbfs)",
                                           mountPoint: "/Users/x/Library/Application Support/SyncFoldr/mounts/abc"))
        #expect(SMBBackend.encodeCredential("p@ss word") == "p%40ss%20word")
        #expect(SMBBackend.redact("error with secret123", secret: "secret123") == "error with ••••")
    }

    @Test func partialRelativePathAndStem() {
        #expect(FileHasher.partialRelativePath(for: "a.txt") == ".\(FileHasher.partialStem(for: "a.txt")).syncfoldr-part")
        #expect(FileHasher.partialRelativePath(for: "dir/sub/a.txt").hasPrefix("dir/sub/."))
        #expect(FileHasher.partialRelativePath(for: "dir/sub/a.txt").hasSuffix(".syncfoldr-part"))
        #expect(FileHasher.partialStem(for: "a.txt").count == 16)
        #expect(FileHasher.partialStem(for: "a.txt") != FileHasher.partialStem(for: "b.txt"))
    }

    @Test func excludeMatcherAlwaysExcludes() {
        let matcher = ExcludeMatcher(patterns: [".DS_Store"])
        #expect(matcher.isExcluded(relativePath: "._foo"))
        #expect(matcher.isExcluded(relativePath: "dir/._foo"))
        #expect(matcher.isExcluded(relativePath: "dir/.x.syncfoldr-part"))
        #expect(matcher.isExcluded(relativePath: ".syncfoldr-probe/bench"))
        #expect(matcher.isExcluded(relativePath: "sub/.DS_Store"))
        #expect(!matcher.isExcluded(relativePath: "sub/normal.txt"))
    }

    @Test func sftpBackendNotConnectedThrows() async {
        let backend = SFTPBackend(config: SFTPConfig(host: "example.invalid", username: "u", remotePath: "/r"))
        #expect(backend.partialSize(for: "a.txt") == 0)
        do {
            _ = try await backend.listTree()
            Issue.record("Expected notConnected")
        } catch let error as BackendError {
            #expect(error == .notConnected)
        } catch {
            Issue.record("Unexpected error: \(error)")
        }
        // Unsafe paths are rejected even before connecting.
        #expect(throws: BackendError.self) {
            _ = try backend.remoteURL(relativePath: "../x")
        }
    }

    @Test func folderWatcherManualFire() async throws {
        let dir = TestUtils.makeTempDir("watcher")
        defer { try? FileManager.default.removeItem(at: dir) }
        let counter = CounterBox()
        let watcher = FolderWatcher(path: dir, debounceSeconds: 0.1, fallbackScanSeconds: 0, onChange: {
            counter.increment()
        })
        watcher.start()
        #expect(watcher.isRunning)
        watcher.fireChange()
        // Poll until the background callback lands.
        var waited = 0.0
        while counter.value == 0 && waited < 2.0 {
            try await Task.sleep(nanoseconds: 20_000_000)
            waited += 0.02
        }
        // >= 1: FSEvents may also report the temp folder this test just created.
        #expect(counter.value >= 1)
        watcher.stop()
        #expect(!watcher.isRunning)
    }

    @Test func folderWatcherObservesFileSystemChanges() async throws {
        let dir = TestUtils.makeTempDir("watcher-fs")
        defer { try? FileManager.default.removeItem(at: dir) }
        let counter = CounterBox()
        let watcher = FolderWatcher(path: dir, debounceSeconds: 0.2, fallbackScanSeconds: 0, onChange: {
            counter.increment()
        })
        watcher.start()
        defer { watcher.stop() }
        // Give the FSEvents stream a moment to attach, then create a file.
        try await Task.sleep(nanoseconds: 400_000_000)
        try TestUtils.write("change", to: dir.appendingPathComponent("new.txt"))
        var waited = 0.0
        while counter.value == 0 && waited < 5.0 {
            try await Task.sleep(nanoseconds: 50_000_000)
            waited += 0.05
        }
        #expect(counter.value >= 1, "Expected FSEvents callback")
    }
}

final class CounterBox: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    func increment() { lock.lock(); count += 1; lock.unlock() }
    func set(_ n: Int) { lock.lock(); count = n; lock.unlock() }
    var value: Int { lock.lock(); defer { lock.unlock() }; return count }
}
