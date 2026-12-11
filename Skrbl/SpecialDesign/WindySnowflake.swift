import Foundation
import CoreGraphics

struct WindySnowflake {
    static let imageNames = ["snowflake", "snowflake2", "snowflake3", "snowflake4"]

    let imageIndex: Int
    let size: Double
    let opacity: Double
    let perspective: Double
    let settlingSpeed: Double
    let responseTime: Double
    let flutterPhase: Double
    let flutterFrequency: Double
    let flutterStrength: Double
    let initialAngle: Double
    let rotationSpeed: Double
    let rockingAmplitude: Double

    var position: CGPoint
    var velocity: CGVector

    init(position: CGPoint, wind: CGVector) {
        let perspective = Double.random(in: 0.65...1.25)
        let settlingSpeed = Double.random(in: 50...80) * perspective

        self.position = position
        self.perspective = perspective
        self.settlingSpeed = settlingSpeed
        imageIndex = Int.random(in: Self.imageNames.indices)
        size = Double.random(in: 10...15) * perspective
        opacity = min(0.95, 0.4 + perspective * 0.4)
        responseTime = Double.random(in: 0.2...0.8)
        flutterPhase = Double.random(in: 0...(2 * .pi))
        flutterFrequency = Double.random(in: 0.8...1.8)
        flutterStrength = Double.random(in: 3...10)
        initialAngle = Double.random(in: 0...(2 * .pi))
        rotationSpeed = Double.random(in: -0.3...0.3)
        rockingAmplitude = Double.random(in: 0.08...0.25)
        // Flakes enter the viewport already falling, rather than accelerating from rest.
        velocity = CGVector(dx: wind.dx * perspective, dy: settlingSpeed + wind.dy * perspective)
    }

    mutating func advance(by step: TimeInterval, time: TimeInterval, wind: CGVector) {
        let phase = time * flutterFrequency + flutterPhase
        let flutter = flutterStrength * (sin(phase) + 0.35 * sin(phase * 1.83 + flutterPhase))
        let targetX = wind.dx * perspective + flutter
        let targetY = max(8, settlingSpeed + wind.dy * perspective + flutter * 0.12)

        // Exponential drag approaches the air's velocity smoothly, even at varying frame rates.
        let response = 1 - exp(-step / responseTime)
        velocity.dx += (targetX - velocity.dx) * response
        velocity.dy += (targetY - velocity.dy) * response
        position.x += velocity.dx * step
        position.y += velocity.dy * step
    }

    func angle(at time: TimeInterval) -> Double {
        initialAngle + rotationSpeed * time
            + rockingAmplitude * sin(time * flutterFrequency + flutterPhase)
    }
}
