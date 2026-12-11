import Foundation
import Testing
@testable import Skrbl

@MainActor
struct RoomWireCodecTests {
    @Test func fragmentedAndCoalescedPacketsDecodeInOrder() throws {
        let roomID = UUID()
        let first = try RoomWireCodec.packet(for: .join(
            roomID: roomID, playerID: UUID(), playerName: "Alex"
        ))
        let second = try RoomWireCodec.packet(for: .skipTurn(
            roomID: roomID, playerID: UUID()
        ))
        var buffer = Data(first.prefix(2))
        #expect(try RoomWireCodec.nextMessage(in: &buffer) == nil)
        buffer.append(first.dropFirst(2).prefix(3))
        #expect(try RoomWireCodec.nextMessage(in: &buffer) == nil)
        buffer.append(first.dropFirst(5))
        buffer.append(second)
        #expect(try RoomWireCodec.nextMessage(in: &buffer)?.kind == .join)
        #expect(try RoomWireCodec.nextMessage(in: &buffer)?.kind == .skipTurn)
        #expect(buffer.isEmpty)
    }

    @Test func malformedWireMessagesAreRejected() {
        var zeroLength = Data([0, 0, 0, 0])
        #expect(throws: RoomWireCodec.Failure.self) {
            try RoomWireCodec.nextMessage(in: &zeroLength)
        }
        var oversized = Data([0, 16, 0, 1])
        #expect(throws: RoomWireCodec.Failure.self) {
            try RoomWireCodec.nextMessage(in: &oversized)
        }
        var invalidJSON = Data([0, 0, 0, 1, 0x7B])
        #expect(throws: DecodingError.self) {
            try RoomWireCodec.nextMessage(in: &invalidJSON)
        }
    }

    @Test func invalidDrawingIsRejectedBeforeApplication() throws {
        let command = try JSONDecoder().decode(
            SketchCommand.self,
            from: Data(#"{"action":"beginStroke","point":{"x":2,"y":0.5},"color":"black"}"#.utf8)
        )
        var packet = try RoomWireCodec.packet(for: .drawing(
            roomID: UUID(), playerID: UUID(), command: command,
            sessionID: UUID(), strokeID: UUID(), sequence: 1
        ))
        #expect(throws: RoomWireCodec.Failure.self) {
            try RoomWireCodec.nextMessage(in: &packet)
        }
    }

    @Test func drawingSequenceAndRecoveryMessagesSurviveFragmentation() throws {
        let roomID = UUID()
        let sessionID = UUID()
        let strokeID = UUID()
        let point = SketchPoint(location: .init(x: 0.3, y: 0.4), in: .init(width: 1, height: 1))
        let messages = [
            RoomWireMessage.drawing(
                roomID: roomID, playerID: UUID(), command: .begin(at: point, color: .black),
                sessionID: sessionID, strokeID: strokeID, sequence: 1
            ),
            .drawingAck(roomID: roomID, sessionID: sessionID, sequence: 1),
            .drawingCheckpoint(roomID: roomID, sessionID: sessionID, sequence: 2),
            .drawingCheckpointRequest(roomID: roomID, sessionID: sessionID, sequence: 1),
            .drawingResyncRequest(roomID: roomID, sessionID: sessionID, sequence: 1)
        ]
        var buffer = Data()
        for message in messages {
            let packet = try RoomWireCodec.packet(for: message)
            for byte in packet {
                buffer.append(byte)
                if let decoded = try RoomWireCodec.nextMessage(in: &buffer) {
                    #expect(decoded.kind == message.kind)
                    #expect(decoded.drawingSessionID == sessionID)
                    #expect(decoded.drawingSequence == message.drawingSequence)
                }
            }
        }
        #expect(buffer.isEmpty)
    }

    @Test func compactPointsDecodeAlongsideLegacyPoints() throws {
        let point = SketchPoint(location: .init(x: 0.25, y: 0.75), in: .init(width: 1, height: 1))
        let encoded = try JSONEncoder().encode(point)
        #expect(encoded.first == UInt8(ascii: "["))
        let decoded = try JSONDecoder().decode(SketchPoint.self, from: encoded)
        #expect(abs(decoded.x - point.x) < 0.00002)
        #expect(abs(decoded.y - point.y) < 0.00002)

        let legacy = try JSONDecoder().decode(
            SketchPoint.self, from: Data(#"{"x":0.25,"y":0.75}"#.utf8)
        )
        #expect(legacy == point)
    }
}
