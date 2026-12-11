//
//  AnimationLibrary.swift
//  Skrbl
//
//  Created by Bilolbek Rayimov on 11/12/2026.
//

import DotLottie

struct AnimationLibrary {
    
    static let dogAnimation = DotLottieAnimation(
        fileName: "NYDogChanged",
        config: AnimationConfig(
            autoplay: true,
            loop: true,
            speed: 1.0
        )
    )
    
    static let cTreeAnim = DotLottieAnimation(
        fileName: "CTreeShine",
        config: AnimationConfig(
            autoplay: true,
            loop: true,
            speed: 1.0
        )
    )
}
