import Foundation

@main
@MainActor
struct NowPlayingMPDApp {
    static func main() {
        let connection = MPDConnection()
        let bridge = NowPlayingBridge(connection: connection)

        connection.connect(host: MPDSettings.host, port: MPDSettings.port)

        // Retain the bridge while the run loop keeps the CLI process alive.
        withExtendedLifetime(bridge) {
            RunLoop.main.run()
        }
    }
}
