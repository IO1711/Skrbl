import SwiftUI
import DotLottie

struct ChalkMenuCard: View {
    let title: String
    let frameName: String
    var iconName: String?
    var decorationName: String?

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    private var designSize: CGSize {
        frameName == "frame_2"
            ? CGSize(width: 450, height: 330)
            : CGSize(width: 500, height: 350)
    }

    var body: some View {
        if dynamicTypeSize.isAccessibilitySize {
            accessibilityCard
        } else {
            let designWidth = designSize.width
            let maximumZoom: CGFloat = frameName == "frame_2" ? 1.25 : 1.45

            Image(decorative: frameName)
                .resizable()
                .aspectRatio(designSize, contentMode: .fit)
                .frame(maxWidth: designWidth)
                .visualEffect { image, geometry in
                    image.scaleEffect(
                        Self.zoom(
                            for: geometry.size.width,
                            designWidth: designWidth,
                            maximumZoom: maximumZoom
                        )
                    )
                }
                .overlay {
                    GeometryReader { geometry in
                        let scale = geometry.size.width / designSize.width
                            * zoom(for: geometry.size.width)

                        cardContent(scale: scale)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .offset(
                                x: iconName == nil ? 0 : (frameName == "frame_2" ? -50 : -20) * scale,
                                y: iconName == nil ? 0 : (frameName == "frame_2" ? -10 : 10) * scale
                            )
                    }
                }
                .overlay {
                    if let decorationName {
                        GeometryReader { geometry in
                            let scale = geometry.size.width / designSize.width
                                * zoom(for: geometry.size.width)

                            Group {
                                
                                if decorationName == "dog_chalk_NY_color" {
                                    AnimationLibrary.dogAnimation.view() as DotLottieView
                                } else {
                                    Image(decorative: decorationName)
                                        .resizable()
                                        
                                }
                            }
                            .scaledToFit()
                            .frame(
                                width: (decorationName == "dog_chalk_NY_color" ? 180 : 150) * scale,
                                height: (decorationName == "dog_chalk_NY_color" ? 180 : 150) * scale
                            )
                            .rotationEffect(.degrees(decorationName == "dog_chalk_NY_color" ? 3 : 0))
                            .position(
                                x: geometry.size.width / 2
                                + (decorationName == "dog_chalk_NY_color" ? 85 : -100) * scale,
                                y: geometry.size.height / 2
                                + (decorationName == "dog_chalk_NY_color" ? -120 : 176) * scale
                            )
                            
                            if decorationName != "dog_chalk_NY_color" {
                                
                                
                                Image(decorative: decorationName)
                                    .resizable()
                                    .scaledToFit()
                                    .frame(
                                        width: 150 * scale,
                                        height: 150 * scale
                                    )
                                    .rotationEffect(.degrees(decorationName == "dog_chalk_NY_color" ? 3 : 0))
                                    .position(
                                        x: geometry.size.width / 2
                                            + (0) * scale,
                                        y: geometry.size.height / 2
                                            + 176 * scale
                                    )
                                
                                
                                
                                Image(decorative: decorationName)
                                    .resizable()
                                    .scaledToFit()
                                    .frame(
                                        width: 150 * scale,
                                        height: 150 * scale
                                    )
                                    .rotationEffect(.degrees(decorationName == "dog_chalk_NY_color" ? 3 : 0))
                                    .position(
                                        x: geometry.size.width / 2
                                            + 100 * scale,
                                        y: geometry.size.height / 2
                                            + 176 * scale
                                    )
                            }
                        }
                        .allowsHitTesting(false)
                    }
                }
        }
    }

    private func zoom(for width: CGFloat) -> CGFloat {
        Self.zoom(
            for: width,
            designWidth: designSize.width,
            maximumZoom: frameName == "frame_2" ? 1.25 : 1.45
        )
    }

    nonisolated private static func zoom(
        for width: CGFloat,
        designWidth: CGFloat,
        maximumZoom: CGFloat
    ) -> CGFloat {
        guard width > 0 else { return 1 }
        return min(max(1, designWidth / width), maximumZoom)
    }

    @ViewBuilder
    private func cardContent(scale: CGFloat) -> some View {
        if let iconName {
            HStack(spacing: frameName == "frame_2" ? 20 * scale : 8 * scale) {
                Image(decorative: iconName)
                    .resizable()
                    .scaledToFit()
                    .frame(width: 88 * scale, height: 95 * scale)
                    .padding(.leading, frameName == "frame_2" ? 50 * scale : 0)

                Text(title)
                    .font(AppTheme.font(size: 30, relativeTo: .title2))
                    .fixedSize(horizontal: false, vertical: true)
            }
            .foregroundStyle(AppTheme.text)
        } else {
            Text(title)
                .font(AppTheme.font(size: 30, relativeTo: .title2))
                .foregroundStyle(AppTheme.text)
                .multilineTextAlignment(.center)
                .offset(y: frameName == "frame_2" ? -10 * scale : 10 * scale)
        }
    }

    private var accessibilityCard: some View {
        HStack(spacing: 16) {
            if let iconName {
                Image(decorative: iconName)
                    .resizable()
                    .scaledToFit()
                    .frame(width: 64, height: 64)
            }
            Text(title)
                .font(AppTheme.font(size: 30, relativeTo: .title2))
                .fixedSize(horizontal: false, vertical: true)
        }
        .foregroundStyle(AppTheme.text)
        .frame(maxWidth: .infinity, minHeight: 120)
        .padding(20)
        .overlay {
            RoundedRectangle(cornerRadius: 20)
                .stroke(AppTheme.text, lineWidth: 2)
        }
        .padding(.horizontal, 20)
    }
}
