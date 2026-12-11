//
//  RoomConnectionManager.swift
//  Skrbl
//
//  Created by Codex on 30/07/2026.
//

import Foundation
import Observation
@preconcurrency import Network

@MainActor
@Observable
final class RoomConnectionManager {
    static let bonjourServiceType = "_sketra-room._tcp"

    static let availableTimeLimits = [30, 60, 90, 120, 240]
    static let defaultGameSettings = RoomGameSettings(
        timeLimit: 60,
        topic: .christmasNewYear,
        numberOfRounds: 5
    )

    private(set) var state: RoomConnectionState = .idle
    private(set) var nearbyRooms: [NearbyRoom] = []
    private(set) var players: [String] = []
    private(set) var roomID: UUID?
    private(set) var roomName = ""
    private(set) var isGameStarted = false
    private(set) var playerIDs: [UUID] = []
    private(set) var currentDrawerID: UUID?
    private(set) var connectionMode: RoomConnectionMode?
    private(set) var activeWordDrops: [WordDrop] = []
    private(set) var gameSettings = defaultGameSettings
    private(set) var gamePhase: RoomGamePhase = .lobby
    private(set) var wordChoices: [String] = []
    private(set) var wordToDraw: String?
    private(set) var wordHint = ""
    private(set) var remainingSeconds = 0
    private(set) var currentRound = 0
    private(set) var guessedPlayerIDs: Set<UUID> = []
    private(set) var playerScores: [RoomPlayerScore] = []
    private(set) var finalRankings: [RoomPlayerScore] = []

    let sketchTools = SketchTools()

    private enum Mode: Equatable {
        case idle
        case host
        case guest
    }

    private enum TransportPeer: Hashable {
        case wifi(ObjectIdentifier)
        case bluetooth(UUID)
    }

    @ObservationIgnored private let networkQueue = DispatchQueue(
        label: "com.bestAppleDev.Skrbl.room-network",
        qos: .userInitiated
    )
    @ObservationIgnored private let bluetoothTransport = BluetoothRoomTransport()

    private var mode: Mode = .idle
    private var localPlayerID = UUID()
    private var localPlayerName = ""
    private var listener: NWListener?
    private var browser: NWBrowser?
    private var clientConnection: NWConnection?
    private var hostConnections: [ObjectIdentifier: NWConnection] = [:]
    private var hostPeers: Set<TransportPeer> = []
    private var clientPeer: TransportPeer?
    private var playerNamesByPeer: [TransportPeer: String] = [:]
    private var playerIDsByPeer: [TransportPeer: UUID] = [:]
    private var receiveBuffers: [TransportPeer: Data] = [:]
    private var drawingSessionID: UUID?
    private var drawingSequence = 0
    private var drawingStrokeID: UUID?
    private var awaitingDrawingResync = false
    private var awaitingFinalDrawerCheckpoint = false
    private var drawerConfirmedSequence: Int?
    private var drawingIsFinalizing = false
    private var pendingFinalAcks: Set<TransportPeer> = []
    private var drawingAcknowledgements: [TransportPeer: Int] = [:]
    private var finalDrawingSequence: Int?
    private var finalSyncRetryCount = 0
    private var roundFinishTask: Task<Void, Never>?
    private var scannedRoomID: UUID?
    private var generation = 0
    private var pendingWordChoices: [String] = []
    private var currentSecretWord: String?
    private var roundTimerTask: Task<Void, Never>?
    private var gamePlayerIDs: [UUID] = []
    private var roundEligibleGuesserIDs: Set<UUID> = []
    private var roundGuessPoints: [UUID: Int] = [:]
    private var hasAwardedDrawerForCurrentTurn = false
    private var hintCharacters: [Character] = []
    private var hintRevealOrder: [Int] = []
    private var revealedHintIndices: Set<Int> = []

    var isConnected: Bool {
        state == .connected
    }

    var canDraw: Bool {
        isGameStarted
            && gamePhase == .drawing
            && currentDrawerID == localPlayerID
            && finalDrawingSequence == nil
            && !drawingIsFinalizing
            && !awaitingFinalDrawerCheckpoint
    }

    var isSynchronizingDrawing: Bool {
        awaitingDrawingResync || awaitingFinalDrawerCheckpoint
            || finalDrawingSequence != nil || drawingIsFinalizing
    }

    var canSubmitWord: Bool {
        isGameStarted
            && gamePhase == .drawing
            && currentDrawerID != nil
            && currentDrawerID != localPlayerID
            && !guessedPlayerIDs.contains(localPlayerID)
    }

    var isChoosingWord: Bool {
        isGameStarted
            && gamePhase == .choosingWord
            && currentDrawerID == localPlayerID
    }

    var localPlayerHasGuessed: Bool {
        guessedPlayerIDs.contains(localPlayerID)
    }

    var isShowingGameResults: Bool {
        !finalRankings.isEmpty
    }

    var localPlayerScore: Int {
        playerScores.first { $0.playerID == localPlayerID }?.points ?? 0
    }

    var currentDrawerName: String? {
        guard let currentDrawerID,
              let index = playerIDs.firstIndex(of: currentDrawerID),
              players.indices.contains(index) else {
            return nil
        }

        return players[index]
    }

    func hasGuessed(playerID: UUID) -> Bool {
        guessedPlayerIDs.contains(playerID)
    }

    func score(for playerID: UUID) -> Int {
        playerScores.first { $0.playerID == playerID }?.points ?? 0
    }

    func dismissGameResults() {
        finalRankings = []
        playerScores = []
    }

    init() {
        sketchTools.commandHandler = { [weak self] command in
            self?.sendLocalDrawing(command)
        }
        bluetoothTransport.eventHandler = { [weak self] event in
            self?.handleBluetoothEvent(event)
        }
    }

    @discardableResult
    func createRoom(
        playerName: String,
        connectionMode: RoomConnectionMode
    ) -> Bool {
        let playerName = Self.normalizedPlayerName(playerName)
        guard !playerName.isEmpty else { return false }

        stopTransport()
        resetGameplayState()
        gameSettings = Self.defaultGameSettings
        self.connectionMode = connectionMode
        sketchTools.transmissionInterval = connectionMode == .bluetooth
            ? .milliseconds(80) : .milliseconds(33)

        localPlayerID = UUID()
        let newRoomID = connectionMode == .bluetooth
            ? BluetoothRoomTransport.makeRoomID()
            : UUID()
        let newRoomName = "\(playerName)’s Room"
        localPlayerName = playerName
        roomID = newRoomID
        roomName = newRoomName
        players = [playerName]
        playerIDs = [localPlayerID]
        mode = .host

        switch connectionMode {
        case .wifi:
            state = .hosting
            return startWiFiHosting(
                roomID: newRoomID,
                roomName: newRoomName
            )
        case .bluetooth:
            state = .idle
            bluetoothTransport.startHosting(
                roomID: newRoomID,
                roomName: newRoomName
            )
            return true
        }
    }

    func startSearching(
        playerName: String,
        connectionMode: RoomConnectionMode
    ) {
        let playerName = Self.normalizedPlayerName(playerName)
        guard !playerName.isEmpty else { return }

        stopTransport()
        resetGameplayState()
        gameSettings = Self.defaultGameSettings
        self.connectionMode = connectionMode
        sketchTools.transmissionInterval = connectionMode == .bluetooth
            ? .milliseconds(80) : .milliseconds(33)

        localPlayerID = UUID()
        localPlayerName = playerName
        players = [playerName]
        playerIDs = [localPlayerID]
        mode = .guest
        state = .searching

        switch connectionMode {
        case .wifi:
            startWiFiSearch()
        case .bluetooth:
            bluetoothTransport.startSearching()
        }
    }

