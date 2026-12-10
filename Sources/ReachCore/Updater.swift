import Foundation
import Security

/// A release version like 1.2.3, compared number by number (so 1.10 is newer than 1.9).
public struct Version: Comparable, CustomStringConvertible {
    private let parts: [Int]

    /// Accepts "1.2.3" and the tag form "v1.2.3".
    public init?(_ text: String) {
        let digits = text.hasPrefix("v") ? text.dropFirst() : Substring(text)
        let parts = digits.split(separator: ".", omittingEmptySubsequences: false).map { part in
            part.allSatisfy { $0.isASCII && $0.isNumber } ? Int(part) : nil
        }
        guard !parts.isEmpty, !parts.contains(nil) else { return nil }
        self.parts = parts.compactMap { $0 }
    }

    public var description: String {
        parts.map(String.init).joined(separator: ".")
    }

    public static func == (a: Version, b: Version) -> Bool {
        !(a < b) && !(b < a)
    }

    public static func < (a: Version, b: Version) -> Bool {
        for i in 0..<max(a.parts.count, b.parts.count) {
            let (x, y) = (i < a.parts.count ? a.parts[i] : 0, i < b.parts.count ? b.parts[i] : 0)
            if x != y { return x < y }
        }
        return false
    }
}

/// The newest release, as GitHub's "latest release" endpoint describes it.
public struct Release: Equatable {
    public let version: Version
    public let download: URL

    private struct Payload: Decodable {
        struct Asset: Decodable {
            let name: String
            let browser_download_url: URL
        }

        let tag_name: String
        let assets: [Asset]
    }

    /// nil when the answer isn't a release with that file attached.
    public init?(github data: Data, asset: String) {
        guard let payload = try? JSONDecoder().decode(Payload.self, from: data),
              let version = Version(payload.tag_name),
              let file = payload.assets.first(where: { $0.name == asset }) else { return nil }
        self.version = version
        download = file.browser_download_url
    }
}

public enum UpdateError: LocalizedError {
    case noAnswer
    case noRelease
    case badDownload
    case notReach
    case notNewer

    public var errorDescription: String? {
        switch self {
        case .noAnswer: return "GitHub didn't answer."
        case .noRelease: return "The newest release has no Reach.zip."
        case .badDownload: return "The download couldn't be unpacked."
        case .notReach: return "The download isn't signed by the developer of this copy of Reach, so it wasn't installed."
        case .notNewer: return "The download isn't newer than this copy of Reach."
        }
    }
}

/// Keeps the app current from its GitHub releases.
///
/// A download is only installed if it satisfies the designated requirement of the copy
/// that's running: same bundle identifier, signed with the same Developer ID. So the
/// feed and the download don't have to be trusted; a tampered one is thrown away.
@MainActor
public final class Updater {
    public nonisolated static let feed = URL(string: "https://api.github.com/repos/petterblaasmo/reach/releases/latest")!
    public nonisolated static let asset = "Reach.zip"

    public let current: Version
    /// A newer version that's downloaded, checked and waiting to be swapped in.
    public private(set) var staged: Version?

    private let bundle: URL
    private let feed: URL
    private let requirement: SecRequirement
    private var stagedApp: URL?

    /// nil for a copy that can't be updated: one that's unsigned or signed ad hoc, as a
    /// build from source is, has no developer to hold a download to.
    public init?(bundle: URL, feed: URL = Updater.feed) {
        var code: SecStaticCode?
        var info: CFDictionary?
        var requirement: SecRequirement?
        guard SecStaticCodeCreateWithPath(bundle as CFURL, [], &code) == errSecSuccess, let code,
              SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
              (info as? [String: Any])?[kSecCodeInfoTeamIdentifier as String] is String,
              SecCodeCopyDesignatedRequirement(code, [], &requirement) == errSecSuccess, let requirement,
              let current = Self.version(of: bundle) else { return nil }
        self.bundle = bundle
        self.feed = feed
        self.requirement = requirement
        self.current = current
    }

    /// Looks for a newer release and, if there is one, downloads and checks it.
    /// Returns its version, or nil when this copy is the newest.
    public func stage() async throws -> Version? {
        let release = try await Self.latest(feed)
        guard release.version > current else { return nil }
        if staged == release.version { return staged }
        let app = try await Self.fetch(release, replacing: bundle, requirement: requirement, newerThan: current)
        discard()
        stagedApp = app
        staged = Self.version(of: app)
        return staged
    }

    /// Swaps the staged version in. The running copy keeps going until it's reopened.
    public func install() throws {
        guard let app = stagedApp else { return }
        defer { discard() }
        _ = try FileManager.default.replaceItemAt(bundle, withItemAt: app)
    }

    private func discard() {
        if let stagedApp { try? FileManager.default.removeItem(at: stagedApp.deletingLastPathComponent()) }
        stagedApp = nil
        staged = nil
    }

    private nonisolated static func version(of bundle: URL) -> Version? {
        let plist = bundle.appendingPathComponent("Contents/Info.plist")
        guard let data = try? Data(contentsOf: plist),
              let info = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let text = info["CFBundleShortVersionString"] as? String else { return nil }
        return Version(text)
    }

    private nonisolated static func latest(_ feed: URL) async throws -> Release {
        let (data, response) = try await URLSession.shared.data(from: feed)
        if let http = response as? HTTPURLResponse, http.statusCode != 200 { throw UpdateError.noAnswer }
        guard let release = Release(github: data, asset: asset) else { throw UpdateError.noRelease }
        return release
    }

    /// Downloads and unpacks the release next to the app, and returns the new app only
    /// if it passes every check.
    private nonisolated static func fetch(_ release: Release, replacing bundle: URL,
                                          requirement: SecRequirement, newerThan current: Version) async throws -> URL {
        let files = FileManager.default
        // On the app's own volume, which is what lets the swap be a single rename.
        let folder = try files.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: bundle, create: true)
        do {
            let (file, response) = try await URLSession.shared.download(from: release.download)
            if let http = response as? HTTPURLResponse, http.statusCode != 200 { throw UpdateError.noAnswer }
            let zip = folder.appendingPathComponent(asset)
            try files.moveItem(at: file, to: zip)

            // Unpacked before it can be checked, so with tar rather than ditto: tar
            // refuses entries that would land outside the folder.
            let tar = Process()
            tar.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
            tar.arguments = ["-xf", zip.path, "-C", folder.path]
            tar.standardOutput = FileHandle.nullDevice
            tar.standardError = FileHandle.nullDevice
            try tar.run()
            tar.waitUntilExit()
            let app = folder.appendingPathComponent(bundle.lastPathComponent)
            guard tar.terminationStatus == 0, files.fileExists(atPath: app.path) else { throw UpdateError.badDownload }

            var code: SecStaticCode?
            let strict = SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSStrictValidate | kSecCSCheckNestedCode)
            guard SecStaticCodeCreateWithPath(app as CFURL, [], &code) == errSecSuccess, let code,
                  SecStaticCodeCheckValidity(code, strict, requirement) == errSecSuccess else { throw UpdateError.notReach }
            // The version inside the signed app, not the one the feed claims, so an old
            // release can't be passed off as an update.
            guard let version = version(of: app), version > current else { throw UpdateError.notNewer }
            return app
        } catch {
            try? files.removeItem(at: folder)
            throw error
        }
    }
}
