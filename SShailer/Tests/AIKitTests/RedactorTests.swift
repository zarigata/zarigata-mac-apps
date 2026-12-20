import XCTest
@testable import AIKit

final class RedactorTests: XCTestCase {
    private func redact(_ text: String) -> Redactor.Result { Redactor.redact(text) }

    func testPlainTextIsUntouched() {
        let result = redact("$ ls -la\ntotal 32\ndrwxr-xr-x  12 zari  staff  384 Dec 20 10:00 .\nerror: permission denied")
        XCTAssertEqual(result.count, 0)
        XCTAssertEqual(result.text, "$ ls -la\ntotal 32\ndrwxr-xr-x  12 zari  staff  384 Dec 20 10:00 .\nerror: permission denied")
    }

    func testAssignmentSecrets() {
        let result = redact("export GITHUB_TOKEN=ghp_abcdefghijklmnopqrstuvwxyz0123\nPASSWORD=hunter2\npassword: hunter3\ndb_password='p w d'")
        XCTAssertTrue(result.count >= 3, "\(result.count) in \(result.text)")
        XCTAssertFalse(result.text.contains("hunter2"))
        XCTAssertFalse(result.text.contains("hunter3"))
        XCTAssertFalse(result.text.contains("p w d"))
        XCTAssertTrue(result.text.contains("PASSWORD=[redacted]"))
        XCTAssertTrue(result.text.contains("password: [redacted]"))
        XCTAssertTrue(result.text.contains("export GITHUB_TOKEN=[redacted]"))
    }

    func testCommandFlagsAndURLs() {
        let result = redact("sshpass -p s3cret ssh box\nmysql -usales -pSale$2024 db\ncurl https://admin:w0rdpass@example.com/x\ncurl --password \"two words\" ok")
        XCTAssertFalse(result.text.contains("s3cret"))
        XCTAssertFalse(result.text.contains("Sale$2024"))
        XCTAssertFalse(result.text.contains("w0rdpass"))
        XCTAssertFalse(result.text.contains("two words"))
        XCTAssertTrue(result.text.contains("sshpass -p [redacted] ssh box"))
        XCTAssertTrue(result.text.contains("mysql -u"))
        let port = redact("ssh -p 22 box")
        XCTAssertEqual(port.text, "ssh -p 22 box")
    }

    func testKnownTokenShapes() {
        let result = redact("aws: AKIAIOSFODNN7EXAMPLE slack xoxb-123456789012-abcdefghij key sk-abcdefghijklmnopqrstuvwxyz\nAuthorization: Bearer eyJhbGciOiJIUzI1NiJ9.eyJzdWIiOiIxMjM0NTY3ODkwIn0.dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk")
        XCTAssertFalse(result.text.contains("AKIAIOSFODNN7EXAMPLE"))
        XCTAssertFalse(result.text.contains("xoxb-123456789012-abcdefghij"))
        XCTAssertFalse(result.text.contains("sk-abcdefghijklmnopqrstuvwxyz"))
        XCTAssertFalse(result.text.contains("eyJhbGci"))
        XCTAssertTrue(result.text.contains("Authorization: Bearer [redacted]"))
    }

    func testPrivateKeyBlock() {
        let pem = "-----BEGIN OPENSSH PRIVATE KEY-----\nb3BlbnNzaC1rZXktdjEAAAAABG5vbmUAAAAEbm9uZQAAAAAAAAABAAABFwAAAAdzc2gtcn\n-----END OPENSSH PRIVATE KEY-----"
        let result = redact("cat key\n\(pem)\nssh-ed25519 AAAAC3NzaC1lZDI1NTE5 public")
        XCTAssertEqual(result.text, "cat key\n[redacted key]\nssh-ed25519 AAAAC3NzaC1lZDI1NTE5 public")
    }

    func testEntropyHeuristicKeepsWordsAndPaths() {
        let result = redact("/Users/zari/Library/Application Support/SShailer/settings.json\npermission denied (publickey,password)")
        XCTAssertEqual(result.count, 0, result.text)
    }

    func testEntropyHeuristicCatchesOpaqueKeys() {
        let result = redact("api_key: 9f8Q7dL2mX4pR6tZ")
        XCTAssertFalse(result.text.contains("9f8Q7dL2mX4pR6tZ"))
    }
}
