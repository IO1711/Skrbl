import SwiftUI

struct SnawFallWindyView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase

    @State private var simulation = WindySnowSimulation()

    private var isAnimating: Bool {
        scenePhase == .active && !reduceMotion
    }

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 60, paused: !isAnimating)) { timeline in
            Canvas { context, _ in
                drawSnow(in: context)
            }
            .onChange(of: timeline.date) { _, date in
                if isAnimating {
                    simulation.advance(to: date)
                }
            }
        }
        .onGeometryChange(for: CGSize.self) { geometry in
            geometry.size
        } action: { size in
            simulation.resize(to: size)
        }
        .onChange(of: isAnimating) {
            simulation.resetClock()
        }
        .onDisappear {
            simulation.resetClock()
        }
        .clipped()
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func drawSnow(in context: GraphicsContext) {
        let images = WindySnowflake.imageNames.map { context.resolve(Image(decorative: $0)) }

        for flake in simulation.flakes {
            let image = images[flake.imageIndex]
            let scale = flake.size / max(image.size.width, image.size.height, 1)
            var flakeContext = context
            flakeContext.opacity = flake.opacity
            flakeContext.translateBy(x: flake.position.x, y: flake.position.y)
            flakeContext.rotate(by: .radians(flake.angle(at: simulation.time)))
            flakeContext.draw(image, in: CGRect(
                x: -image.size.width * scale / 2,
                y: -image.size.height * scale / 2,
                width: image.size.width * scale,
                height: image.size.height * scale
            ))
        }
    }
}

#Preview {
    SnawFallWindyView()
        .mainBackground()
}