    func join(_ room: NearbyRoom) {
        guard mode == .guest,
              state != .connecting,
              !isConnected,
              clientPeer == nil else {
            return
        }

        scannedRoomID = nil
        nearbyRooms = []
        roomID = room.roomID
        roomName = room.roomName
        state = .connecting

        switch room.endpoint {
        case .wifi(let endpoint):
            guard connectionMode == .wifi else { return }
            browser?.cancel()
            browser = nil

            let connection = NWConnection(
                to: endpoint,
                using: Self.networkParameters()
            )
            clientConnection = connection
            configure(
                connection,
                isHostConnection: false,
                generation: generation
            )
            connection.start(queue: networkQueue)
        case .bluetooth(let peripheralID):
            guard connectionMode == .bluetooth else { return }
            bluetoothTransport.join(peripheralID: peripheralID)
        }
    }

    func joinRoom(withID roomID: UUID) {
        guard mode == .guest,
              let connectionMode else {
            return
        }

        let isBluetoothRoom = BluetoothRoomTransport.isBluetoothRoomID(roomID)
        if connectionMode == .wifi, isBluetoothRoom {
            state = .failed("This QR code belongs to a Bluetooth room. Select Bluetooth to join it.")
            return
        }
        if connectionMode == .bluetooth, !isBluetoothRoom {
            state = .failed("This QR code belongs to a Wi-Fi room. Select Wi-Fi to join it.")
            return
        }

        if let room = nearbyRooms.first(where: { $0.roomID == roomID }) {
            join(room)
            return
        }

        scannedRoomID = roomID
        state = .waitingForScannedRoom
    }

    func updateTimeLimit(_ timeLimit: Int) {
        guard mode == .host,
              !isGameStarted,
              Self.availableTimeLimits.contains(timeLimit) else {
            return
        }

        gameSettings = RoomGameSettings(
            timeLimit: timeLimit,
            topic: gameSettings.topic,
            numberOfRounds: gameSettings.numberOfRounds
        )
        broadcastSettings()
    }

    func updateTopic(_ topic: WordTopic) {
        guard mode == .host,
              !isGameStarted else {
            return
        }

        gameSettings = RoomGameSettings(
            timeLimit: gameSettings.timeLimit,
            topic: topic,
            numberOfRounds: gameSettings.numberOfRounds
        )
        broadcastSettings()
    }

    func updateNumberOfRounds(_ numberOfRounds: Int) {
        guard mode == .host,
              !isGameStarted,
              numberOfRounds >= 1 else {
            return
        }

        gameSettings = RoomGameSettings(
            timeLimit: gameSettings.timeLimit,
            topic: gameSettings.topic,
            numberOfRounds: numberOfRounds
        )
        broadcastSettings()
    }

    func startGame() {
        guard mode == .host,
              players.count >= 2,
              !isGameStarted,
              let firstDrawerID = playerIDs.first else {
            return
        }

        do {
            let choices = try WordLibrary.choices(for: gameSettings.topic)
            gamePlayerIDs = playerIDs
            playerScores = zip(playerIDs, players).map { playerID, playerName in
                RoomPlayerScore(
                    playerID: playerID,
                    playerName: playerName,
                    points: 0
                )
            }
            finalRankings = []
            currentRound = 1
            isGameStarted = true
            beginTurn(
                drawerID: firstDrawerID,
                choices: choices,
                isInitialTurn: true
            )
        } catch {
            state = .failed(error.localizedDescription)
        }
    }

    func selectWord(_ word: String) {
        guard isChoosingWord,
              wordChoices.contains(word),
              let roomID else {
            return
        }

        switch mode {
        case .host:
            beginDrawingRound(with: word)
        case .guest:
            guard let clientPeer else { return }
            wordToDraw = word
            wordChoices = []
            send(
                .selectWord(
                    roomID: roomID,
                    playerID: localPlayerID,
                    word: word
                ),
                through: clientPeer
            )
        case .idle:
            break
        }
    }

    func skipTurn() {
        guard canDraw,
              let roomID else {
            return
        }

        switch mode {
        case .host:
            finishRound()
        case .guest:
            guard let clientPeer else { return }
            sketchTools.flushPendingTransmission()
            sendDrawerCheckpoint(through: clientPeer)
            drawingIsFinalizing = true
            send(
                .skipTurn(
                    roomID: roomID,
                    playerID: localPlayerID
                ),
                through: clientPeer
            )
            roundTimerTask?.cancel()
            roundTimerTask = nil
            gamePhase = .choosingWord
            remainingSeconds = 0
            wordToDraw = nil
        case .idle:
            break
        }
    }

    @discardableResult
    func sendWord(_ word: String) -> Bool {
        guard canSubmitWord,
              let roomID else {
            return false
        }

        let normalizedWord = Self.normalizedViewerWord(word)
        guard !normalizedWord.isEmpty else { return false }

        let wordDrop = WordDrop(
            id: UUID(),
            playerName: localPlayerName,
            text: normalizedWord,
            horizontalPosition: Double.random(in: 0.12...0.88)
        )

        switch mode {
        case .host:
            processGuess(wordDrop, from: localPlayerID)
            return true
        case .guest:
            guard let clientPeer else { return false }
            send(
                .wordDrop(
                    roomID: roomID,
                    playerID: localPlayerID,
                    wordDrop: wordDrop
                ),
                through: clientPeer
            )
            return true
        case .idle:
            return false
        }
    }

    func stop() {
        stopTransport()
        mode = .idle
        connectionMode = nil
        sketchTools.transmissionInterval = .milliseconds(33)
        localPlayerName = ""
        roomID = nil
        roomName = ""
        players = []
        playerIDs = []
        nearbyRooms = []
        gameSettings = Self.defaultGameSettings
        resetGameplayState()
        state = .idle
    }

    static func normalizedPlayerName(_ name: String) -> String {
        RoomGameRules.normalizedPlayerName(name)
    }

    static func normalizedViewerWord(_ word: String) -> String {
        RoomGameRules.normalizedViewerWord(word)
    }

    private static func networkParameters() -> NWParameters {
        let parameters = NWParameters.tcp
        parameters.includePeerToPeer = true
        return parameters
    }

    private func startWiFiHosting(
        roomID: UUID,
        roomName: String
    ) -> Bool {
        do {
            let listener = try NWListener(using: Self.networkParameters())
            let txtRecord = NWTXTRecord([
                "roomID": roomID.uuidString,
                "roomName": roomName
            ])

            listener.service = NWListener.Service(
                name: roomID.uuidString,
                type: Self.bonjourServiceType,
                txtRecord: txtRecord
            )
            listener.newConnectionLimit = 15

            let currentGeneration = generation
            listener.newConnectionHandler = { [weak self] connection in
                guard let self else { return }

                Task { @MainActor in
                    self.accept(
                        connection,
                        generation: currentGeneration
                    )
                }
            }
            listener.stateUpdateHandler = { [weak self] newState in
                guard let self else { return }

                Task { @MainActor in
                    self.handleListenerState(
                        newState,
                        generation: currentGeneration
                    )
                }
            }

            self.listener = listener
            listener.start(queue: networkQueue)
            return true
        } catch {
            state = .failed("Could not create the room: \(error.localizedDescription)")
            return false
        }
    }

    private func startWiFiSearch() {
        let browser = NWBrowser(
            for: .bonjourWithTXTRecord(
                type: Self.bonjourServiceType,
                domain: nil
            ),
            using: Self.networkParameters()
        )
        let currentGeneration = generation

        browser.browseResultsChangedHandler = { [weak self] results, _ in
            guard let self else { return }

            Task { @MainActor in
                self.updateNearbyWiFiRooms(
                    from: results,
                    generation: currentGeneration
                )
            }
        }
        browser.stateUpdateHandler = { [weak self] newState in
            guard let self else { return }

            Task { @MainActor in
                self.handleBrowserState(
                    newState,
                    generation: currentGeneration
                )
            }
        }

        self.browser = browser
        browser.start(queue: networkQueue)
    }

