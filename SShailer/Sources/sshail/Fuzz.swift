import AgentKit
import AIKit
import Core
import CryptoKit
import Foundation
import KeyOps
import VaultCore

/// Mutation fuzzing of every parser that reads data this app does not control: vault files from a USB
/// stick, key files, ssh_config and PuTTY registry text, agent messages, terminal text. Damage must
/// come back as an error or a refused request, never as a trap or a hang.
struct Fuzzer {
    struct Target {
        let name: String
        let seeds: [Data]
        /// Returns true when the parser accepted the input.
        let run: (Data) throws -> Bool
    }

    /// xorshift64*: the same seed reproduces the same sequence.
    var state: UInt64
    mutating func next() -> UInt64 {
        state ^= state >> 12
        state ^= state << 25
        state ^= state >> 27
        return state &* 2685821657736338717
    }
    mutating func below(_ bound: Int) -> Int { bound <= 1 ? 0 : Int(next() % UInt64(bound)) }

    static let operationCount = 7

    static func mutate(_ seed: Data, operation: Int, rand: inout Fuzzer) -> Data {
        var data = seed
        if data.isEmpty { data = Data([UInt8(rand.below(256))]) }
        let index = rand.below(data.count)
        switch operation {
        case 0: data[index] ^= UInt8(1 << rand.below(8))                        // flip one bit
        case 1: data[index] = UInt8(rand.below(256))                           // random byte
        case 2: data = Data(data.prefix(index))                                // truncate
        case 3: data[index] = rand.below(2) == 0 ? 0x00 : 0xFF                 // zero or fill
        case 4:                                                                 // insert random bytes
            var insert = Data()
            for _ in 0..<1 + rand.below(16) { insert.append(UInt8(rand.below(256))) }
            data.insert(contentsOf: insert, at: index)
        case 5:                                                                 // delete a run
            let length = 1 + rand.below(min(16, data.count - index))
            data.removeSubrange(index..<index + length)
        default:                                                                // copy a run elsewhere
            guard data.count > 4 else { break }
            let a = rand.below(data.count - 2), b = rand.below(data.count - 2)
            let length = 1 + rand.below(min(8, data.count - max(a, b)))
            data.replaceSubrange(a..<a + length, with: data[b..<b + length])
        }
        return data
    }
}

func fuzzTargets(work: URL) async throws -> [Fuzzer.Target] {
    let env = ProcessInfo.processInfo.environment
    var targets: [Fuzzer.Target] = []

    // Vault header: a real file from a fast KDF, then damaged.
    let vaultURL = work.appendingPathComponent("fuzz.ssvlt")
    let vault = try await Vault.create(url: vaultURL, name: "fuzz", password: Secret("fuzz-password"), kdf: .fast)
    vault.upsert(VaultRecord(id: UUID(), kind: .host, clock: 1, updatedAt: .now, body: Data("x".utf8)))
    try vault.save()
    let vaultBytes = try Data(contentsOf: vaultURL)
    let headerBytes = try Vault.parse(vaultBytes).headerBytes
    targets.append(Fuzzer.Target(name: "vault header", seeds: [vaultBytes]) { _ = try Vault.parse($0); return true })

    // Vault payload: the plaintext is damaged, then sealed with a key the parser is given. This is what
    // someone who knows the password can put inside a vault.
    let masterKey = SymmetricKey(size: .bits256)
    let keyData = masterKey.withUnsafeBytes { Data($0) }
    let record = VaultRecord(id: UUID(), kind: .key, clock: 2, updatedAt: .now, body: Data("k".utf8))
    let plaintext = try PropertyListEncoder().encode([record])
    let seal: (Data) throws -> Data = { text in
        guard let combined = try AES.GCM.seal(text, using: masterKey, authenticating: headerBytes).combined else {
            throw VaultError.corrupted("seal")
        }
        return combined
    }
    targets.append(Fuzzer.Target(name: "vault payload", seeds: [try seal(plaintext)]) { data in
        _ = try Vault.decrypt(data, masterKey: keyData, headerBytes: headerBytes)
        return true
    })

    // Private keys in every format KeyOps reads.
    var keySeeds: [Data] = []
    for kind in [KeyGeneration.ed25519, .ecdsa256] {
        keySeeds.append(try SSHKey.generate(kind, comment: "fuzz", passphrase: nil).privateKeyPEM)
    }
    if let path = env["SPIKE_KEY"], let openssh = try? Data(contentsOf: URL(fileURLWithPath: path)) { keySeeds.append(openssh) }
    if let dir = env["SPIKE_PPK_DIR"] {
        for url in (try? FileManager.default.contentsOfDirectory(at: URL(fileURLWithPath: dir), includingPropertiesForKeys: nil)) ?? []
        where url.pathExtension == "ppk" {
            if let ppk = try? Data(contentsOf: url) { keySeeds.append(ppk) }
        }
    }
    targets.append(Fuzzer.Target(name: "key files", seeds: keySeeds) { _ = try SSHKey.inspect($0); return true })

    // Import text.
    let config = """
    Host web01
        HostName 10.0.0.5
        User deploy
        Port 2222
        IdentityFile ~/.ssh/id_fuzz
        LocalForward 8080 localhost:80
        ProxyJump jump

    Host db*
        User admin
    """
    let registry = """
    Windows Registry Editor Version 5.00

    [HKEY_CURRENT_USER\\Software\\SimonTatham\\PuTTY\\Sessions\\My%20Server]
    "HostName"="example.com"
    "UserName"="root"
    "PortNumber"=dword:00000016
    "Protocol"="ssh"

    [HKEY_CURRENT_USER\\Software\\SimonTatham\\PuTTY\\Sessions\\other]
    "Protocol"="serial"
    """
    targets.append(Fuzzer.Target(name: "ssh_config", seeds: [Data(config.utf8)]) { _ = HostImport.sshConfig(String(decoding: $0, as: UTF8.self)); return true })
    targets.append(Fuzzer.Target(name: "PuTTY registry", seeds: [Data(registry.utf8)]) { _ = HostImport.puttyRegistry(String(decoding: $0, as: UTF8.self)); return true })
    targets.append(Fuzzer.Target(name: "PuTTY hex", seeds: [Data("4E:61:6D:65:00:00:65:6D".utf8)]) { data in
        guard let text = String(data: data, encoding: .utf8) else { return false }
        _ = HostImport.decodePuttyHex(text)
        return true
    })

    // Recovery phrase and terminal text.
    targets.append(Fuzzer.Target(name: "mnemonic", seeds: [Data(Mnemonic.generate().utf8)]) { text in
        _ = try Mnemonic.validated(String(decoding: text, as: UTF8.self))
        return true
    })
    targets.append(Fuzzer.Target(name: "command guard", seeds: [Data("cd app && git push --force\necho done".utf8)]) { text in
        _ = InputGuard.pasteReport(String(decoding: text, as: UTF8.self))
        return true
    })
    targets.append(Fuzzer.Target(name: "redactor", seeds: [Data("export PASSWORD=hunter2\ncurl -H 'Authorization: Bearer abc' https://x".utf8)]) { text in
        _ = Redactor.redact(String(decoding: text, as: UTF8.self))
        return true
    })

    // Agent protocol: identities (type 11) and a sign request (type 13) for a key the agent lacks.
    let identities = Data([11])
    var sign = Data([13])
    for part in [Data("ecdsa-sha2-nistp256".utf8), Data(repeating: 7, count: 64), Data(repeating: 9, count: 32)] {
        Swift.withUnsafeBytes(of: UInt32(part.count).bigEndian) { sign.append(contentsOf: $0) }
        sign.append(part)
    }
    sign.append(contentsOf: [0, 0, 0, 0])
    targets.append(Fuzzer.Target(name: "agent messages", seeds: [identities, sign]) { data in
        !SSHAgentServer.reply(to: data, identities: []).isEmpty
    })
    return targets
}

