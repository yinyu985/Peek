import Foundation

struct PeekRelease: Codable, Equatable {
    static let project = URL(string:"https://github.com/yinyu985/Peek")!
    static let latest = URL(string:"https://api.github.com/repos/yinyu985/Peek/releases/latest")!
    #if arch(arm64)
    private static let architecture = "arm64"
    #else
    private static let architecture = "x86_64"
    #endif

    let version: String
    let hasInstaller: Bool

    private static func components(_ version: String) throws -> [Int] {
        let parts = version.split(separator:".",omittingEmptySubsequences:false)
        let numbers = parts.compactMap { Int($0) }
        guard parts.count == 3,numbers.count == 3,
              zip(parts,numbers).allSatisfy({ $1 >= 0 && String($1) == $0 }) else { throw URLError(.cannotParseResponse) }
        return numbers
    }

    func isNewer(than installed: String) throws -> Bool {
        try Self.components(installed).lexicographicallyPrecedes(Self.components(version))
    }

    private static func installer(_ version: String) -> String { "Peek-\(version)-\(architecture).dmg" }

    // Only construct links under the project, never open a URL supplied by the response.
    var destination: URL {
        let path = hasInstaller ? "download/v\(version)/\(Self.installer(version))":"tag/v\(version)"
        return Self.project.appendingPathComponent("releases/\(path)")
    }

    private struct Release: Decodable {
        let tag_name: String
        let draft, prerelease: Bool
        let assets: [Asset]
        struct Asset: Decodable { let name, state: String; let size: Int }
    }

    static func fetch(using session: URLSession,installed: String) async throws -> PeekRelease {
        var request = URLRequest(url:latest,cachePolicy:.reloadIgnoringLocalCacheData,timeoutInterval:15)
        request.setValue("Peek-macOS",forHTTPHeaderField:"User-Agent")
        let (data,response) = try await session.data(for:request)
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        if http.statusCode == 403 || http.statusCode == 429 {
            // Anonymous API quota is shared. The stable release redirect still identifies the tag.
            var head = URLRequest(url:project.appendingPathComponent("releases/latest"),timeoutInterval:15)
            head.httpMethod = "HEAD"
            let (_,page) = try await session.data(for:head)
            guard (page as? HTTPURLResponse)?.statusCode == 200,let url = page.url,
                  url.lastPathComponent.hasPrefix("v"),
                  url == project.appendingPathComponent("releases/tag/\(url.lastPathComponent)") else { throw URLError(.badServerResponse) }
            let release = PeekRelease(version:String(url.lastPathComponent.dropFirst()),hasInstaller:false)
            guard try release.isNewer(than:installed) else { return release }
            let candidate = PeekRelease(version:release.version,hasInstaller:true)
            var asset = URLRequest(url:candidate.destination,timeoutInterval:15)
            asset.httpMethod = "HEAD"
            guard let (_,result) = try? await session.data(for:asset),
                  (result as? HTTPURLResponse)?.statusCode == 200,result.expectedContentLength > 0 else { return release }
            return candidate
        }
        guard http.statusCode == 200 else { throw URLError(.badServerResponse) }
        let release = try JSONDecoder().decode(Release.self,from:data)
        guard !release.draft,!release.prerelease,release.tag_name.hasPrefix("v") else { throw URLError(.cannotParseResponse) }
        let version = String(release.tag_name.dropFirst())
        let hasInstaller = release.assets.contains { $0.name == installer(version) && $0.state == "uploaded" && $0.size > 0 }
        return PeekRelease(version:version,hasInstaller:hasInstaller)
    }
}

@MainActor
final class UpdateChecker {
    enum State { case idle, checking, current, failed, available(PeekRelease) }

    private let defaults: UserDefaults
    private let session: URLSession
    private let automaticKey = "AutomaticallyCheckForUpdates.v1"
    private let lastCheckKey = "LastUpdateCheck.v1"
    private let releaseKey = "LatestRelease.v1"
    private var timer: Timer?
    let version: String
    var onChange: (() -> Void)?
    private(set) var state: State = .idle { didSet { onChange?() } }

    init(defaults: UserDefaults = .standard,session: URLSession = URLSession(configuration:.ephemeral),
         version: String = Bundle.main.object(forInfoDictionaryKey:"CFBundleShortVersionString") as? String ?? "—") {
        self.defaults = defaults; self.session = session; self.version = version
        if let data = defaults.data(forKey:releaseKey),let release = try? JSONDecoder().decode(PeekRelease.self,from:data),
           (try? release.isNewer(than:version)) == true { state = .available(release) }
    }

    var automatic: Bool {
        get { defaults.object(forKey:automaticKey) as? Bool ?? true }
        set {
            defaults.set(newValue,forKey:automaticKey)
            start()
        }
    }

    func start() {
        timer?.invalidate(); timer = nil
        guard automatic else { return }
        checkIfDue()
        timer = Timer.scheduledTimer(withTimeInterval:3600,repeats:true) { [weak self] _ in
            Task { @MainActor in self?.checkIfDue() }
        }
    }

    private func checkIfDue() {
        guard automatic else { return }
        let age = Date().timeIntervalSince1970 - defaults.double(forKey:lastCheckKey)
        if age < 0 || age >= 86400 { check(automatically:true) }
    }

    func check(automatically: Bool = false) {
        if case .checking = state { return }
        let previous = state
        state = .checking
        Task {
            do {
                let release = try await PeekRelease.fetch(using:session,installed:version)
                let newer = try release.isNewer(than:version)
                defaults.set(try JSONEncoder().encode(release),forKey:releaseKey)
                defaults.set(Date().timeIntervalSince1970,forKey:lastCheckKey)
                state = newer ? .available(release):.current
            } catch {
                state = automatically ? previous:.failed
            }
        }
    }
}
