import AppKit

// File where we can find the Riot Client installation folder
private let riotClientInstallsPath = "/Users/Shared/Riot Games/RiotClientInstalls.json"
@MainActor private var launchedClient: NSRunningApplication?

struct RiotClientInstalls: Codable {
    let associated_client: [String: String]
    let patchlines: [String: String]
    let rc_default: String
}

func findRiotClientApplication() throws -> URL {
    guard let data = try? Data(contentsOf: URL(fileURLWithPath: riotClientInstallsPath)) else {
        throw LeagueClientError.installFileNotFound
    }
    
    let decoder = JSONDecoder()
    let installs = try decoder.decode(RiotClientInstalls.self, from: data)
    let path = URL(fileURLWithPath: installs.rc_default).resolvingSymlinksInPath()
    if path.pathExtension == "app", Bundle(url: path)?.executableURL != nil {
        return path
    }

    // Riot normally records the executable inside Riot Client.app/Contents/MacOS.
    let appURL = path.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    guard appURL.pathExtension == "app",
          Bundle(url: appURL)?.executableURL?.resolvingSymlinksInPath() == path else {
        throw LeagueClientError.invalidApplicationPath
    }
    return appURL
}

public struct ClientStatus {
    let isRunning: Bool
    let launchedByApp: Bool
}

@MainActor
public func isRiotClientRunning() async -> ClientStatus {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/pgrep")
    process.arguments = ["-f", "RiotClientServices"]
    
    let pipe = Pipe()
    process.standardOutput = pipe
    
    do {
        try process.run()
        
        await withCheckedContinuation { continuation in
            process.terminationHandler = { _ in
                continuation.resume()
            }
        }
        
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        let output = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        
        let isRunning = !output.isEmpty
        return ClientStatus(isRunning: isRunning, launchedByApp: launchedClient?.isTerminated == false)
    } catch {
        print("Error checking if Riot Client is running: \(error)")
        return ClientStatus(isRunning: false, launchedByApp: false)
    }
}

@MainActor
func launchLeagueClient(at applicationURL: URL, proxyHost: String, proxyPort: UInt16) async throws {
    let configuration = NSWorkspace.OpenConfiguration()
    // Launch Services only passes these arguments to a new instance.
    configuration.createsNewApplicationInstance = true
    configuration.arguments = [
        "--client-config-url=http://\(proxyHost):\(proxyPort)/customConfig",
        "--launch-product=league_of_legends",
        "--launch-patchline=live"
    ]

    // Opening Riot's bundle gives it its own macOS privacy identity for voice capture.
    launchedClient = try await NSWorkspace.shared.openApplication(at: applicationURL, configuration: configuration)
}

@MainActor
public func terminateLeagueClient() {
    if let launchedClient, !launchedClient.isTerminated {
        launchedClient.terminate()
    }
    launchedClient = nil
}

enum LeagueClientError: Error {
    case installFileNotFound
    case invalidApplicationPath
}
