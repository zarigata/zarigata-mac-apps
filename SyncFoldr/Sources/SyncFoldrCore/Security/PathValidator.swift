import Foundation

public enum PathValidationError: Error, LocalizedError, Equatable, Sendable {
    case emptySource
    case sourceNotFound(String)
    case sourceNotDirectory(String)
    case emptyLocalDestination
    case destinationNotDirectory(String)
    case sourceEqualsDestination(String)
    case destinationInsideSource(String, String)
    case sourceInsideDestination(String, String)
    case missingSMBConfig
    case missingSFTPConfig
    case invalidSMBField(String)
    case invalidSFTPField(String)
    case invalidRelativePath(String)
    case invalidPath(String)

    public var errorDescription: String? {
        switch self {
        case .emptySource:
            return "Source folder is empty."
        case let .sourceNotFound(path):
            return "Source folder does not exist: \(path)"
        case let .sourceNotDirectory(path):
            return "Source path is not a folder: \(path)"
        case .emptyLocalDestination:
            return "Destination folder is empty."
        case let .destinationNotDirectory(path):
            return "Destination path is not a folder: \(path)"
        case let .sourceEqualsDestination(path):
            return "Source and destination are the same folder: \(path)"
        case let .destinationInsideSource(dest, source):
            return "Destination (\(dest)) cannot be inside the source folder (\(source))."
        case let .sourceInsideDestination(source, dest):
            return "Source (\(source)) cannot be inside the destination folder (\(dest))."
        case .missingSMBConfig:
            return "SMB destination is missing its configuration."
        case .missingSFTPConfig:
            return "SFTP destination is missing its configuration."
        case let .invalidSMBField(field):
            return "Invalid SMB field: \(field)"
        case let .invalidSFTPField(field):
            return "Invalid SFTP field: \(field)"
        case let .invalidRelativePath(path):
            return "Unsafe relative path: \(path)"
        case let .invalidPath(path):
            return "Invalid path: \(path)"
        }
    }
}

public enum PathValidator {

    // MARK: - Job validation

    /// Rejects empty/missing paths, source that is not a directory, source == destination,
    /// destination inside source or source inside destination, missing SMB/SFTP fields.
    public static func validate(sourcePath: String, destination: Destination) throws {
        guard !sourcePath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw PathValidationError.emptySource
        }
        guard !sourcePath.contains("\0") else {
            throw PathValidationError.invalidPath(sourcePath)
        }

        let sourceExpanded = (sourcePath as NSString).expandingTildeInPath
        let sourceURL = URL(fileURLWithPath: sourceExpanded).standardizedFileURL
        var isDirectory: ObjCBool = false
        let exists = FileManager.default.fileExists(atPath: sourceURL.path, isDirectory: &isDirectory)
        guard exists else {
            throw PathValidationError.sourceNotFound(sourceURL.path)
        }
        guard isDirectory.boolValue else {
            throw PathValidationError.sourceNotDirectory(sourceURL.path)
        }

        switch destination.kind {
        case .local:
            guard let localPath = destination.localPath,
                  !localPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw PathValidationError.emptyLocalDestination
            }
            guard !localPath.contains("\0") else {
                throw PathValidationError.invalidPath(localPath)
            }
            let destExpanded = (localPath as NSString).expandingTildeInPath
            let destURL = URL(fileURLWithPath: destExpanded).standardizedFileURL
            var destIsDir: ObjCBool = false
            let destExists = FileManager.default.fileExists(atPath: destURL.path, isDirectory: &destIsDir)
            if destExists && !destIsDir.boolValue {
                throw PathValidationError.destinationNotDirectory(destURL.path)
            }

            let sourceCanonical = canonicalPath(sourceURL)
            let destCanonical = destExists ? canonicalPath(destURL) : canonicalizeExistingAncestor(destURL)
            if sourceCanonical == destCanonical {
                throw PathValidationError.sourceEqualsDestination(sourceCanonical)
            }
            if isDescendant(destCanonical, of: sourceCanonical) {
                throw PathValidationError.destinationInsideSource(destCanonical, sourceCanonical)
            }
            if isDescendant(sourceCanonical, of: destCanonical) {
                throw PathValidationError.sourceInsideDestination(sourceCanonical, destCanonical)
            }

