// swift-tools-version: 6.2
import PackageDescription

// Whispeep only needs FluidAudio's diarization stack (pyannote segmentation +
// WeSpeaker embeddings). Disabling the TTS/Nemo traits keeps the binary small
// and avoids compiling the text-to-speech backends we never call.
let package = Package(
    name: "FluidAudioCore",
    platforms: [
        .iOS(.v18),
        .macOS(.v14),
    ],
    products: [
        .library(name: "FluidAudioCore", targets: ["FluidAudioCore"])
    ],
    dependencies: [
        .package(
            url: "https://github.com/FluidInference/FluidAudio.git",
            from: "0.18.6",
            traits: [.trait(name: "Diarizer")]
        )
    ],
    targets: [
        .target(
            name: "FluidAudioCore",
            dependencies: [
                .product(name: "FluidAudio", package: "FluidAudio")
            ]
        )
    ]
)
