import Foundation
import CoreGraphics

struct WindySnowSimulation {
    private(set) var flakes: [WindySnowflake] = []
    private(set) var time: TimeInterval = 0

    private var size: CGSize = .zero
    private var previousDate: Date?
    private var accumulator: TimeInterval = 0
    private var spawnCountdown: TimeInterval = 0

    private let fixedStep: TimeInterval = 1.0 / 120
    private let padding: Double = 32

    private var targetCount: Int {
        min(90, max(12, Int(size.width * size.height / 15000)))
    }

    mutating func resize(to newSize: CGSize) {
        guard newSize.width.isFinite, newSize.height.isFinite,
              newSize.width > 0, newSize.height > 0,
              newSize != size else { return }

        let oldSize = size
        size = newSize
        resetClock()

        if oldSize.width > 0, oldSize.height > 0 {
            for index in flakes.indices {
                flakes[index].position.x *= size.width / oldSize.width
                flakes[index].position.y *= size.height / oldSize.height
            }
        }

        // Seed the whole scene so previews and Reduce Motion also show a complete snowfall.
        while flakes.count < targetCount {
            let position = CGPoint(
                x: Double.random(in: 0...size.width),
                y: Double.random(in: 0...size.height)
            )
            flakes.append(WindySnowflake(position: position, wind: wind(at: position)))
        }
        if flakes.count > targetCount {
            flakes.removeLast(flakes.count - targetCount)
        }
        spawnCountdown = nextSpawnDelay()
    }

    mutating func resetClock() {
        previousDate = nil
        accumulator = 0
    }

    mutating func advance(to date: Date) {
        guard size.width > 0, size.height > 0 else { return }
        guard let previousDate else {
            self.previousDate = date
            return
        }
        self.previousDate = date

        let elapsed = date.timeIntervalSince(previousDate)
        guard elapsed > 0 else { return }

        // Bound catch-up after a stalled frame; a resumed scene never jumps across the screen.
        accumulator += min(elapsed, 1.0 / 15)
        while accumulator >= fixedStep {
            step()
            accumulator -= fixedStep
        }
    }

    private mutating func step() {
        time += fixedStep
        for index in flakes.indices {
            let airVelocity = wind(at: flakes[index].position)
            flakes[index].advance(by: fixedStep, time: time, wind: airVelocity)
        }

        let paddedBounds = CGRect(origin: .zero, size: size).insetBy(dx: -padding, dy: -padding)
        flakes.removeAll { !paddedBounds.contains($0.position) }

        spawnCountdown -= fixedStep
        if spawnCountdown <= 0 {
            if flakes.count < targetCount * 2 {
                spawnFlake()
            }
            spawnCountdown += nextSpawnDelay()
        }
    }

    private func wind(at position: CGPoint) -> CGVector {
        let breeze = 12 + 14 * sin(time * 0.36) + 7 * sin(time * 0.91 + 1.7)
        let gust = 13 * pow(0.5 + 0.5 * sin(time * 0.53 + 2.4), 3)

        // Spatial waves give nearby flakes related air movement without identical paths.
        let eddyX = 6 * sin(position.y * 0.012 + time * 0.7)
            + 4 * sin(position.x * 0.01 - position.y * 0.006 - time * 0.43)
        let eddyY = 5 * sin(position.x * 0.012 + position.y * 0.007 + time * 0.8)
            + 3 * sin(position.y * 0.016 - time * 0.61)

        return CGVector(dx: breeze + gust + eddyX, dy: eddyY)
    }

    private mutating func spawnFlake() {
        let centerWind = wind(at: CGPoint(x: size.width / 2, y: size.height / 2))
        let topFlux = size.width * 70
        let sideFlux = size.height * abs(centerWind.dx)
        let position: CGPoint

        // Feed the windward edge too, so sustained drift does not leave an empty side.
        if Double.random(in: 0...(topFlux + sideFlux)) < sideFlux {
            position = CGPoint(
                x: centerWind.dx >= 0 ? -padding : size.width + padding,
                y: Double.random(in: 0...size.height)
            )
        } else {
            position = CGPoint(x: Double.random(in: 0...size.width), y: -padding)
        }

        flakes.append(WindySnowflake(position: position, wind: wind(at: position)))
    }

    private func nextSpawnDelay() -> TimeInterval {
        let centerWind = wind(at: CGPoint(x: size.width / 2, y: size.height / 2))
        let exitRate = 70 / size.height + abs(centerWind.dx) / size.width
        return Double.random(in: 0.7...1.3) / (Double(targetCount) * exitRate)
    }
}
