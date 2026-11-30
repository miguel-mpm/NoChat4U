import Foundation
import SwiftUI
import Vapor
import AppKit
import Logging

@MainActor
class StatusManager: ObservableObject {

    @Published private(set) var port: Int = 0
    @Published private(set) var isLaunchingClient = false
    @Published var isOffline: Bool = false {
        didSet {
            // Update SharedState when isOffline changes
            SharedState.shared.setTargetStatus(isOffline ? "offline" : "chat")
            logger.info("Status changed", metadata: ["status": .string(isOffline ? "offline" : "chat")])
            
            // Post notification to trigger presence update
            NotificationCenter.default.post(name: Notification.Name("StatusChanged"), object: nil)
        }
    }
    
    @Published var isClientRunning: Bool = false
    @Published var isClientLaunchedByApp: Bool = false
    
    private var chatProxy: ChatProxy?
    private let logger = Logger(label: "NoChat4U.StatusManager")
    private var clientCheckTimer: Timer?
    private var app: Application?
    
    // Public accessor for the Vapor app for feedback functionality
    var vaporApp: Application? {
        return app
    }
        
    init() {
        // Load persisted status
        let persistedStatus = SharedState.shared.targetStatus
        isOffline = persistedStatus == "offline"
        logger.info("Loaded persisted status", metadata: ["status": .string(persistedStatus)])
        
        Task {
            var env = try Environment.detect()
            try LoggingSystem.bootstrap(from: &env)

            let vaporApp = try await Application.make(env)
            self.app = vaporApp

            vaporApp.http.server.configuration.port = 0 // Random port
            vaporApp.http.server.configuration.hostname = "127.0.0.1"
            vaporApp.http.server.configuration.backlog = 8
            vaporApp.http.server.configuration.reuseAddress = true

            do {
                try await route(vaporApp)
                try await vaporApp.startup()

                // Fetch the TLS certificate for the MITM proxy
                let (chain, key) = try await CertificateManager.fetchCertificate()

                // Start chat proxy
                chatProxy = try ChatProxy(certificateChain: chain, privateKey: key)
                try chatProxy?.start()
            } catch {
                vaporApp.logger.report(error: error)
                try? await vaporApp.asyncShutdown()

                let alert = NSAlert()
                alert.messageText = "NoChat4U failed to start"
                alert.informativeText = error.localizedDescription
                alert.alertStyle = .critical
                alert.runModal()
            }

            port = vaporApp.http.server.shared.localAddress?.port ?? 0
            
            // Start checking for Riot client
            startClientMonitoring()
        }
    }
    
    deinit {
        clientCheckTimer?.invalidate()
        chatProxy?.stop()
        Task {
            try? await app?.asyncShutdown()
        }
    }
    
    func startClientMonitoring() {
        // Check initially
        Task { @MainActor in
            await checkClientStatus()
        }
        
        // Check every 2 seconds
        clientCheckTimer = Timer.scheduledTimer(withTimeInterval: 2.0, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                await self?.checkClientStatus()
            }
        }
    }
    
    private func checkClientStatus() async {
        let status = isRiotClientRunning()
        
        if status.isRunning != isClientRunning || status.launchedByApp != isClientLaunchedByApp {
            isClientRunning = status.isRunning
            isClientLaunchedByApp = status.launchedByApp
            
            logger.info(
                "Riot client status changed", 
                metadata: [
                    "running": .string(status.isRunning ? "yes" : "no"), 
                    "launchedByApp": .string(status.launchedByApp ? "yes" : "no")
                ]
            )
        }
    }
    
    func launchGame() {
        guard !isLaunchingClient, port > 0, !isRiotClientRunning().isRunning else { return }
        isLaunchingClient = true
        Task {
            defer { isLaunchingClient = false }
            do {
                let appURL = try findRiotClientApplication()
                try await launchLeagueClient(at: appURL, proxyHost: "127.0.0.1", proxyPort: UInt16(port))
            } catch {
                logger.error("Failed to launch Riot Client: \(error)")
            }
            await checkClientStatus()
        }
    }
}
