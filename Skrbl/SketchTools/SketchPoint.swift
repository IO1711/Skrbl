import CoreGraphics
import Foundation

struct SketchPoint: Codable, Equatable, Sendable {
    let x: Double
    let y: Double

    private enum CodingKeys: String, CodingKey {
        case x, y
    }

    init(from decoder: Decoder) throws {
        if var values = try? decoder.unkeyedContainer() {
            let encodedX = try values.decode(UInt16.self)
            let encodedY = try values.decode(UInt16.self)
            guard values.isAtEnd else {
                throw DecodingError.dataCorruptedError(
                    in: values, debugDescription: "A sketch point has two coordinates."
                )
            }
            x = Double(encodedX) / Double(UInt16.max)
            y = Double(encodedY) / Double(UInt16.max)
        } else {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            x = try values.decode(Double.self, forKey: .x)
            y = try values.decode(Double.self, forKey: .y)
        }
    }

    func encode(to encoder: Encoder) throws {
        guard isValid else {
            var values = encoder.container(keyedBy: CodingKeys.self)
            try values.encode(x, forKey: .x)
            try values.encode(y, forKey: .y)
            return
        }
        var values = encoder.unkeyedContainer()
        try values.encode(UInt16((x * Double(UInt16.max)).rounded()))
        try values.encode(UInt16((y * Double(UInt16.max)).rounded()))
    }

    init(location: CGPoint, in size: CGSize) {
        guard size.width > 0, size.height > 0 else {
            x = 0
            y = 0
            return
        }

        x = min(max(Double(location.x / size.width), 0), 1)
        y = min(max(Double(location.y / size.height), 0), 1)
    }

    func location(in size: CGSize) -> CGPoint {
        CGPoint(
            x: CGFloat(x) * size.width,
            y: CGFloat(y) * size.height
        )
    }

    var isValid: Bool {
        x.isFinite && y.isFinite && (0...1).contains(x) && (0...1).contains(y)
    }
}