        case .smb:
            guard let smb = destination.smb else {
                throw PathValidationError.missingSMBConfig
            }
            let host = smb.host.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !host.isEmpty, !host.contains("/"), !host.contains("\0"),
                  !host.contains(where: { $0.isWhitespace }) else {
                throw PathValidationError.invalidSMBField("host")
            }
            let share = smb.share.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !share.isEmpty, !share.contains("/"), !share.contains("\0") else {
                throw PathValidationError.invalidSMBField("share")
            }
            let username = smb.username.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !username.isEmpty, !username.contains("\0") else {
                throw PathValidationError.invalidSMBField("username")
            }
            if !smb.subpath.isEmpty {
                guard isSafeRelativePath(smb.subpath) else {
                    throw PathValidationError.invalidSMBField("subpath")
                }
            }

        case .sftp:
            guard let sftp = destination.sftp else {
                throw PathValidationError.missingSFTPConfig
            }
            let host = sftp.host.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !host.isEmpty, !host.contains("/"), !host.contains("\0"),
                  !host.contains(where: { $0.isWhitespace }) else {
                throw PathValidationError.invalidSFTPField("host")
            }
            let username = sftp.username.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !username.isEmpty, !username.contains("\0"),
                  !username.contains(where: { $0.isWhitespace }) else {
                throw PathValidationError.invalidSFTPField("username")
            }
            guard sftp.port >= 1, sftp.port <= 65535 else {
                throw PathValidationError.invalidSFTPField("port")
            }
            guard !sftp.remotePath.isEmpty, !sftp.remotePath.contains("\0") else {
                throw PathValidationError.invalidSFTPField("remotePath")
            }
            guard sftp.remotePath.hasPrefix("/") else {
                throw PathValidationError.invalidSFTPField("remotePath (must be absolute)")
            }
            let components = sftp.remotePath.split(separator: "/", omittingEmptySubsequences: false)
            if components.contains(where: { $0 == ".." }) {
                throw PathValidationError.invalidSFTPField("remotePath")
            }
            if let identity = sftp.identityFile {
                guard !identity.isEmpty, !identity.contains("\0") else {
                    throw PathValidationError.invalidSFTPField("identityFile")
                }
            }
        }
    }

    // MARK: - Relative path safety

    /// A safe relative path uses `/` separators, is not empty, is not absolute, has no
    /// empty, `.` or `..` components, no NUL bytes and no trailing slash.
    public static func isSafeRelativePath(_ path: String) -> Bool {
        guard !path.isEmpty, !path.contains("\0") else { return false }
        guard !path.hasPrefix("/"), !path.hasSuffix("/") else { return false }
        for component in path.split(separator: "/", omittingEmptySubsequences: false) {
            if component.isEmpty || component == "." || component == ".." { return false }
        }
        return true
    }

    /// Joins a validated relative path under an absolute root URL without allowing escape.
    public static func resolve(relativePath: String, under root: URL) throws -> URL {
        guard isSafeRelativePath(relativePath) else {
            throw PathValidationError.invalidRelativePath(relativePath)
        }
        let rootURL = root.standardizedFileURL
        let candidate = rootURL.appendingPathComponent(relativePath).standardizedFileURL
        let rootPath = rootURL.path.hasSuffix("/") ? String(rootURL.path.dropLast()) : rootURL.path
        let candidatePath = candidate.path
        guard candidatePath.hasPrefix(rootPath + "/") else {
            throw PathValidationError.invalidRelativePath(relativePath)
        }
        return candidate
    }

    // MARK: - Helpers

    public static func canonicalPath(_ url: URL) -> String {
        let resolved = url.resolvingSymlinksInPath().standardizedFileURL
        return stripTrailingSlash(resolved.path)
    }

    /// Resolves symlinks of the deepest existing ancestor so a not-yet-created destination can be compared.
    static func canonicalizeExistingAncestor(_ url: URL) -> String {
        var current = url.standardizedFileURL
        var tail: [String] = []
        let fm = FileManager.default
        while current.path != "/" && !fm.fileExists(atPath: current.path) {
            tail.insert(current.lastPathComponent, at: 0)
            current.deleteLastPathComponent()
        }
        let base = fm.fileExists(atPath: current.path)
            ? canonicalPath(current)
            : stripTrailingSlash(current.path)
        var result = base
        for component in tail {
            if result.hasSuffix("/") {
                result += component
            } else {
                result += "/" + component
            }
        }
        return stripTrailingSlash(result)
    }

    static func stripTrailingSlash(_ path: String) -> String {
        var p = path
        while p.count > 1 && p.hasSuffix("/") { p.removeLast() }
        return p
    }

    /// True when `child` is strictly inside `parent`.
    public static func isDescendant(_ child: String, of parent: String) -> Bool {
        let c = stripTrailingSlash(child)
        let p = stripTrailingSlash(parent)
        if p == "/" { return c != "/" && c.hasPrefix("/") }
        return c.hasPrefix(p + "/")
    }
}
