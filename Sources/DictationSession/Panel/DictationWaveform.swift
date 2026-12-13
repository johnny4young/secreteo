import SwiftUI

/// When the voice light may redraw.
enum DictationWaveform {
    /// Stops redrawing at Stop: a slow window server blocks the main thread on every frame,
    /// which would hold back the stop tail and the delivery.
    @MainActor
    static func animates(for controller: DictationController) -> Bool {
        controller.microphoneIsOpen
    }
}

/// The waveform's pure geometry, kept off the main actor so it is testable anywhere.
enum DictationWaveformShape {
    struct Wave {
        let cycles: Double
        let speed: Double
        let scale: Double
    }

    static let waves = [
        Wave(cycles: 1.5, speed: 5.0, scale: 1.0),
        Wave(cycles: 2.2, speed: -3.6, scale: 0.7)
    ]

    /// Decibels to 0…1 (−60 dB → 0, 0 dB → 1), with a floor so silence still reads as a line.
    static func amplitude(for level: Float) -> Double {
        guard level > 0.0001 else { return 0.04 }
        let decibels = 20 * log10(Double(level))
        return max(0.04, min(1, (decibels + 60) / 60))
    }

    /// Vertical offset in −1…1; a sine envelope pins both ends to the center line.
    static func offset(at x: Double, time: Double, wave: Wave, amplitude: Double) -> Double {
        let envelope = sin(.pi * x)
        return envelope * amplitude * wave.scale * sin(2 * .pi * wave.cycles * x + time * wave.speed)
    }
}