    private func stopTransport() {
        generation += 1
        roundTimerTask?.cancel()
        roundTimerTask = nil
        activeWordDrops.removeAll()

        listener?.newConnectionHandler = nil
        listener?.stateUpdateHandler = nil
        listener?.cancel()
        listener = nil

        browser?.browseResultsChangedHandler = nil
        browser?.stateUpdateHandler = nil
        browser?.cancel()
        browser = nil

        clientConnection?.stateUpdateHandler = nil
        clientConnection?.cancel()
        clientConnection = nil

        for connection in hostConnections.values {
            connection.stateUpdateHandler = nil
            connection.cancel()
        }

        bluetoothTransport.stop()
        hostConnections.removeAll()
        hostPeers.removeAll()
        clientPeer = nil
        playerNamesByPeer.removeAll()
        playerIDsByPeer.removeAll()
        receiveBuffers.removeAll()
        resetDrawingSync()
        scannedRoomID = nil
        nearbyRooms = []
    }

    private func handleListenerState(
        _ newState: NWListener.State,
        generation: Int
    ) {
        guard generation == self.generation,
              mode == .host,
              connectionMode == .wifi else {
            return
        }

        switch newState {
        case .ready:
            state = .hosting
        case .failed(let error):
            state = .failed("Room advertising failed: \(error.localizedDescription)")
        case .waiting(let error):
            state = .failed("Waiting for the local network: \(error.localizedDescription)")
        case .setup, .cancelled:
            break
        @unknown default:
            break
        }
    }

    private func handleBrowserState(
        _ newState: NWBrowser.State,
        generation: Int
    ) {
        guard generation == self.generation,
              mode == .guest,
              connectionMode == .wifi else {
            return
        }

        switch newState {
        case .ready:
            if scannedRoomID == nil, clientConnection == nil {
                state = .searching
            }
        case .failed(let error):
            state = .failed("Room search failed: \(error.localizedDescription)")
        case .waiting(let error):
            state = .failed("Waiting for the local network: \(error.localizedDescription)")
        case .setup, .cancelled:
            break
        @unknown default:
            break
        }
    }

    private func updateNearbyWiFiRooms(
        from results: Set<NWBrowser.Result>,
        generation: Int
    ) {
        guard generation == self.generation,
              mode == .guest,
              connectionMode == .wifi else {
            return
        }

        var roomsByID: [UUID: NearbyRoom] = [:]

        for result in results {
            guard case .bonjour(let txtRecord) = result.metadata,
                  let roomIDString = txtRecord.dictionary["roomID"],
                  let roomID = UUID(uuidString: roomIDString),
                  let roomName = txtRecord.dictionary["roomName"] else {
                continue
            }

            roomsByID[roomID] = NearbyRoom(
                roomID: roomID,
                roomName: roomName,
                endpoint: .wifi(result.endpoint)
            )
        }

        nearbyRooms = roomsByID.values.sorted {
            $0.roomName.localizedCaseInsensitiveCompare($1.roomName)
                == .orderedAscending
        }
        joinScannedRoomIfAvailable()
    }

    private func accept(
        _ connection: NWConnection,
        generation: Int
    ) {
        guard generation == self.generation,
              mode == .host,
              connectionMode == .wifi else {
            connection.cancel()
            return
        }

        let identifier = ObjectIdentifier(connection)
        let peer = TransportPeer.wifi(identifier)
        hostConnections[identifier] = connection
        hostPeers.insert(peer)
        receiveBuffers[peer] = Data()
        configure(
            connection,
            isHostConnection: true,
            generation: generation
        )
        connection.start(queue: networkQueue)
    }

    private func configure(
        _ connection: NWConnection,
        isHostConnection: Bool,
        generation: Int
    ) {
        connection.stateUpdateHandler = { [weak self, weak connection] newState in
            guard let self, let connection else { return }

            Task { @MainActor in
                self.handleConnectionState(
                    newState,
                    connection: connection,
                    isHostConnection: isHostConnection,
                    generation: generation
                )
            }
        }
    }

    private func handleConnectionState(
        _ newState: NWConnection.State,
        connection: NWConnection,
        isHostConnection: Bool,
        generation: Int
    ) {
        guard generation == self.generation else { return }

        switch newState {
        case .ready:
            let peer = TransportPeer.wifi(ObjectIdentifier(connection))
            receiveBuffers[peer] = Data()
            receive(
                on: connection,
                isHostConnection: isHostConnection,
                generation: generation
            )

            if !isHostConnection {
                clientPeer = peer
                sendJoin(through: peer)
            }
        case .failed(let error):
            networkConnectionEnded(
                connection,
                isHostConnection: isHostConnection,
                message: error.localizedDescription
            )
        case .cancelled:
            networkConnectionEnded(
                connection,
                isHostConnection: isHostConnection,
                message: "The connection was closed."
            )
        case .setup, .preparing, .waiting:
            break
        @unknown default:
            break
        }
    }

    private func receive(
        on connection: NWConnection,
        isHostConnection: Bool,
        generation: Int
    ) {
        connection.receive(
            minimumIncompleteLength: 1,
            maximumLength: 65_536
        ) { [weak self, weak connection] data, _, isComplete, error in
            guard let self, let connection else { return }

            Task { @MainActor in
                guard generation == self.generation else { return }

                let peer = TransportPeer.wifi(ObjectIdentifier(connection))
                if let data, !data.isEmpty {
                    self.consume(data, from: peer)
                }

                if let error {
                    self.networkConnectionEnded(
                        connection,
                        isHostConnection: isHostConnection,
                        message: error.localizedDescription
                    )
                } else if isComplete {
                    self.networkConnectionEnded(
                        connection,
                        isHostConnection: isHostConnection,
                        message: "The connection was closed."
                    )
                } else {
                    self.receive(
                        on: connection,
                        isHostConnection: isHostConnection,
                        generation: generation
                    )
                }
            }
        }
    }

    private func networkConnectionEnded(
        _ connection: NWConnection,
        isHostConnection: Bool,
        message: String
    ) {
        let identifier = ObjectIdentifier(connection)
        hostConnections[identifier] = nil
        if clientConnection === connection {
            clientConnection = nil
        }
        peerEnded(
            .wifi(identifier),
            isHostConnection: isHostConnection,
            message: message
        )
    }

    private func handleBluetoothEvent(_ event: BluetoothRoomEvent) {
        switch event {
        case .hostReady:
            guard mode == .host,
                  connectionMode == .bluetooth else {
                return
            }
            state = .hosting
        case .roomsChanged(let rooms):
            guard mode == .guest,
                  connectionMode == .bluetooth,
                  clientPeer == nil else {
                return
            }

            nearbyRooms = rooms.map {
                NearbyRoom(
                    roomID: $0.roomID,
                    roomName: $0.roomName,
                    endpoint: .bluetooth($0.peripheralID)
                )
            }
            joinScannedRoomIfAvailable()
        case .peerConnected(let peerID):
            guard mode == .host,
                  connectionMode == .bluetooth else {
                return
            }

            let peer = TransportPeer.bluetooth(peerID)
            hostPeers.insert(peer)
            receiveBuffers[peer] = Data()
        case .guestReady(let peerID):
            guard mode == .guest,
                  connectionMode == .bluetooth else {
                return
            }

            let peer = TransportPeer.bluetooth(peerID)
            clientPeer = peer
            receiveBuffers[peer] = Data()
            sendJoin(through: peer)
        case .data(let peerID, let data):
            let peer = TransportPeer.bluetooth(peerID)
            if mode == .host {
                guard hostPeers.contains(peer) else { return }
            } else {
                guard mode == .guest,
                      clientPeer == peer else {
                    return
                }
            }
            consume(data, from: peer)
        case .peerDisconnected(let peerID, let message):
            peerEnded(
                .bluetooth(peerID),
                isHostConnection: mode == .host,
                message: message
            )
        case .failed(let message):
            guard mode != .idle,
                  connectionMode == .bluetooth else {
                return
            }
            state = .failed(message)
        }
    }

    private func joinScannedRoomIfAvailable() {
        guard let scannedRoomID,
              let scannedRoom = nearbyRooms.first(
                where: { $0.roomID == scannedRoomID }
              ) else {
            return
        }

        join(scannedRoom)
    }

