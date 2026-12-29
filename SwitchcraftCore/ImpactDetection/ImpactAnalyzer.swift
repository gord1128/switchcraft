import Foundation

/// Where to look for the chassis impulse relative to the key event timestamp.
/// The finger strike starts ~12 ms *before* macOS reports the key and the bottom-out lands ~8 ms
/// *after*. The strike alone tells soft from hard nearly as well as both (docs/SENSOR.md), so by
/// default nothing waits: every ms of `postMs` is added latency.
public struct CorrelationWindow: Codable, Equatable, Sendable {
    public var preMs: Double
    public var postMs: Double

    public init(preMs: Double = 20, postMs: Double = 0) {
        self.preMs = preMs
        self.postMs = postMs
    }

    public var pre: Double { max(preMs, 0) / 1000 }
    public var post: Double { max(postMs, 0) / 1000 }
}

public struct ImpactMeasurement: Equatable, Sendable {
    public enum Outcome: String, Sendable {
        /// A keystroke-shaped impulse was found in the window.
        case detected
        /// Nothing rose clearly above the noise floor (very soft press, or the sensor missed it).
        case belowNoise
        /// Far larger than any keystroke: desk bump, laptop moved or dropped.
        case rejectedTooLarge
        /// No sensor samples covered the window.
        case noData
    }

    public var outcome: Outcome
    /// Largest dynamic acceleration in the window (g); this is what becomes the velocity. The floor is
    /// not subtracted: typing raises it too, and the difference said little about the press itself.
    public var peak: Double
    /// Adaptive noise floor just before the window (g).
    public var floor: Double
    /// RMS of the dynamic signal across the window (short-window energy).
    public var energy: Double
    /// Peak time relative to the key event (s).
    public var peakOffset: Double
    public var peakTime: Double
    public var sampleCount: Int

    public var snr: Double { floor > 0 ? peak / floor : 0 }

    public static let empty = ImpactMeasurement(outcome: .noData, peak: 0, floor: 0, energy: 0,
                                                peakOffset: 0, peakTime: 0, sampleCount: 0)
}

/// Window analysis around one key event.
public struct ImpactAnalyzer: Sendable {
    public var window: CorrelationWindow
    /// Peak must exceed `floor × detectionSNR` to count as an impact.
    public var detectionSNR: Double
    /// Keystrokes on the measured MacBook peaked ≤ 0.06 g; desk bumps reached 0.9 g.
    public var maxPlausiblePeak: Double

    public init(window: CorrelationWindow = CorrelationWindow(), detectionSNR: Double = 4,
                maxPlausiblePeak: Double = 0.3) {
        self.window = window
        self.detectionSNR = detectionSNR
        self.maxPlausiblePeak = maxPlausiblePeak
    }

    /// `samples` must be the ring contents for `[keyTime - pre, keyTime + post]`, oldest first.
    public func measure(keyTime: Double, samples: [FilteredSample]) -> ImpactMeasurement {
        guard let first = samples.first else { return .empty }

        var peak = 0.0
        var peakTime = first.time
        var sumSquares = 0.0
        for s in samples {
            let d = Double(s.dynamic)
            sumSquares += d * d
            if d > peak {
                peak = d
                peakTime = s.time
            }
        }
        let floor = Double(first.floor)
        let energy = (sumSquares / Double(samples.count)).squareRoot()

        let outcome: ImpactMeasurement.Outcome
        if peak > maxPlausiblePeak {
            outcome = .rejectedTooLarge
        } else if peak < floor * detectionSNR {
            outcome = .belowNoise
        } else {
            outcome = .detected
        }

        return ImpactMeasurement(outcome: outcome, peak: peak, floor: floor, energy: energy,
                                 peakOffset: peakTime - keyTime, peakTime: peakTime, sampleCount: samples.count)
    }
}
