import Core
import SwiftUI

/// Looks up the newest GitHub Release on demand (never in the background), so the app opens no
/// connection the user did not ask for.
enum UpdateChecker {
    static let releaseAPI = URL(string: "https://api.github.com/repos/zarigata/zarigata-mac-apps/releases/latest")!

    struct Release {
        let version: String
        let page: URL
    }

    static var currentVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? ""
    }

    /// Date versions such as "2026.12.20" compare number by number; anything else compares as text.
    static func isNewer(_ candidate: String, than current: String) -> Bool {
        let a = candidate.split(separator: ".").compactMap { Int($0) }
        let b = current.split(separator: ".").compactMap { Int($0) }
        if a.count == candidate.split(separator: ".").count, b.count == current.split(separator: ".").count {
            for (p, q) in zip(a, b) where p != q { return p > q }
            return a.count > b.count
        }
        return candidate != current
    }

    static func latest() async throws -> Release {
        var request = URLRequest(url: releaseAPI)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        let (data, _) = try await URLSession.shared.data(for: request)
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let tag = object["tag_name"] as? String,
              let pageString = object["html_url"] as? String, let page = URL(string: pageString)
        else { throw URLError(.badServerResponse) }
        return Release(version: tag.hasPrefix("v") ? String(tag.dropFirst()) : tag, page: page)
    }
}

/// Settings section: version, manual update check, link to the release page.
struct UpdateSection: View {
    @State private var status: String?
    @State private var release: UpdateChecker.Release?
    @State private var checking = false

    var body: some View {
        Section {
            LabeledContent("Version", value: UpdateChecker.currentVersion)
            if let release {
                Link("SShailer \(release.version) is available", destination: release.page)
            }
            Button(checking ? "Checking…" : "Check for updates") {
                checking = true
                Task {
                    defer { checking = false }
                    do {
                        let latest = try await UpdateChecker.latest()
                        if UpdateChecker.isNewer(latest.version, than: UpdateChecker.currentVersion) {
                            release = latest
                            status = nil
                        } else {
                            status = "You're up to date."
                        }
                    } catch {
                        status = "Could not reach GitHub."
                    }
                }
            }
            .disabled(checking)
            if let status { Text(status).font(.callout).foregroundStyle(.secondary) }
        } header: {
            Text("Updates")
        } footer: {
            Text("SShailer never checks on its own; it connects to GitHub only when you click.")
        }
    }
}