    private func sendJoin(through peer: TransportPeer) {
        guard let roomID else { return }

        send(
            .join(
                roomID: roomID,
                playerID: localPlayerID,
                playerName: localPlayerName
            ),
            through: peer
        )
    }

    private func consume(_ data: Data, from peer: TransportPeer) {
        var buffer = receiveBuffers[peer, default: Data()]
        buffer.append(data)
        do {
            while let message = try RoomWireCodec.nextMessage(in: &buffer) {
                handle(message, from: peer)
                // Handling a malformed or unauthorized command can remove this peer.
                guard hostPeers.contains(peer) || clientPeer == peer else { return }
            }
            receiveBuffers[peer] = buffer
        } catch {
            receiveBuffers[peer] = nil
            reject(peer)
        }
    }

    private func handle(
        _ message: RoomWireMessage,
        from peer: TransportPeer
    ) {
        switch (mode, message.kind) {
        case (.host, .join):
            guard hostPeers.contains(peer),
                  message.roomID == roomID,
                  message.protocolVersion == RoomWireMessage.protocolVersion,
                  let playerID = message.playerID,
                  playerID != localPlayerID,
                  !playerIDsByPeer.values.contains(playerID),
                  let playerName = message.playerName else {
                reject(peer)
                return
            }

            let normalizedName = Self.normalizedPlayerName(playerName)
            guard !normalizedName.isEmpty else {
                reject(peer)
                return
            }

            playerNamesByPeer[peer] = normalizedName
            playerIDsByPeer[peer] = playerID
            refreshRoster()
            sendGameSnapshot(to: peer, playerID: playerID)

        case (.guest, .roster):
            guard message.protocolVersion == RoomWireMessage.protocolVersion else {
                state = .failed("Update Skrbl on both devices to join this room.")
                return
            }
            guard message.roomID == roomID,
                  let roomName = message.roomName,
                  let players = message.players,
                  let playerIDs = message.playerIDs,
                  players.count == playerIDs.count else {
                return
            }

            self.roomName = roomName
            self.players = players
            self.playerIDs = playerIDs
            guessedPlayerIDs.formIntersection(playerIDs)
            state = .connected

        case (.guest, .settings):
            guard message.roomID == roomID,
                  let settings = message.settings,
                  Self.availableTimeLimits.contains(settings.timeLimit),
                  settings.numberOfRounds >= 1 else {
                return
            }
            gameSettings = settings

        case (.guest, .startGame):
            guard message.roomID == roomID,
                  let currentDrawerID = message.currentDrawerID,
                  let roundNumber = message.roundNumber,
                  (1...gameSettings.numberOfRounds).contains(roundNumber) else {
                return
            }

            currentRound = roundNumber
            if let incomingScores = message.playerScores,
               let approvedScores = validatedPlayerScores(incomingScores) {
                playerScores = approvedScores
            } else {
                playerScores = zeroedPlayerScores()
            }
            finalRankings = []
            isGameStarted = true
            prepareForChoosing(drawerID: currentDrawerID)

        case (.guest, .wordChoices):
            guard message.roomID == roomID,
                  gamePhase == .choosingWord,
                  message.currentDrawerID == localPlayerID,
                  currentDrawerID == localPlayerID,
                  let choices = message.wordChoices,
                  choices.count == 3 else {
                return
            }
            wordChoices = choices

        case (.host, .selectWord):
            guard message.roomID == roomID,
                  gamePhase == .choosingWord,
                  let currentDrawerID,
                  let playerID = message.playerID,
                  playerID == currentDrawerID,
                  playerIDsByPeer[peer] == currentDrawerID,
                  let selectedWord = message.selectedWord,
                  pendingWordChoices.contains(selectedWord) else {
                return
            }
            beginDrawingRound(with: selectedWord)

        case (.guest, .roundStarted):
            guard message.roomID == roomID,
                  let currentDrawerID = message.currentDrawerID,
                  let drawingSessionID = message.drawingSessionID,
                  let remainingSeconds = message.remainingSeconds,
                  remainingSeconds > 0 else {
                return
            }

            self.currentDrawerID = currentDrawerID
            self.drawingSessionID = drawingSessionID
            drawingSequence = 0
            drawingStrokeID = nil
            awaitingDrawingResync = false
            drawingIsFinalizing = false
            drawingAcknowledgements.removeAll()
            gamePhase = .drawing
            wordChoices = []
            if currentDrawerID != localPlayerID {
                wordToDraw = nil
            }
            wordHint = validatedWordHint(message.wordHint) ?? ""
            guessedPlayerIDs = []
            activeWordDrops.removeAll()
            sketchTools.reset()
            startRoundCountdown(
                seconds: remainingSeconds,
                hostControlsRound: false
            )

        case (.host, .drawing):
            guard message.roomID == roomID,
                  gamePhase == .drawing,
                  finalDrawingSequence == nil,
                  let currentDrawerID,
                  message.playerID == currentDrawerID,
                  playerIDsByPeer[peer] == currentDrawerID,
                  let drawingCommand = message.drawingCommand else {
                return
            }

            if applyIncomingDrawing(message, command: drawingCommand, from: peer) {
                if awaitingFinalDrawerCheckpoint && drawingCommand.action == .snapshot {
                    awaitingFinalDrawerCheckpoint = false
                    sendFinalDrawingCheckpoint()
                } else {
                    broadcast(message, excluding: peer)
                }
            }

        case (.guest, .drawing):
            guard message.roomID == roomID,
                  let currentDrawerID,
                  message.playerID == currentDrawerID,
                  let drawingCommand = message.drawingCommand,
                  (gamePhase == .drawing || (
                    currentDrawerID == localPlayerID
                        && drawingCommand.action == .snapshot
                  )) else {
                return
            }
            _ = applyIncomingDrawing(message, command: drawingCommand, from: peer)

        case (.host, .drawingAck):
            guard message.roomID == roomID,
                  message.drawingSessionID == drawingSessionID,
                  let sequence = message.drawingSequence,
                  sequence >= 0,
                  sequence <= drawingSequence else { return }
            drawingAcknowledgements[peer] = max(
                drawingAcknowledgements[peer] ?? 0, sequence
            )
            if let finalDrawingSequence,
               sequence >= finalDrawingSequence,
               pendingFinalAcks.contains(peer) {
                pendingFinalAcks.remove(peer)
                if pendingFinalAcks.isEmpty { completeRoundFinish() }
            }

        case (.guest, .drawingAck):
            break

        case (.host, .drawingCheckpoint):
            guard message.roomID == roomID,
                  message.drawingSessionID == drawingSessionID,
                  gamePhase == .drawing,
                  playerIDsByPeer[peer] == currentDrawerID,
                  let sequence = message.drawingSequence,
                  sequence >= 0 else { return }
            if sequence == drawingSequence && !awaitingDrawingResync {
                drawerConfirmedSequence = sequence
                if awaitingFinalDrawerCheckpoint {
                    awaitingFinalDrawerCheckpoint = false
                    sendFinalDrawingCheckpoint()
                }
            } else if sequence > drawingSequence {
                requestDrawingResync(from: peer)
            }

        case (.guest, .drawingCheckpoint):
            guard message.roomID == roomID,
                  message.drawingSessionID == drawingSessionID,
                  (gamePhase == .drawing || currentDrawerID == localPlayerID),
                  let sequence = message.drawingSequence,
                  sequence >= 0 else { return }
            if sequence == drawingSequence + 1 && !awaitingDrawingResync {
                drawingSequence = sequence
                if currentDrawerID == localPlayerID {
                    drawingIsFinalizing = true
                }
                acknowledgeDrawing(to: peer)
            } else if sequence > drawingSequence {
                requestDrawingResync(from: peer)
            } else {
                acknowledgeDrawing(to: peer)
            }

        case (.host, .drawingResyncRequest):
            guard message.roomID == roomID,
                  message.drawingSessionID == drawingSessionID,
                  gamePhase == .drawing,
                  !awaitingDrawingResync,
                  let sequence = message.drawingSequence,
                  sequence >= 0,
                  sequence <= drawingSequence else { return }
            sendDrawingSnapshot(through: peer)

        case (.guest, .drawingCheckpointRequest):
            guard message.roomID == roomID,
                  message.drawingSessionID == drawingSessionID,
                  currentDrawerID == localPlayerID,
                  let sequence = message.drawingSequence,
                  sequence >= 0 else { return }
            sketchTools.flushPendingTransmission()
            drawingIsFinalizing = true
            sendDrawerCheckpoint(through: peer)

        case (.guest, .drawingResyncRequest):
            guard message.roomID == roomID,
                  message.drawingSessionID == drawingSessionID,
                  currentDrawerID == localPlayerID,
                  let sequence = message.drawingSequence,
                  sequence >= 0 else { return }
            sketchTools.flushPendingTransmission()
            sendDrawingSnapshot(through: peer)

        case (.host, .wordDrop):
            guard message.roomID == roomID,
                  gamePhase == .drawing,
                  let senderID = message.playerID,
                  playerIDsByPeer[peer] == senderID,
                  let incomingWordDrop = message.wordDrop,
                  let approvedWordDrop = validatedWordDrop(incomingWordDrop),
                  !activeWordDrops.contains(where: { $0.id == approvedWordDrop.id }) else {
                return
            }
            processGuess(approvedWordDrop, from: senderID)

        case (.guest, .wordDrop):
            guard message.roomID == roomID,
                  gamePhase == .drawing,
                  let incomingWordDrop = message.wordDrop,
                  let approvedWordDrop = validatedWordDrop(incomingWordDrop) else {
                return
            }
            presentWordDrop(approvedWordDrop)

        case (.guest, .wordHint):
            guard message.roomID == roomID,
                  gamePhase == .drawing,
                  let approvedWordHint = validatedWordHint(message.wordHint) else {
                return
            }
            wordHint = approvedWordHint

        case (.host, .skipTurn):
            guard message.roomID == roomID,
                  gamePhase == .drawing,
                  let currentDrawerID,
                  message.playerID == currentDrawerID,
                  playerIDsByPeer[peer] == currentDrawerID else {
                return
            }
            finishRound()

        case (.guest, .drawingTurn):
            guard message.roomID == roomID,
                  isGameStarted,
                  let currentDrawerID = message.currentDrawerID,
                  let roundNumber = message.roundNumber,
                  (1...gameSettings.numberOfRounds).contains(roundNumber),
                  playerIDs.contains(currentDrawerID) else {
                return
            }
            currentRound = roundNumber
            if let incomingScores = message.playerScores,
               let approvedScores = validatedPlayerScores(incomingScores) {
                playerScores = approvedScores
            }
            prepareForChoosing(drawerID: currentDrawerID)

        case (.guest, .guessStatus):
            guard message.roomID == roomID,
                  isGameStarted,
                  let guessedPlayerIDs = message.guessedPlayerIDs else {
                return
            }
            self.guessedPlayerIDs = Set(
                guessedPlayerIDs.filter { playerIDs.contains($0) }
            )
            if let incomingScores = message.playerScores,
               let approvedScores = validatedPlayerScores(incomingScores) {
                playerScores = approvedScores
            }

        case (.guest, .gameEnded):
            guard message.roomID == roomID else {
                return
            }
            let approvedScores = message.playerScores.flatMap(
                validatedPlayerScores
            ) ?? playerScores
            guard !approvedScores.isEmpty else { return }
            completeGame(with: approvedScores)

        default:
            break
        }
    }

