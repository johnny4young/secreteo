// swift-tools-version: 6.2
import Foundation
import PackageDescription
let candidate = ProcessInfo.processInfo.environment["BENCH_FLUID"] == "candidate"
let fluid: Package.Dependency = .package(
    url: "https://github.com/FluidInference/FluidAudio.git",
    exact: candidate ? "0.18.5" : "0.18.2",
    traits: []
)
let package = Package(name: "bench", platforms: [.macOS(.v26)],
  dependencies: [fluid, .package(url: "https://github.com/johnny4young/local-model-store.git", exact: "0.1.3")],
  targets: [
    .target(name: "SpeechCore"),
    .target(name: "LiveSpeech", dependencies: ["SpeechCore", .product(name: "FluidAudio", package: "FluidAudio"), .product(name: "LocalModelStore", package: "local-model-store")]),
    .executableTarget(name: "fluid-bench", dependencies: ["LiveSpeech", "SpeechCore", .product(name: "LocalModelStore", package: "local-model-store")]),
  ])
