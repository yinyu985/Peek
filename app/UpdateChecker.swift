import Foundation
import CryptoKit

struct PeekRelease: Codable, Equatable {
    static let project = URL(string:"https://github.com/yinyu985/Peek")!
    static let latest = URL(string:"https://api.github.com/repos/yinyu985/Peek/releases/latest")!

    let version: String
    let size: Int
    let digest: String?
    var hasInstaller: Bool { size > 0 }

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

    private static func installer(_ version: String) -> String {
        let channel = Bundle.main.object(forInfoDictionaryKey:"PeekUpdateChannel") as? String
        let suffix = channel == "self-signed" ? "-self-signed":""
        return "Peek-\(version)-arm64\(suffix).dmg"
    }

    // Only construct links under the project, never open a URL supplied by the response.
    var destination: URL {
        hasInstaller ? imageURL : Self.project.appendingPathComponent("releases/tag/v\(version)")
    }

    private var imageURL: URL {
        Self.project.appendingPathComponent("releases/download/v\(version)/\(Self.installer(version))")
    }

    private struct Release: Decodable {
        let tag_name: String
        let draft, prerelease: Bool
        let assets: [Asset]
        struct Asset: Decodable { let name, state: String; let size: Int; let digest: String? }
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
            let release = PeekRelease(version:String(url.lastPathComponent.dropFirst()),size:0,digest:nil)
            guard try release.isNewer(than:installed) else { return release }
            var asset = URLRequest(url:release.imageURL,timeoutInterval:15)
            asset.httpMethod = "HEAD"
            guard let (_,result) = try? await session.data(for:asset),
                  (result as? HTTPURLResponse)?.statusCode == 200,result.expectedContentLength > 0 else { return release }
            return PeekRelease(version:release.version,size:Int(result.expectedContentLength),digest:nil)
        }
        guard http.statusCode == 200 else { throw URLError(.badServerResponse) }
        let release = try JSONDecoder().decode(Release.self,from:data)
        guard !release.draft,!release.prerelease,release.tag_name.hasPrefix("v") else { throw URLError(.cannotParseResponse) }
        let version = String(release.tag_name.dropFirst())
        let asset = release.assets.first { $0.name == installer(version) && $0.state == "uploaded" && $0.size > 0 }
        return PeekRelease(version:version,size:asset?.size ?? 0,digest:asset?.digest)
    }

    // API rate limiting may leave us with only the HEAD response. In that case
    // require the checksum published alongside this exact DMG.
    private func checksum(using session: URLSession) async throws -> String {
        let hash: String
        if let digest {
            guard digest.hasPrefix("sha256:") else { throw URLError(.cannotParseResponse) }
            hash = String(digest.dropFirst(7))
        } else {
            let (data,response) = try await session.data(from:imageURL.appendingPathExtension("sha256"))
            let fields = String(decoding:data,as:UTF8.self).split(whereSeparator:{ $0.isWhitespace })
            guard (response as? HTTPURLResponse)?.statusCode == 200,fields.count == 2,
                  fields[1] == imageURL.lastPathComponent else { throw URLError(.cannotParseResponse) }
            hash = String(fields[0])
        }
        guard hash.count == 64,hash.allSatisfy({ $0.isASCII && $0.isHexDigit }) else { throw URLError(.cannotParseResponse) }
        return hash.lowercased()
    }

    func download(using session: URLSession) async throws -> (FileHandle,String) {
        let expected = try await checksum(using:session)
        let (file,response) = try await session.download(from:imageURL)
        defer { try? FileManager.default.removeItem(at:file) }
        guard (response as? HTTPURLResponse)?.statusCode == 200,
              try file.resourceValues(forKeys:[.fileSizeKey]).fileSize == size else { throw URLError(.badServerResponse) }
        let data = try Data(contentsOf:file,options:.mappedIfSafe)
        let hash = SHA256.hash(data:data).map { String(format:"%02x",$0) }.joined()
        guard hash == expected else { throw URLError(.cannotDecodeContentData) }
        // Keep only the open descriptor. Quitting before installation leaves no file behind.
        return (try FileHandle(forReadingFrom:file),expected)
    }
}

@MainActor
final class UpdateChecker {
    enum State {
        case idle, checking, current, failed, available(PeekRelease)
        case downloading(PeekRelease), downloadFailed, ready(PeekRelease)
        case installing(PeekRelease), installFailed, unwritable(PeekRelease)

        var busy: Bool {
            switch self {
            case .checking, .downloading, .installing: return true
            default: return false
            }
        }

        var release: PeekRelease? {
            switch self {
            case .available(let release), .downloading(let release), .ready(let release),
                 .installing(let release), .unwritable(let release): return release
            default: return nil
            }
        }
    }

    private var image: (file:FileHandle,hash:String)?
    private let defaults: UserDefaults
    private let session: URLSession
    private let automaticKey = "AutomaticallyCheckForUpdates.v1"
    private let lastCheckKey = "LastUpdateCheck.v1"
    private let releaseKey = "LatestRelease.v4." + (Bundle.main.object(forInfoDictionaryKey:"PeekUpdateChannel") as? String ?? "local")
    private var timer: Timer?
    let version: String
    var onChange: (() -> Void)?
    private(set) var state: State = .idle { didSet { onChange?() } }

    init(defaults: UserDefaults = .standard,session: URLSession = URLSession(configuration:.ephemeral),
         version: String = Bundle.main.object(forInfoDictionaryKey:"CFBundleShortVersionString") as? String ?? "—") {
        self.defaults = defaults; self.session = session; self.version = version
        if CommandLine.arguments.contains("--peek-update-failed") {
            state = .installFailed
        } else if let data = defaults.data(forKey:releaseKey),let release = try? JSONDecoder().decode(PeekRelease.self,from:data),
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
        if case .installFailed = state { return }
        let age = Date().timeIntervalSince1970 - defaults.double(forKey:lastCheckKey)
        if age < 0 || age >= 86400 { check(automatically:true) }
    }

    func check(automatically: Bool = false) {
        guard !state.busy,image == nil else { return }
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

    func download() {
        guard case .available(let release) = state,release.hasInstaller else { return }
        state = .downloading(release)
        Task {
            do {
                image = try await release.download(using:session)
                state = .ready(release)
            } catch {
                state = .downloadFailed
            }
        }
    }

    func install() {
        guard !state.busy,let image,let release = state.release else { return }
        let installed = Bundle.main.bundleURL.resolvingSymlinksInPath()
        guard FileManager.default.isWritableFile(atPath:installed.deletingLastPathComponent().path) else {
            state = .unwritable(release)
            return
        }
        self.image = nil
        state = .installing(release)
        do {
            guard let script = Bundle.main.url(forResource:"InstallUpdate",withExtension:"sh") else {
                throw CocoaError(.fileNoSuchFile)
            }
            let process = Process()
            process.executableURL = URL(fileURLWithPath:"/bin/bash")
            process.arguments = [script.path,installed.path,version,release.version,image.hash]
            process.standardInput = image.file
            // Success ends this process normally. A helper that exits while
            // Peek is still running failed preflight or could not finish quitting.
            process.terminationHandler = { [weak self] _ in
                Task { @MainActor in self?.state = .installFailed }
            }
            try process.run()
        } catch {
            state = .installFailed
        }
    }
}
