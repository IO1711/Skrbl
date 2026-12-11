//
//  SnowFallView.swift
//  Skrbl
//
//  Created by Bilolbek Rayimov on 24/11/2026.
//

import SwiftUI

struct Snowflake: Identifiable {
    let id: UUID = UUID()
    let imageName: String
    let size: CGFloat
    let x: CGFloat
    let duration: Double
}


struct SnowFallView: View {
    
    let snowflakeImages = ["snowflake", "snowflake2", "snowflake3", "snowflake4"]
    
    @State var y: CGFloat
    
    @State var items: [Snowflake] = []
    
    init() {
        self.y = 10
    }
    
    var body: some View {
        GeometryReader { geo in
            ZStack {
                
                ForEach(items) { item in
                    SnowFlakeView(snowflake: item, screenHeight: geo.size.height)
                }
                
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .task {
                await spawnSnowflake(in: geo.size)
            }
        }
        .ignoresSafeArea()
    }
    
    func spawnSnowflake(in screen: CGSize) async {
        while !Task.isCancelled {
            
            let delay = Double.random(in: 0.2...1.0)
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            if Task.isCancelled { break }
            
            let size = CGFloat.random(in: 5...15)
            let x = CGFloat.random(in: (size/2)...(screen.width - size / 2))
            let duration = Double.random(in: 7...15)
            
            let snowflake = Snowflake(
                imageName: snowflakeImages.randomElement() ?? "snowflake",
                size: size,
                x: x,
                duration: duration)
            
            items.append(snowflake)
            
            Task {
                try? await Task.sleep(nanoseconds: UInt64((snowflake.duration + 0.1) * 1_000_000_000))
                items.removeAll { $0.id == snowflake.id }
            }
            
        }
    }
}

struct SnowFlakeView: View {
    
    let snowflake: Snowflake
    let screenHeight: CGFloat
    
    @State var y: CGFloat
    
    init(snowflake: Snowflake, screenHeight: CGFloat) {
        self.snowflake = snowflake
        self.screenHeight = screenHeight
        _y = State(initialValue: -snowflake.size / 2)
    }
    
    var body: some View {
        Image(snowflake.imageName)
            .resizable()
            .scaledToFit()
            .frame(width: snowflake.size, height: snowflake.size)
            .position(x: snowflake.x, y: y)
            .onAppear {
                withAnimation(.linear(duration: snowflake.duration)) {
                    y = screenHeight + snowflake.size / 2
                }
            }
    }
}

#Preview {
    SnowFallView()
}