    private func validatedWordDrop(_ wordDrop: WordDrop) -> WordDrop? {
        let normalizedPlayerName = Self.normalizedPlayerName(wordDrop.playerName)
        let normalizedWord = Self.normalizedViewerWord(wordDrop.text)
        guard !normalizedPlayerName.isEmpty,
              !normalizedWord.isEmpty,
              wordDrop.horizontalPosition.isFinite else {
            return nil
        }

        return WordDrop(
            id: wordDrop.id,
            playerName: normalizedPlayerName,
            text: normalizedWord,
            horizontalPosition: min(max(wordDrop.horizontalPosition, 0.08), 0.92)
        )
    }

    private func validatedWordHint(_ incomingHint: String?) -> String? {
        guard let incomingHint,
              !incomingHint.isEmpty,
              incomingHint.count <= 160,
              !incomingHint.contains(where: { $0.isNewline }) else {
            return nil
        }
        return incomingHint
    }

    private func validatedPlayerScores(
        _ scores: [RoomPlayerScore]
    ) -> [RoomPlayerScore]? {
        guard scores.count == playerIDs.count,
              !scores.isEmpty,
              Set(scores.map(\.playerID)).count == scores.count else {
            return nil
        }

        var approvedScores: [RoomPlayerScore] = []
        for score in scores {
            guard score.points >= 0,
                  let playerIndex = playerIDs.firstIndex(of: score.playerID),
                  players.indices.contains(playerIndex) else {
                return nil
            }

            approvedScores.append(
                RoomPlayerScore(
                    playerID: score.playerID,
                    playerName: players[playerIndex],
                    points: score.points
                )
            )
        }

        return approvedScores
    }

    private func zeroedPlayerScores() -> [RoomPlayerScore] {
        zip(playerIDs, players).map { playerID, playerName in
            RoomPlayerScore(
                playerID: playerID,
                playerName: playerName,
                points: 0
            )
        }
    }

    private func presentWordDrop(_ wordDrop: WordDrop) {
        guard !activeWordDrops.contains(where: { $0.id == wordDrop.id }) else {
            return
        }

        activeWordDrops.append(wordDrop)
        Task { [weak self] in
            do {
                try await Task.sleep(for: .seconds(4.25))
            } catch {
                return
            }
            self?.activeWordDrops.removeAll { $0.id == wordDrop.id }
        }
    }

    private func processGuess(_ wordDrop: WordDrop, from playerID: UUID) {
        guard mode == .host,
              gamePhase == .drawing,
              playerID != currentDrawerID,
              let playerIndex = playerIDs.firstIndex(of: playerID),
              players.indices.contains(playerIndex),
              !guessedPlayerIDs.contains(playerID),
              let roomID,
              let currentSecretWord else {
            return
        }

        if RoomGameRules.guessKey(wordDrop.text) == RoomGameRules.guessKey(currentSecretWord) {
            let timeBasedPoints = RoomGameRules.correctGuessPoints(
                remainingSeconds: remainingSeconds,
                timeLimit: gameSettings.timeLimit
            )
            let awardedPoints = RoomGameRules.pointsAfterHintPenalty(
                timeBasedPoints,
                revealedLetterCount: revealedHintIndices.count
            )
            addPoints(awardedPoints, to: playerID)
            roundGuessPoints[playerID] = awardedPoints
            guessedPlayerIDs.insert(playerID)
            broadcastGuessStatus()
            if allViewersHaveGuessed {
                scheduleRoundFinishAfterCorrectGuess()
            }
        } else {
            let approvedWordDrop = WordDrop(
                id: wordDrop.id,
                playerName: players[playerIndex],
                text: wordDrop.text,
                horizontalPosition: wordDrop.horizontalPosition
            )
            presentWordDrop(approvedWordDrop)
            broadcast(
                .wordDrop(
                    roomID: roomID,
                    playerID: playerID,
                    wordDrop: approvedWordDrop
                )
            )
        }
    }

    private func prepareWordHint(for word: String) {
        hintCharacters = Array(word)
        hintRevealOrder = hintCharacters.indices
            .filter { RoomGameRules.isHintLetter(hintCharacters[$0]) }
            .shuffled()
        revealedHintIndices = []
        wordHint = formattedWordHint()
    }

