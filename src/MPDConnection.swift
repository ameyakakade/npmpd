import Combine
import Foundation
import Network

/// Owns MPD's TCP connection and protocol. It has no dependency on macOS Now Playing APIs.
@MainActor
final class MPDConnection: ObservableObject {
    private struct QueuedCommand {
        let key: String?
        let operation: () -> Void
    }

    @Published private(set) var status = "Not connected"
    @Published private(set) var isConnected = false
    @Published private(set) var trackTitle: String?
    @Published private(set) var isPlaying = false
    @Published private(set) var albumArtwork: Data?
    @Published private(set) var elapsedTime: TimeInterval = 0
    @Published private(set) var trackDuration: TimeInterval?

    private var connection: NWConnection?
    private var responseBuffer = Data()
    private var pollScheduled = false
    private var lastArtworkPath: String?
    private var exchangeTimeout: DispatchWorkItem?
    private var commandInFlight = false
    private var pendingCommands: [QueuedCommand] = []

    func connect(host: String, port: UInt16) {
        disconnect()
        status = "Connecting…"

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
                    self.readGreeting(from: candidate, host: host, port: port)
                case .failed(let error):
                    self.isConnected = false
                    self.status = "Connection failed: \(error.localizedDescription)"
                    self.log("Connection to \(host):\(port) failed: \(error.localizedDescription)")
                case .cancelled:
                    self.isConnected = false
                default:
                    break
                }
            }
        }
        candidate.start(queue: .main)
    }

    func disconnect() {
        clearTimeout()
        connection?.cancel()
        connection = nil
        responseBuffer.removeAll()
        pollScheduled = false
        commandInFlight = false
        pendingCommands.removeAll()
        isConnected = false
        trackTitle = nil
        isPlaying = false
        albumArtwork = nil
        elapsedTime = 0
        trackDuration = nil
        lastArtworkPath = nil
        status = "Not connected"
    }

    func play() { sendControl("pause 0") }
    func pause() { sendControl("pause 1") }
    func previous() { sendControl("previous") }
    func next() { sendControl("next") }
    func seek(to position: TimeInterval) {
        let seconds = max(0, position)
        let value = String(format: "%.3f", locale: Locale(identifier: "en_US_POSIX"), seconds)
        sendControl("seekcur \(value)", coalescingKey: "seek", priority: true)
    }

    private func readGreeting(from connection: NWConnection, host: String, port: UInt16) {
        readLine(from: connection) { [weak self] result in
            guard let self, self.connection === connection else { return }
            switch result {
            case .success(let greeting):
                guard greeting.hasPrefix("OK MPD ") else {
                    self.status = "Unexpected MPD greeting"
                    self.log("Unexpected MPD greeting from \(host):\(port): \(greeting)")
                    return
                }
                self.status = "Connected to MPD (\(greeting.dropFirst(7)))"
                self.log("Connected to MPD at \(host):\(port)")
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
            var artworkPath: String?
            switch result {
            case .success(let response):
                self.trackTitle = Self.value(named: "Title", in: response)
                    ?? Self.filenameTitle(in: response)
                artworkPath = Self.value(named: "file", in: response)
            case .failure(let error):
                self.log("currentsong failed: \(error.localizedDescription)")
            }

            let continueWithStatus = { [weak self] in
                guard let self, self.connection === connection else { return }
                self.send("status", over: connection) { [weak self] result in
                guard let self, self.connection === connection else { return }
                switch result {
                case .success(let response):
                    let state = Self.value(named: "state", in: response) ?? "stop"
                    self.isPlaying = state == "play"
                    self.elapsedTime = TimeInterval(Self.value(named: "elapsed", in: response) ?? "0") ?? 0
                    let durationValue = Self.value(named: "duration", in: response)
                        ?? Self.value(named: "Time", in: response)
                    self.trackDuration = durationValue.flatMap(TimeInterval.init)
                case .failure(let error):
                    self.log("status failed: \(error.localizedDescription)")
                }
                self.pollScheduled = false
                self.scheduleRefresh()
                }
            }

            if let artworkPath, artworkPath != self.lastArtworkPath {
                self.lastArtworkPath = artworkPath
                self.albumArtwork = nil
                self.fetchArtwork(path: artworkPath, connection: connection, offset: 0, expectedSize: nil, accumulated: Data()) { [weak self] artwork in
                    self?.albumArtwork = artwork
                    continueWithStatus()
                }
            } else {
                continueWithStatus()
            }
        }
    }

    private func fetchArtwork(path: String, connection: NWConnection, offset: Int, expectedSize: Int?, accumulated: Data, completion: @escaping (Data?) -> Void) {
        let escapedPath = path.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        sendBinary("readpicture \"\(escapedPath)\" \(offset)", over: connection) { [weak self] result in
            guard let self, self.connection === connection else { completion(nil); return }
            switch result {
            case .success(let chunk):
                guard !chunk.data.isEmpty else {
                    completion(nil)
                    return
                }
                var allData = accumulated
                allData.append(chunk.data)
                let totalSize = expectedSize ?? chunk.totalSize
                if allData.count >= totalSize {
                    completion(allData)
                } else {
                    self.fetchArtwork(path: path, connection: connection, offset: allData.count, expectedSize: totalSize, accumulated: allData, completion: completion)
                }
            case .failure(let error):
                self.log("readpicture failed for \(path) at byte \(offset): \(error.localizedDescription)")
                completion(nil)
            }
        }
    }

    private func sendBinary(_ command: String, over connection: NWConnection, completion: @escaping (Result<(data: Data, totalSize: Int), Error>) -> Void) {
        guard beginCommand(operation: { [weak self] in self?.sendBinary(command, over: connection, completion: completion) }) else { return }
        armTimeout(for: command, connection: connection)
        connection.send(content: Data("\(command)\n".utf8), completion: .contentProcessed { [weak self] error in
            Task { @MainActor in
                guard let self, self.connection === connection else { return }
                if let error {
                    self.clearTimeout()
                    self.finishCommand()
                    completion(.failure(error))
                }
                else {
                    self.readBinaryResponse(from: connection, accumulated: Data()) { result in
                        self.clearTimeout()
                        self.finishCommand()
                        completion(result)
                    }
                }
            }
        })
    }

    private func readBinaryResponse(from connection: NWConnection, accumulated: Data, completion: @escaping (Result<(data: Data, totalSize: Int), Error>) -> Void) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 16384) { [weak self] data, _, complete, error in
            Task { @MainActor in
                guard let self, self.connection === connection else { return }
                var response = accumulated
                if let data { response.append(data) }
                if let error { completion(.failure(error)); return }

                if let ackRange = response.range(of: Data("ACK ".utf8)) {
                    let message = String(decoding: response[ackRange.lowerBound...], as: UTF8.self)
                    completion(.failure(NSError(domain: "MPD", code: 1, userInfo: [NSLocalizedDescriptionKey: message])))
                    return
                }
                if response == Data("OK\n".utf8) {
                    completion(.success((Data(), 0)))
                    return
                }
                guard let header = Self.binaryHeader(in: response) else {
                    if complete { completion(.failure(URLError(.networkConnectionLost))) }
                    else { self.readBinaryResponse(from: connection, accumulated: response, completion: completion) }
                    return
                }
                let requiredCount = header.dataStart + header.chunkSize + 4
                guard response.count >= requiredCount else {
                    if complete { completion(.failure(URLError(.networkConnectionLost))) }
                    else { self.readBinaryResponse(from: connection, accumulated: response, completion: completion) }
                    return
                }
                let imageData = response.subdata(in: header.dataStart..<(header.dataStart + header.chunkSize))
                completion(.success((imageData, header.totalSize)))
            }
        }
    }

    private func scheduleRefresh() {
        guard connection != nil, isConnected else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak self] in
            self?.refresh()
        }
    }

    private func sendControl(_ command: String, coalescingKey: String? = nil, priority: Bool = false) {
        guard let connection, isConnected else { return }
        send(command, over: connection, coalescingKey: coalescingKey, priority: priority) { [weak self] result in
            guard let self, self.connection === connection else { return }
            switch result {
            case .success: break
            case .failure(let error): self.log("MPD command `\(command)` failed: \(error.localizedDescription)")
            }
            self.refresh()
        }
    }

    private func send(_ command: String, over connection: NWConnection, coalescingKey: String? = nil, priority: Bool = false, completion: @escaping (Result<String, Error>) -> Void) {
        guard beginCommand(key: coalescingKey, priority: priority, operation: { [weak self] in
            self?.send(command, over: connection, coalescingKey: coalescingKey, priority: priority, completion: completion)
        }) else { return }
        armTimeout(for: command, connection: connection)
        connection.send(content: Data("\(command)\n".utf8), completion: .contentProcessed { [weak self] error in
            Task { @MainActor in
                guard let self, self.connection === connection else { return }
                if let error {
                    self.clearTimeout()
                    self.finishCommand()
                    completion(.failure(error))
                } else {
                    self.readResponse(from: connection) { result in
                        self.clearTimeout()
                        self.finishCommand()
                        completion(result)
                    }
                }
            }
        })
    }

    private func beginCommand(key: String? = nil, priority: Bool = false, operation: @escaping () -> Void) -> Bool {
        guard !commandInFlight else {
            if let key { pendingCommands.removeAll { $0.key == key } }
            let queued = QueuedCommand(key: key, operation: operation)
            if priority { pendingCommands.insert(queued, at: 0) }
            else { pendingCommands.append(queued) }
            return false
        }
        commandInFlight = true
        return true
    }

    private func finishCommand() {
        commandInFlight = false
        guard !pendingCommands.isEmpty else { return }
        let next = pendingCommands.removeFirst()
        next.operation()
    }

    private func armTimeout(for command: String, connection: NWConnection) {
        exchangeTimeout?.cancel()
        let timeout = DispatchWorkItem { [weak self] in
            guard let self, self.connection === connection else { return }
            self.log("Timed out waiting for response to `\(command)`; closing the stalled MPD connection")
            self.status = "Timed out waiting for MPD response"
            self.isConnected = false
            self.pollScheduled = false
            self.commandInFlight = false
            self.pendingCommands.removeAll()
            self.connection?.cancel()
            self.connection = nil
            self.exchangeTimeout = nil
        }
        exchangeTimeout = timeout
        DispatchQueue.main.asyncAfter(deadline: .now() + 8, execute: timeout)
    }

    private func clearTimeout() {
        exchangeTimeout?.cancel()
        exchangeTimeout = nil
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

    private static func binaryHeader(in response: Data) -> (dataStart: Int, chunkSize: Int, totalSize: Int)? {
        let marker = Data("binary: ".utf8)
        guard let markerRange = response.range(of: marker),
              let newline = response[markerRange.upperBound...].firstIndex(of: 10) else { return nil }
        let chunkSizeText = String(decoding: response[markerRange.upperBound..<newline], as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard let chunkSize = Int(chunkSizeText) else { return nil }
        let headerText = String(decoding: response[..<markerRange.lowerBound], as: UTF8.self)
        let totalSize = headerText.components(separatedBy: .newlines)
            .first { $0.hasPrefix("size: ") }
            .flatMap { Int($0.dropFirst(6)) } ?? chunkSize
        return (newline + 1, chunkSize, totalSize)
    }

    private func log(_ message: String) {
        FileHandle.standardOutput.write(Data("[NowPlayingMPD] \(message)\n".utf8))
    }
}
