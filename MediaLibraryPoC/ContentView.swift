import SwiftUI
import Observation

@main
struct MediaLibraryPoCApp: App {
    @State private var controller = PoCController()
    
    var body: some Scene {
        Window("", id: "main") {
            HStack(spacing: 10) {
                TextField("/path/to/file..", text: $controller.path)
                    .textFieldStyle(.roundedBorder)

                Button("Execute", action: controller.execute)
                    .disabled(controller.isRunning || controller.path.isEmpty)
                    .controlSize(.large)
            }
            .padding(22)
            .frame(width: 450)
        }
        .windowResizability(.contentSize)
    }
}

@MainActor
@Observable
final class PoCController {
    var path = ""
    var isRunning = false

    @ObservationIgnored private let broker = MediaLibraryBroker()

    func execute() {
        isRunning = true

        Task {
            defer { isRunning = false }

            do {
                let outputURL = try await broker.recoverFile(atPath: path)
                NSWorkspace.shared.activateFileViewerSelecting([outputURL])
            } catch {
                NSAlert(error: error).runModal()
            }
        }
    }
}

@MainActor
final class MediaLibraryBroker {
    private var bridge: MediaLibraryBridge?

    func recoverFile(atPath rawPath: String) async throws -> URL {
        let targetURL = try targetURL(from: rawPath)
        let fileManager = FileManager.default
        let fixtureName = "mlp-\(UUID().uuidString)"

        guard let moviesURL = fileManager.urls(for: .moviesDirectory, in: .userDomainMask).first else {
            throw BrokerError.moviesDirectoryUnavailable
        }

        let fixtureURL = moviesURL.appendingPathComponent(fixtureName, isDirectory: true)
        let seedURL = fixtureURL.appendingPathComponent("seed", isDirectory: true)
        let symlinkURL = fixtureURL.appendingPathComponent("broker-dir", isDirectory: true)

        try fileManager.createDirectory(
            at: fixtureURL,
            withIntermediateDirectories: false
        )
        try fileManager.createDirectory(
            at: seedURL,
            withIntermediateDirectories: false
        )
        defer {
            try? fileManager.removeItem(at: fixtureURL)
            bridge?.cancel()
            bridge = nil
        }

        try fileManager.createSymbolicLink(
            at: symlinkURL,
            withDestinationURL: seedURL
        )

        try await loadBrokeredDirectory(fixtureName: fixtureName)
        try fileManager.removeItem(at: symlinkURL)
        try fileManager.createSymbolicLink(
            at: symlinkURL,
            withDestinationURL: targetURL.deletingLastPathComponent()
        )

        let groupURL = try await refreshBrokeredDirectory()
        return try copyTarget(targetURL, through: groupURL, using: fileManager)
    }

    private func targetURL(from rawPath: String) throws -> URL {
        let trimmed = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw BrokerError.emptyPath
        }

        let expanded = (trimmed as NSString).expandingTildeInPath
        guard (expanded as NSString).isAbsolutePath else {
            throw BrokerError.pathMustBeAbsolute
        }

        let standardized = (expanded as NSString).standardizingPath
        let url = URL(fileURLWithPath: standardized, isDirectory: false)
        guard !url.lastPathComponent.isEmpty else {
            throw BrokerError.filePathRequired
        }
        return url
    }

    private func loadBrokeredDirectory(fixtureName: String) async throws {
        let bridge = MediaLibraryBridge()
        self.bridge = bridge

        try await withCheckedThrowingContinuation { continuation in
            bridge.loadBrokeredDirectory(forFixtureNamed: fixtureName) { url, error in
                if url != nil {
                    continuation.resume()
                } else {
                    continuation.resume(
                        throwing: error ?? BrokerError.brokerReturnedNoResult
                    )
                }
            }
        }
    }

    private func refreshBrokeredDirectory() async throws -> URL {
        guard let bridge else {
            throw BrokerError.brokerReturnedNoResult
        }

        return try await withCheckedThrowingContinuation { continuation in
            bridge.refreshBrokeredDirectory { url, error in
                if let url {
                    continuation.resume(returning: url)
                } else {
                    continuation.resume(
                        throwing: error ?? BrokerError.brokerReturnedNoResult
                    )
                }
            }
        }
    }

    private func copyTarget(
        _ targetURL: URL,
        through groupURL: URL,
        using fileManager: FileManager
    ) throws -> URL {
        guard groupURL.startAccessingSecurityScopedResource() else {
            throw BrokerError.securityScopeUnavailable
        }
        defer { groupURL.stopAccessingSecurityScopedResource() }

        let brokeredURL = groupURL.appendingPathComponent(targetURL.lastPathComponent)
        let data = try Data(contentsOf: brokeredURL, options: .mappedIfSafe)

        guard let documentsURL = fileManager.urls(
            for: .documentDirectory,
            in: .userDomainMask
        ).first else {
            throw BrokerError.containerDirectoryUnavailable
        }

        let outputDirectory = documentsURL
            .appendingPathComponent("Recovered", isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fileManager.createDirectory(
            at: outputDirectory,
            withIntermediateDirectories: true
        )

        let outputURL = outputDirectory.appendingPathComponent(targetURL.lastPathComponent)
        try data.write(to: outputURL, options: .atomic)
        return outputURL
    }
}

private enum BrokerError: Error, LocalizedError {
    case emptyPath
    case pathMustBeAbsolute
    case filePathRequired
    case moviesDirectoryUnavailable
    case containerDirectoryUnavailable
    case securityScopeUnavailable
    case brokerReturnedNoResult

    nonisolated var errorDescription: String? {
        switch self {
        case .emptyPath:
            "Expected a file path"
        case .pathMustBeAbsolute:
            "The path must be absolute (a leading ~ is accepted)"
        case .filePathRequired:
            "Expected a file path, not a directory path"
        case .moviesDirectoryUnavailable:
            "The sandbox Movies directory is unavailable"
        case .containerDirectoryUnavailable:
            "The app container Documents directory is unavailable"
        case .securityScopeUnavailable:
            "The returned group URL did not activate its sandbox extension"
        case .brokerReturnedNoResult:
            "MediaLibraryService returned neither a brokered URL nor an error"
        }
    }
}
