import SwiftUI

struct ContentView: View {
    @State private var host = "localhost"
    @State private var port = "6600"
    @StateObject private var connection = MPDConnection()
    @State private var nowPlayingBridge: NowPlayingBridge?

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Now Playing MPD")
                    .font(.title2.weight(.semibold))
                Text("Send your Mac’s current track to MPD.")
                    .foregroundStyle(.secondary)
            }

            GroupBox("MPD server") {
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Text("Host")
                            .frame(width: 54, alignment: .leading)
                        TextField("localhost", text: $host)
                            .textFieldStyle(.roundedBorder)
                    }
                    HStack {
                        Text("Port")
                            .frame(width: 54, alignment: .leading)
                        TextField("6600", text: $port)
                            .textFieldStyle(.roundedBorder)
                            .frame(width: 90)
                    }
                    HStack {
                        Circle()
                            .fill(connection.isConnected ? .green : .gray)
                            .frame(width: 8, height: 8)
                        Text(connection.status)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button(connection.isConnected ? "Disconnect" : "Connect") {
                            if connection.isConnected {
                                connection.disconnect()
                            } else if let portNumber = UInt16(port) {
                                connection.connect(host: host, port: portNumber)
                            }
                        }
                        .disabled(host.isEmpty || UInt16(port) == nil)
                    }
                }
                .padding(.top, 4)
            }

            Text("Track detection and metadata sync will be added next.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(22)
        .frame(width: 380)
        .onAppear {
            if nowPlayingBridge == nil {
                nowPlayingBridge = NowPlayingBridge(connection: connection)
            }
        }
    }
}
