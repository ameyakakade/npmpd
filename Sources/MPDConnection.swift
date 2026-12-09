import Combine
import Foundation
import Network

/// Owns MPD's TCP connection and protocol. It has no dependency on macOS Now Playing APIs.
@MainActor
final class MPDConnection: ObservableObject {
    @Published private(set) var status = "Not connected"
    @Published private(set) var isConnected = false
    @Published private(set) var trackTitle: String?
    @Published private(set) var isPlaying = false

    private var connection: NWConnection?
    private var responseBuffer = Data()
    private var pollScheduled = false

    func connect(host: String, port: UInt16) {
        disconnect()
        status = "Connecting…"
        log("Connecting to \(host):\(port)")

        let endpoint = NWEndpoint.hostPort(
            host: NWEndpoint.Host(host),
            port: NWEndpoint.Port(rawValue: port)!
        )
        let candidate = NWConnection(to: endpoint, using: .tcp)
        connection = candidate
        candidate.stateUpdateHandler = { [weak self] state in
            Task { @MainActor in
                guard let self, self.connection === candidate else { return }
                switch state {
                case .ready:
                    self.isConnected = true
                    self.status = "Connected to \(host):\(port)"
                    self.log("TCP connection established with \(host):\(port); waiting for MPD greeting")
                    self.readGreeting(from: candidate, host: host, port: port)
                case .failed(let error):
                    self.isConnected = false
                    self.status = "Connection failed: \(error.localizedDescription)"
                    self.log("Connection to \(host):\(port) failed: \(error.localizedDescription)")
                case .cancelled:
                    self.isConnected = false
                    self.log("Connection to \(host):\(port) closed")
                default:
                    break
                }
            }
        }
        candidate.start(queue: .main)
    }

    func disconnect() {
        if connection != nil { log("Disconnecting from MPD") }
        connection?.cancel()
        connection = nil
        responseBuffer.removeAll()
        pollScheduled = false
        isConnected = false
        trackTitle = nil
        isPlaying = false
        status = "Not connected"
    }

    func play() { sendControl("pause 0") }
    func pause() { sendControl("pause 1") }

    private func readGreeting(from connection: NWConnection, host: String, port: UInt16) {
        readLine(from: connection) { [weak self] result in
            guard let self, self.connection === connection else { return }
            switch result {
            case .success(let greeting):
                self.log("MPD greeting from \(host):\(port): \(greeting)")
                guard greeting.hasPrefix("OK MPD ") else {
                    self.status = "Unexpected MPD greeting"
                    return
                }
                self.status = "Connected to MPD (\(greeting.dropFirst(7)))"
                self.refresh()
            case .failure(let error):
                self.status = "Could not read MPD greeting: \(error.localizedDescription)"
                self.log("Failed to read MPD greeting: \(error.localizedDescription)")
            }
        }
    }

    private func refresh() {
        guard let connection, isConnected, !pollScheduled else { return }
        pollScheduled = true
        send("currentsong", over: connection) { [weak self] result in
            guard let self, self.connection === connection else { return }
            switch result {
            case .success(let response):
                self.trackTitle = Self.value(named: "Title", in: response)
                    ?? Self.filenameTitle(in: response)
            case .failure(let error):
                self.log("currentsong failed: \(error.localizedDescription)")
            }

            self.send("status", over: connection) { [weak self] result in
                guard let self, self.connection === connection else { return }
                switch result {
                case .success(let response):
                    let state = Self.value(named: "state", in: response) ?? "stop"
                    self.isPlaying = state == "play"
                    self.log("MPD state: \(state); track: \(self.trackTitle ?? "(none)")")
                case .failure(let error):
                    self.log("status failed: \(error.localizedDescription)")
                }
                self.pollScheduled = false
                self.scheduleRefresh()
            }
        }
    }

    private func scheduleRefresh() {
        guard connection != nil, isConnected else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak self] in
            self?.refresh()
        }
    }

    private func sendControl(_ command: String) {
        guard let connection, isConnected else { return }
        guard !pollScheduled else {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in
                self?.sendControl(command)
            }
            return
        }
        send(command, over: connection) { [weak self] result in
            guard let self, self.connection === connection else { return }
            switch result {
            case .success(let response): self.log("MPD command `\(command)` completed: \(response.trimmingCharacters(in: .whitespacesAndNewlines))")
            case .failure(let error): self.log("MPD command `\(command)` failed: \(error.localizedDescription)")
            }
            self.refresh()
        }
    }

    private func send(_ command: String, over connection: NWConnection, completion: @escaping (Result<String, Error>) -> Void) {
        log("→ \(command)")
        connection.send(content: Data("\(command)\n".utf8), completion: .contentProcessed { [weak self] error in
            Task { @MainActor in
                guard let self, self.connection === connection else { return }
                if let error {
                    completion(.failure(error))
                } else {
                    self.readResponse(from: connection, completion: completion)
                }
            }
        })
    }

    private func readLine(from connection: NWConnection, completion: @escaping (Result<String, Error>) -> Void) {
        if let newline = responseBuffer.firstIndex(of: 10) {
            let line = responseBuffer[..<newline]
            responseBuffer.removeSubrange(...newline)
            completion(.success(String(decoding: line, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)))
            return
        }
        connection.receive(minimumIncompleteLength: 1, maximumLength: 4096) { [weak self] data, _, complete, error in
            Task { @MainActor in
                guard let self, self.connection === connection else { return }
                if let data { self.responseBuffer.append(data) }
                if let error { completion(.failure(error)); return }
                if complete { completion(.failure(URLError(.networkConnectionLost))); return }
                self.readLine(from: connection, completion: completion)
            }
        }
    }

    private func readResponse(from connection: NWConnection, accumulated: Data = Data(), completion: @escaping (Result<String, Error>) -> Void) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 4096) { [weak self] data, _, complete, error in
            Task { @MainActor in
                guard let self, self.connection === connection else { return }
                var response = accumulated
                if let data { response.append(data) }
                if let error { completion(.failure(error)); return }

                let text = String(decoding: response, as: UTF8.self)
                if text == "OK\n" || text.hasSuffix("\nOK\n") || text.contains("\nACK ") {
                    self.log("← \(text.trimmingCharacters(in: .whitespacesAndNewlines))")
                    completion(.success(text))
                } else if complete {
                    completion(.failure(URLError(.networkConnectionLost)))
                } else {
                    self.readResponse(from: connection, accumulated: response, completion: completion)
                }
            }
        }
    }

    private static func value(named key: String, in response: String) -> String? {
        response.components(separatedBy: .newlines).first { $0.hasPrefix("\(key): ") }
            .map { String($0.dropFirst(key.count + 2)) }
    }

    private static func filenameTitle(in response: String) -> String? {
        guard let file = value(named: "file", in: response) else { return nil }
        return URL(fileURLWithPath: file).deletingPathExtension().lastPathComponent
    }

    private func log(_ message: String) {
        FileHandle.standardOutput.write(Data("[NowPlayingMPD] \(message)\n".utf8))
    }
}