    private func revealNextHintLetterIfNeeded() {
        guard mode == .host,
              gamePhase == .drawing,
              let roomID,
              !hintRevealOrder.isEmpty,
              remainingSeconds > 0,
              gameSettings.timeLimit > 0 else {
            return
        }

        let elapsedFraction = 1
            - Double(remainingSeconds) / Double(gameSettings.timeLimit)
        guard elapsedFraction > 0.50 else { return }

        let revealProgress = min((elapsedFraction - 0.50) / 0.50, 1)
        let targetRevealCount = Int(
            ceil(revealProgress * Double(hintRevealOrder.count))
        )
        guard revealedHintIndices.count < targetRevealCount,
              let nextIndex = hintRevealOrder.first(where: {
                  !revealedHintIndices.contains($0)
              }) else {
            return
        }

        revealedHintIndices.insert(nextIndex)
        wordHint = formattedWordHint()
        broadcast(
            .wordHint(
                roomID: roomID,
                wordHint: wordHint
            )
        )
    }

    private func formattedWordHint() -> String {
        RoomGameRules.wordHint(
            characters: hintCharacters,
            revealedIndices: revealedHintIndices
        )
    }

    private func resetWordHintState() {
        wordHint = ""
        hintCharacters = []
        hintRevealOrder = []
        revealedHintIndices = []
    }

    private func addPoints(_ points: Int, to playerID: UUID) {
        guard points > 0,
              let scoreIndex = playerScores.firstIndex(where: {
                  $0.playerID == playerID
              }) else {
            return
        }

        let currentScore = playerScores[scoreIndex]
        playerScores[scoreIndex] = RoomPlayerScore(
            playerID: currentScore.playerID,
            playerName: currentScore.playerName,
            points: currentScore.points + points
        )
    }

    private var allViewersHaveGuessed: Bool {
        !roundEligibleGuesserIDs.isEmpty
            && roundEligibleGuesserIDs.isSubset(of: guessedPlayerIDs)
    }

    private func resetGameplayState() {
        clearTurnState()
        isGameStarted = false
        gamePhase = .lobby
        currentDrawerID = nil
        currentRound = 0
        gamePlayerIDs = []
        playerScores = []
        finalRankings = []
    }

    private func prepareForChoosing(drawerID: UUID) {
        clearTurnState()
        currentDrawerID = drawerID
        gamePhase = .choosingWord
    }

    private func clearTurnState() {
        roundTimerTask?.cancel()
        roundTimerTask = nil
        pendingWordChoices = []
        wordChoices = []
        currentSecretWord = nil
        wordToDraw = nil
        resetWordHintState()
        remainingSeconds = 0
        guessedPlayerIDs = []
        roundEligibleGuesserIDs = []
        roundGuessPoints = [:]
        hasAwardedDrawerForCurrentTurn = false
        activeWordDrops.removeAll()
        sketchTools.reset()
        resetDrawingSync()
    }

    private func beginTurn(
        drawerID: UUID,
        choices: [String],
        isInitialTurn: Bool
    ) {
        guard mode == .host,
              isGameStarted,
              choices.count == 3,
              let roomID else {
            return
        }

        prepareForChoosing(drawerID: drawerID)
        pendingWordChoices = choices
        if drawerID == localPlayerID {
            wordChoices = choices
        }

        if isInitialTurn {
            broadcast(
                .startGame(
                    roomID: roomID,
                    currentDrawerID: drawerID,
                    roundNumber: currentRound,
                    playerScores: playerScores
                )
            )
        } else {
            broadcast(
                .drawingTurn(
                    roomID: roomID,
                    currentDrawerID: drawerID,
                    roundNumber: currentRound,
                    playerScores: playerScores
                )
            )
        }

        if drawerID != localPlayerID,
           let drawerPeer = peer(for: drawerID) {
            send(
                .wordChoices(
                    roomID: roomID,
                    currentDrawerID: drawerID,
                    choices: choices
                ),
                through: drawerPeer
            )
        }
    }

    private func beginDrawingRound(with word: String) {
        guard mode == .host,
              gamePhase == .choosingWord,
              pendingWordChoices.contains(word),
              let roomID,
              let currentDrawerID else {
            return
        }

        currentSecretWord = word
        wordToDraw = currentDrawerID == localPlayerID ? word : nil
        prepareWordHint(for: word)
        pendingWordChoices = []
        wordChoices = []
        guessedPlayerIDs = []
        roundEligibleGuesserIDs = Set(
            playerIDs.filter { $0 != currentDrawerID }
        )
        roundGuessPoints = [:]
        hasAwardedDrawerForCurrentTurn = false
        activeWordDrops.removeAll()
        sketchTools.reset()
        let drawingSessionID = UUID()
        self.drawingSessionID = drawingSessionID
        drawingSequence = 0
        drawingStrokeID = nil
        awaitingDrawingResync = false
        drawingAcknowledgements.removeAll()
        gamePhase = .drawing

        broadcast(
            .roundStarted(
                roomID: roomID,
                currentDrawerID: currentDrawerID,
                drawingSessionID: drawingSessionID,
                remainingSeconds: gameSettings.timeLimit,
                wordHint: wordHint
            )
        )
        startRoundCountdown(
            seconds: gameSettings.timeLimit,
            hostControlsRound: true
        )
    }

    private func startRoundCountdown(
        seconds: Int,
        hostControlsRound: Bool
    ) {
        roundTimerTask?.cancel()
        remainingSeconds = max(seconds, 0)

        roundTimerTask = Task { [weak self] in
            while let self, self.remainingSeconds > 0 {
                do {
                    try await Task.sleep(for: .seconds(1))
                } catch {
                    return
                }
                guard !Task.isCancelled else { return }
                self.remainingSeconds -= 1
                if hostControlsRound {
                    self.revealNextHintLetterIfNeeded()
                }
            }

            guard hostControlsRound,
                  let self,
                  self.mode == .host,
                  self.gamePhase == .drawing else {
                return
            }
            self.finishRound()
        }
    }

    private func scheduleRoundFinishAfterCorrectGuess() {
        roundTimerTask?.cancel()
        roundTimerTask = Task { [weak self] in
            do {
                try await Task.sleep(for: .seconds(1.2))
            } catch {
                return
            }

            guard let self,
                  self.mode == .host,
                  self.gamePhase == .drawing,
                  self.allViewersHaveGuessed else {
                return
            }
            self.finishRound()
        }
    }

    private func finishRound() {
        guard mode == .host,
              isGameStarted,
              gamePhase == .drawing,
              finalDrawingSequence == nil,
              !awaitingFinalDrawerCheckpoint else {
            return
        }

        roundTimerTask?.cancel()
        roundTimerTask = nil
        if let currentDrawerID,
           currentDrawerID != localPlayerID,
           let drawerPeer = peer(for: currentDrawerID) {
            if drawerConfirmedSequence == drawingSequence && !awaitingDrawingResync {
                sendFinalDrawingCheckpoint()
            } else {
                awaitingFinalDrawerCheckpoint = true
                requestFinalDrawerCheckpoint(from: drawerPeer)
            }
        } else {
            sketchTools.flushPendingTransmission()
            sendFinalDrawingCheckpoint()
        }
    }