func fuzz() async {
    setvbuf(stdout, nil, _IONBF, 0)
    let env = ProcessInfo.processInfo.environment
    let seconds = Double(env["SPIKE_FUZZ_SECONDS"] ?? "15") ?? 15
    let work = URL(fileURLWithPath: env["SPIKE_FUZZ_DIR"] ?? NSTemporaryDirectory() + "sshail-fuzz")
    try? FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
    var targets: [Fuzzer.Target]
    do { targets = try await fuzzTargets(work: work) } catch { print("✘ fuzz seeds — \(error)"); exit(1) }

    // A crash leaves the last input here; SPIKE_FUZZ_REPLAY runs that file once.
    if let replay = env["SPIKE_FUZZ_REPLAY"], let trace = try? String(contentsOfFile: replay, encoding: .utf8) {
        let lines = trace.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
        let head = lines[0].split(separator: " ").compactMap { Int($0) }
        let input = Data(base64Encoded: lines.count > 1 ? lines[1] : "") ?? Data()
        print("replaying \(targets[head[0]].name) seed \(head[1]) operation \(head[2]) (\(input.count) bytes)")
        do { print("  accepted: \(try targets[head[0]].run(input))") } catch { print("  refused: \(error)") }
        exit(0)
    }

    // Mutating input the parser already refuses would stay on the early-exit path, so keep the seeds it takes.
    for t in targets.indices {
        var kept: [Data] = []
        for seed in targets[t].seeds {
            if (try? targets[t].run(seed)) == true { kept.append(seed) }
            else { print("  note: \(targets[t].name) refuses a seed; it is not fuzzed") }
        }
        targets[t] = Fuzzer.Target(name: targets[t].name, seeds: kept, run: targets[t].run)
    }

    var rand = Fuzzer(state: UInt64(env["SPIKE_FUZZ_SEED"] ?? "") ?? 0x9E3779B97F4A7C15)
    let trace = work.appendingPathComponent("last.txt")
    var iterations = [Int](repeating: 0, count: targets.count)
    var accepted = [Int](repeating: 0, count: targets.count)
    var slow = 0
    var ok = true
    let started = Date()
    while Date().timeIntervalSince(started) < seconds {
        for (t, target) in targets.enumerated() {
            guard !target.seeds.isEmpty else { ok = false; continue }
            let seed = rand.below(target.seeds.count)
            let operation = rand.below(Fuzzer.operationCount)
            let input = Fuzzer.mutate(target.seeds[seed], operation: operation, rand: &rand)
            try? "\(t) \(seed) \(operation)\n\(input.base64EncodedString())".write(to: trace, atomically: true, encoding: .utf8)
            let call = Date()
            do { if try target.run(input) { accepted[t] += 1 } } catch {}
            iterations[t] += 1
            let elapsed = Date().timeIntervalSince(call)
            if elapsed > 0.5 {
                slow += 1
                print("  slow: \(target.name) took \(Int(elapsed * 1000)) ms (\(input.count) bytes)")
            }
        }
    }
    for (t, target) in targets.enumerated() {
        print("  \(target.name): \(iterations[t]) inputs, \(accepted[t]) accepted, \(target.seeds.count) seeds")
    }
    let total = iterations.reduce(0, +)
    print("FUZZ SELF-TEST \(ok && slow == 0 ? "PASSED" : "FAILED") — \(total) damaged inputs, no crash\(slow == 0 ? "" : ", \(slow) slow calls")")
    exit(ok && slow == 0 ? 0 : 1)
}
