import Foundation
import Testing
@testable import Core

struct GuardImportTests {
    @Test func commandGuardFlagsDestructiveLinesOnly() {
        #expect(InputGuard.commandRisk("rm -rf /") != nil)
        #expect(InputGuard.commandRisk("sudo rm -rf ~") != nil)
        #expect(InputGuard.commandRisk("echo hi && rm -rf $HOME") != nil)
        #expect(InputGuard.commandRisk("dd if=/dev/zero of=/dev/disk2 bs=1m") != nil)
        #expect(InputGuard.commandRisk("git push --force origin main") != nil)
        #expect(InputGuard.commandRisk("git branch -D main") != nil)
        #expect(InputGuard.commandRisk("sudo -u root rm -rf /") != nil)
        #expect(InputGuard.commandRisk("rm -rf -- /") != nil)
        #expect(InputGuard.commandRisk("find / -name '*.tmp' -delete") != nil)
        #expect(InputGuard.commandRisk("git push origin +main") != nil)
        #expect(InputGuard.commandRisk(":(){ :|:& };:") != nil)
        #expect(InputGuard.commandRisk("ls -la") == nil)
        #expect(InputGuard.commandRisk("ssh -p 22 box") == nil)
        #expect(InputGuard.commandRisk("git branch -d topic") == nil)
        #expect(InputGuard.commandRisk("git push --force-with-lease origin main") == nil)
    }

    @Test func pasteReportAsksForReviewOnlyWhenNeeded() {
        let two = InputGuard.pasteReport("echo one\necho two")
        #expect(two.lines == 2 && two.needsReview)
        #expect(InputGuard.pasteReport("ls").needsReview == false)
        let hidden = InputGuard.pasteReport("ls\u{202E}rm -rf /")
        #expect(hidden.hiddenCharacters == 1 && hidden.needsReview)
        let controls = InputGuard.pasteReport("ls\u{03}whoami")
        #expect(controls.controlCharacters == 1 && controls.needsReview)
        let risky = InputGuard.pasteReport("make clean; rm -rf /")
        #expect(risky.risks.isEmpty == false && risky.needsReview)
        let carriage = InputGuard.pasteReport("ls\rfind / -delete\r")
        #expect(carriage.controlCharacters == 2 && carriage.risks.isEmpty == false && carriage.needsReview)
        #expect(InputGuard.pasteReport("echo one\n").runsImmediately)
        let crlf = InputGuard.pasteReport("echo one\r\nrm -rf /\r\n")
        #expect(crlf.lines == 2 && crlf.runsImmediately && crlf.risks.isEmpty == false)
    }

    @Test func sshConfigImportReadsHostsKeysAndForwards() {
        let parsed = HostImport.sshConfig("""
        # comment
        Include ~/.ssh/work/*
        Host web prod
            HostName web.internal
            User deploy
            Port 2222
            IdentityFile ~/.ssh/id_work
            LocalForward 8080 localhost:80
            DynamicForward 1080
            ProxyJump bastion
        Host *.example.com
            User root
        Match host laptop
            User me
        Host laptop
            HostName 10.0.0.5
        """)
        #expect(parsed.hosts.count == 2)
        let web = parsed.hosts.first { $0.name == "web" }
        #expect(web?.hostname == "web.internal" && web?.port == 2222 && web?.username == "deploy")
        #expect(web?.auth.first == .keyFile(path: NSHomeDirectory() + "/.ssh/id_work"))
        #expect(web?.forwards.map(\.summary) == ["8080 → localhost:80", "1080 (SOCKS5)"])
        #expect(web?.notes.contains("bastion") == true)
        #expect(parsed.skipped.count == 3)
        #expect(parsed.hosts.last?.name == "laptop")
        #expect(HostImport.bindPort("[::1]:8080").0 == "::1")
        #expect(HostImport.bindPort("*:8080").0 == "127.0.0.1")
        #expect(HostImport.bindPort("8080").0 == "127.0.0.1")
        #expect(HostImport.bindPort("0.0.0.0:8080").0 == "0.0.0.0")
        #expect(HostImport.bindPort("8080").1 == 8080)
    }

    @Test func puttyRegistryImportKeepsSSHSessionsOnly() throws {
        let registry = """
        Windows Registry Editor Version 5.00

        [HKEY_CURRENT_USER\\Software\\SimonTatham\\PuTTY\\Sessions\\My%20Server]
        "HostName"="server.example.com"
        "PortNumber"=dword:00000016
        "UserName"="alice"
        "Protocol"=dword:00000005
        "PublicKeyFile"=hex:43:3a:5c:6b:65:79:2e:70:70:6b:00

        [HKEY_CURRENT_USER\\Software\\SimonTatham\\PuTTY\\Sessions\\Old%20Telnet]
        "HostName"="old.example.com"
        "Protocol"=dword:00000001

        [HKEY_CURRENT_USER\\Software\\SimonTatham\\PuTTY\\Sessions\\Bare]
        "UserName"="bob"

        [HKEY_CURRENT_USER\\Software\\SimonTatham\\PuTTY\\Default%20Settings]
        "HostName"="ignored"
        """
        let parsed = HostImport.puttyRegistry(registry)
        #expect(parsed.hosts.count == 1)
        #expect(parsed.hosts.first?.name == "My Server")
        #expect(parsed.hosts.first?.hostname == "server.example.com" && parsed.hosts.first?.port == 22)
        #expect(parsed.hosts.first?.username == "alice")
        #expect(parsed.skipped.count == 2)
        #expect(HostImport.decodePuttyHex("43:3a:5c:6b:65:79:00") == "C:\\key")
    }
}