    private func requestFinalDrawerCheckpoint(from peer: TransportPeer) {
        guard awaitingFinalDrawerCheckpoint,
              let roomID,
              let drawingSessionID else { return }
        send(
            .drawingCheckpointRequest(
                roomID: roomID,
                sessionID: drawingSessionID,
                sequence: drawingSequence
            ),
            through: peer
        )
        roundFinishTask?.cancel()
        roundFinishTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(10))
            guard !Task.isCancelled,
                  let self,
                  self.awaitingFinalDrawerCheckpoint else { return }
            self.requestFinalDrawerCheckpoint(from: peer)
        }
    }

    private func sendFinalDrawingCheckpoint() {
        guard mode == .host,
              gamePhase == .drawing,
              finalDrawingSequence == nil,
              let roomID,
              let drawingSessionID else { return }

        roundFinishTask?.cancel()
        roundFinishTask = nil
        drawingSequence += 1
        finalDrawingSequence = drawingSequence
        pendingFinalAcks = Set(
            hostPeers.filter { playerIDsByPeer[$0] != nil }
        )
        finalSyncRetryCount = 0
        broadcast(
            .drawingCheckpoint(
                roomID: roomID,
                sessionID: drawingSessionID,
                sequence: drawingSequence
            )
        )
        if pendingFinalAcks.isEmpty {
            completeRoundFinish()
        } else {
            scheduleFinalSyncTimeout()
        }
    }

    private func scheduleFinalSyncTimeout() {
        roundFinishTask?.cancel()
        roundFinishTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(8))
            guard !Task.isCancelled, let self else { return }
            if self.finalSyncRetryCount == 0 {
                self.finalSyncRetryCount = 1
                for peer in self.pendingFinalAcks {
                    self.sendDrawingSnapshot(through: peer)
                }
                self.scheduleFinalSyncTimeout()
            } else {
                self.completeRoundFinish()
            }
        }
    }

    private func completeRoundFinish() {
        guard mode == .host,
              gamePhase == .drawing,
              finalDrawingSequence != nil else { return }
        roundFinishTask?.cancel()
        roundFinishTask = nil
        pendingFinalAcks.removeAll()
        drawingAcknowledgements.removeAll()
        finalDrawingSequence = nil
        finalSyncRetryCount = 0
        awardDrawerForCurrentTurn()
        broadcastGuessStatus()
        advanceDrawingTurn()
    }

    private func resetDrawingSync() {
        roundFinishTask?.cancel()
        roundFinishTask = nil
        drawingSessionID = nil
        drawingSequence = 0
        drawingStrokeID = nil
        awaitingDrawingResync = false
        awaitingFinalDrawerCheckpoint = false
        drawerConfirmedSequence = nil
        drawingIsFinalizing = false
        pendingFinalAcks.removeAll()
        drawingAcknowledgements.removeAll()
        finalDrawingSequence = nil
        finalSyncRetryCount = 0
    }

    private func awardDrawerForCurrentTurn() {
        guard !hasAwardedDrawerForCurrentTurn,
              let currentDrawerID else {
            return
        }

        hasAwardedDrawerForCurrentTurn = true
        let correctPoints = roundEligibleGuesserIDs.compactMap {
            roundGuessPoints[$0]
        }
        guard !correctPoints.isEmpty,
              !roundEligibleGuesserIDs.isEmpty else {
            return
        }

        let averagePoints = Double(correctPoints.reduce(0, +))
            / Double(correctPoints.count)
        let participation = Double(correctPoints.count)
            / Double(roundEligibleGuesserIDs.count)
        let drawerPoints = Int(
            (
                averagePoints
                    * (0.5 + 0.5 * participation)
                    * 0.90
            ).rounded()
        )
        addPoints(min(max(drawerPoints, 0), 100), to: currentDrawerID)
    }

    private func advanceDrawingTurn(
        previousOrder: [UUID]? = nil
    ) {
        guard isGameStarted else { return }

        let turnOrder = previousOrder ?? gamePlayerIDs
        let activePlayerIDs = turnOrder.filter { playerIDs.contains($0) }
        gamePlayerIDs = activePlayerIDs

        guard let nextTurn = RoomGameRules.nextTurn(
            after: currentDrawerID,
            previousOrder: turnOrder,
            activePlayerIDs: activePlayerIDs,
            round: currentRound,
            numberOfRounds: gameSettings.numberOfRounds
        ) else {
            endGame()
            return
        }
        currentRound = nextTurn.round

        do {
            let choices = try WordLibrary.choices(for: gameSettings.topic)
            beginTurn(
                drawerID: nextTurn.drawerID,
                choices: choices,
                isInitialTurn: false
            )
        } catch {
            state = .failed(error.localizedDescription)
        }
    }

    private func endGame() {
        guard mode == .host,
              let roomID else {
            return
        }

        let rankings = sortedRankings(from: playerScores)
        broadcast(
            .gameEnded(
                roomID: roomID,
                playerScores: rankings
            )
        )
        completeGame(with: rankings)
    }

    private func completeGame(with rankings: [RoomPlayerScore]) {
        clearTurnState()
        isGameStarted = false
        gamePhase = .lobby
        currentDrawerID = nil
        currentRound = 0
        gamePlayerIDs = []
        playerScores = rankings
        finalRankings = sortedRankings(from: rankings)
    }

    private func sortedRankings(
        from scores: [RoomPlayerScore]
    ) -> [RoomPlayerScore] {
        scores.sorted { first, second in
            if first.points == second.points {
                return first.playerName.localizedCaseInsensitiveCompare(
                    second.playerName
                ) == .orderedAscending
            }
            return first.points > second.points
        }
    }

    private func sendGameSnapshot(
        to peer: TransportPeer,
        playerID: UUID
    ) {
        guard mode == .host,
              let roomID else {
            return
        }

        // Flush before the new peer enters the round, so its snapshot and the
        // next live batch cannot contain the same pending local points.
        sketchTools.flushPendingTransmission()
        send(
            .settings(roomID: roomID, settings: gameSettings),
            through: peer
        )

        guard isGameStarted,
              let currentDrawerID else {
            return
        }

        send(
            .startGame(
                roomID: roomID,
                currentDrawerID: currentDrawerID,
                roundNumber: currentRound,
                playerScores: playerScores
            ),
            through: peer
        )

        switch gamePhase {
        case .lobby:
            break
        case .choosingWord:
            if playerID == currentDrawerID {
                send(
                    .wordChoices(
                        roomID: roomID,
                        currentDrawerID: currentDrawerID,
                        choices: pendingWordChoices
                    ),
                    through: peer
                )
            }
        case .drawing:
            guard let drawingSessionID else { return }
            send(
                .roundStarted(
                    roomID: roomID,
                    currentDrawerID: currentDrawerID,
                    drawingSessionID: drawingSessionID,
                    remainingSeconds: max(remainingSeconds, 1),
                    wordHint: wordHint
                ),
                through: peer
            )
            send(
                .drawing(
                    roomID: roomID,
                    playerID: currentDrawerID,
                    command: sketchTools.snapshotCommand,
                    sessionID: drawingSessionID,
                    strokeID: drawingStrokeID,
                    sequence: drawingSequence
                ),
                through: peer
            )
            send(
                .guessStatus(
                    roomID: roomID,
                    guessedPlayerIDs: orderedGuessedPlayerIDs,
                    playerScores: playerScores
                ),
                through: peer
            )
        }
    }

    private func refreshRoster() {
        guard mode == .host,
              let roomID else {
            return
        }

        let previousDrawerID = currentDrawerID
        let previousGamePlayerIDs = gamePlayerIDs
        let guests: [(name: String, playerID: UUID)] = playerNamesByPeer
            .compactMap { peer, name in
                guard let playerID = playerIDsByPeer[peer] else {
                    return nil
                }
                return (name: name, playerID: playerID)
            }
            .sorted { first, second in
                let comparison = first.name.localizedCaseInsensitiveCompare(second.name)
                if comparison == .orderedSame {
                    return first.playerID.uuidString < second.playerID.uuidString
                }
                return comparison == .orderedAscending
            }

        players = [localPlayerName] + guests.map { $0.name }
        playerIDs = [localPlayerID] + guests.map { $0.playerID }
        gamePlayerIDs.removeAll { !playerIDs.contains($0) }
        guessedPlayerIDs.formIntersection(playerIDs)
        roundEligibleGuesserIDs.formIntersection(playerIDs)
        if isGameStarted {
            playerScores.removeAll { !playerIDs.contains($0.playerID) }
            let scoredPlayerIDs = Set(playerScores.map(\.playerID))
            for (playerID, playerName) in zip(playerIDs, players)
            where !scoredPlayerIDs.contains(playerID) {
                playerScores.append(
                    RoomPlayerScore(
                        playerID: playerID,
                        playerName: playerName,
                        points: 0
                    )
                )
            }
        }

        broadcast(
            .roster(
                roomID: roomID,
                roomName: roomName,
                players: players,
                playerIDs: playerIDs
            )
        )
        broadcastSettings()

        guard isGameStarted else { return }

        if let previousDrawerID,
           !playerIDs.contains(previousDrawerID) {
            advanceDrawingTurn(previousOrder: previousGamePlayerIDs)
        } else if gamePhase == .drawing {
            broadcastGuessStatus()
            if allViewersHaveGuessed {
                scheduleRoundFinishAfterCorrectGuess()
            }
        }
    }

    private var orderedGuessedPlayerIDs: [UUID] {
        playerIDs.filter { guessedPlayerIDs.contains($0) }
    }

    private func broadcastSettings() {
        guard mode == .host,
              let roomID else {
            return
        }
        broadcast(.settings(roomID: roomID, settings: gameSettings))
    }

    private func broadcastGuessStatus() {
        guard mode == .host,
              let roomID else {
            return
        }
        broadcast(
            .guessStatus(
                roomID: roomID,
                guessedPlayerIDs: orderedGuessedPlayerIDs,
                playerScores: playerScores
            )
        )
    }

    private func peer(for playerID: UUID) -> TransportPeer? {
        playerIDsByPeer.first { $0.value == playerID }?.key
    }

    private func sendLocalDrawing(_ command: SketchCommand) {
        guard canDraw,
              let roomID,
              let drawingSessionID else {
            return
        }

        switch command.action {
        case .beginStroke:
            drawingStrokeID = UUID()
        case .appendPoints, .continueStroke, .finishStroke:
            guard drawingStrokeID != nil else { return }
        case .fill, .snapshot:
            drawingStrokeID = nil
        }
        drawingSequence += 1

        let message = RoomWireMessage.drawing(
            roomID: roomID,
            playerID: localPlayerID,
            command: command,
            sessionID: drawingSessionID,
            strokeID: drawingStrokeID,
            sequence: drawingSequence
        )

        switch mode {
        case .host:
            broadcast(message)
        case .guest:
            guard let clientPeer else { return }
            send(message, through: clientPeer)
        case .idle:
            break
        }

        if command.action == .finishStroke {
            drawingStrokeID = nil
        }
    }

    private func applyIncomingDrawing(
        _ message: RoomWireMessage,
        command: SketchCommand,
        from peer: TransportPeer
    ) -> Bool {
        guard message.drawingSessionID == drawingSessionID,
              let sequence = message.drawingSequence,
              sequence >= 0 else { return false }

        if command.action == .snapshot {
            guard sequence >= drawingSequence,
                  (command.currentStroke == nil) == (message.drawingStrokeID == nil),
                  sketchTools.canApply(command) else { return false }
            sketchTools.applyRemote(command)
            drawingSequence = sequence
            drawingStrokeID = message.drawingStrokeID
            awaitingDrawingResync = false
            if mode == .host { drawerConfirmedSequence = sequence }
            acknowledgeDrawing(to: peer)
            return true
        }

        guard sequence > drawingSequence else { return false }
        guard !awaitingDrawingResync,
              sequence == drawingSequence + 1,
              strokeMatches(command, strokeID: message.drawingStrokeID),
              sketchTools.canApply(command) else {
            requestDrawingResync(from: peer)
            return false
        }

        sketchTools.applyRemote(command)
        drawingSequence = sequence
        if mode == .host { drawerConfirmedSequence = nil }
        switch command.action {
        case .beginStroke:
            drawingStrokeID = message.drawingStrokeID
        case .finishStroke, .fill:
            drawingStrokeID = nil
        case .continueStroke, .appendPoints, .snapshot:
            break
        }
        if sequence.isMultiple(of: 8) || command.action == .finishStroke {
            acknowledgeDrawing(to: peer)
        }
        return true
    }

    private func strokeMatches(_ command: SketchCommand, strokeID: UUID?) -> Bool {
        switch command.action {
        case .beginStroke:
            return strokeID != nil && drawingStrokeID == nil
        case .continueStroke, .appendPoints, .finishStroke:
            return strokeID != nil && strokeID == drawingStrokeID
        case .fill:
            return strokeID == nil
        case .snapshot:
            return true
        }
    }

    private func acknowledgeDrawing(to peer: TransportPeer) {
        guard let roomID, let drawingSessionID else { return }
        send(
            .drawingAck(
                roomID: roomID,
                sessionID: drawingSessionID,
                sequence: drawingSequence
            ),
            through: peer
        )
    }

    private func requestDrawingResync(from peer: TransportPeer) {
        guard !awaitingDrawingResync,
              let roomID,
              let drawingSessionID else { return }
        awaitingDrawingResync = true
        send(
            .drawingResyncRequest(
                roomID: roomID,
                sessionID: drawingSessionID,
                sequence: drawingSequence
            ),
            through: peer
        )
    }

    private func sendDrawingSnapshot(through peer: TransportPeer) {
        guard let roomID,
              let drawingSessionID,
              let currentDrawerID else { return }
        send(
            .drawing(
                roomID: roomID,
                playerID: currentDrawerID,
                command: sketchTools.snapshotCommand,
                sessionID: drawingSessionID,
                strokeID: drawingStrokeID,
                sequence: drawingSequence
            ),
            through: peer
        )
    }

    private func sendDrawerCheckpoint(through peer: TransportPeer) {
        guard let roomID, let drawingSessionID else { return }
        send(
            .drawingCheckpoint(
                roomID: roomID,
                sessionID: drawingSessionID,
                sequence: drawingSequence
            ),
            through: peer
        )
    }

    private func broadcast(
        _ message: RoomWireMessage,
        excluding excludedPeer: TransportPeer? = nil
    ) {
        for peer in hostPeers where peer != excludedPeer {
            send(message, through: peer)
        }
    }

    private func send(
        _ message: RoomWireMessage,
        through peer: TransportPeer
    ) {
        guard let packet = try? RoomWireCodec.packet(for: message) else { return }

        switch peer {
        case .wifi(let identifier):
            let connection: NWConnection?
            if let hostConnection = hostConnections[identifier] {
                connection = hostConnection
            } else if let clientConnection,
                      ObjectIdentifier(clientConnection) == identifier {
                connection = clientConnection
            } else {
                connection = nil
            }

            guard let connection else { return }
            connection.send(
                content: packet,
                completion: .contentProcessed { _ in }
            )
        case .bluetooth(let peerID):
            bluetoothTransport.send(packet, to: peerID)
        }
    }

    private func reject(_ peer: TransportPeer) {
        switch peer {
        case .wifi(let identifier):
            if let hostConnection = hostConnections[identifier] {
                hostConnection.cancel()
            } else if let clientConnection,
                      ObjectIdentifier(clientConnection) == identifier {
                clientConnection.cancel()
            }
        case .bluetooth(let peerID):
            bluetoothTransport.disconnect(peerID: peerID)
        }

        peerEnded(
            peer,
            isHostConnection: mode == .host,
            message: "The connection request was invalid."
        )
    }

    private func peerEnded(
        _ peer: TransportPeer,
        isHostConnection: Bool,
        message: String
    ) {
        receiveBuffers[peer] = nil

        if isHostConnection {
            let wasKnown = hostPeers.contains(peer)
                || playerNamesByPeer[peer] != nil
            hostPeers.remove(peer)
            pendingFinalAcks.remove(peer)
            drawingAcknowledgements[peer] = nil
            playerNamesByPeer[peer] = nil
            playerIDsByPeer[peer] = nil
            if finalDrawingSequence != nil && pendingFinalAcks.isEmpty {
                completeRoundFinish()
            }
            if wasKnown, mode == .host {
                refreshRoster()
            }
        } else if mode == .guest,
                  clientPeer == nil || clientPeer == peer {
            let shouldReportLoss = state == .connected
                || state == .connecting
                || isGameStarted
            clientPeer = nil
            resetGameplayState()
            if shouldReportLoss {
                state = .failed("Connection lost: \(message)")
            }
        }
    }

}
