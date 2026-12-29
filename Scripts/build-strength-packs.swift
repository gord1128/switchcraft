// Builds the packs whose presses run from the softest strike to the hardest ("sortedByStrength").
//
//   Scripts/fetch-sound-sources.sh build/sources
//   xcrun swiftc -O Scripts/build-strength-packs.swift -o build/build-strength-packs
//   build/build-strength-packs build/sources/freesound SoundPacks
//
// Each source is one continuous typing session, so its soft and hard presses are real. The clean
// strikes are ranked by loudness; every step from soft to hard then gets the closest strike, with a
// high-shelf nudge so the tone moves smoothly from step to step. A key's files share one level: the
// app applies the loudness.
//
// The space bar gets steps of its own. Its strikes give themselves away by a low ring that comes
// about once a word and hardly ever twice in a row.

import Accelerate
import AVFoundation

typealias Samples = [Double]

struct Source {
    let id: String, file: String, name: String, category: String, description: String, credits: String, color: String
    /// Loudness next to the other bundled packs, in dB.
    let level: Double
    /// Wanted 4–16 kHz share (dB of the whole strike) at the soft and hard ends, and how early it levels off.
    let softTone: Double, hardTone: Double, toneCurve: Double
    /// Where the space bar rings, and the share (dB of the whole strike) from which a strike is the space bar's.
    let spaceRing: Range<Double>, spaceShare: Double

    func tone(at strength: Double) -> Double { hardTone + (softTone - hardTone) * pow(1 - strength, toneCurve) }
}

let sources = [
    // Soft presses are mellow and gain their crisp top end quickly: the shape measured on a board
    // recorded at three deliberate strengths (joshwcomeau/button-sounds, hi75).
    Source(id: "rainy-75", file: "rainy-75.mp3", name: "Rainy 75", category: "Thocky",
           description: "A Rainy 75 with an aluminium case: deep, creamy thock that gets crisper the harder you type.",
           credits: "“Typing on a rainy 75” by Techrul, freesound.org/s/815614, CC0 1.0.", color: "#5B6B7A",
           level: 0, softTone: -21.3, hardTone: -12.3, toneCurve: 1.8, spaceRing: 360..<414, spaceShare: -15),
    // Topre keeps its rustle at every strength, so the tone follows the session's own, nearly flat trend.
    Source(id: "hhkb-topre", file: "hhkb.mp3", name: "HHKB Topre", category: "Electro-capacitive",
           description: "HHKB Professional Hybrid with 45 g Topre switches: quiet and rounded, with its rustle left in.",
           credits: "“Keyboard Typing 2 (HHKB, Topre)” by grcekh, freesound.org/s/546033, CC0 1.0.", color: "#D9D2C0",
           level: -8, softTone: -5.3, hardTone: -6.1, toneCurve: 1, spaceRing: 475..<627, spaceShare: -10),
]

let rate = 48_000.0
let steps = 48
/// The app picks among this many neighbouring steps, so they must all be different strikes.
let neighbours = 5
/// Playback speed of the space bar's strikes: slower, like a bigger key. The letters' hard steps draw
/// on the same strikes for their depth, so at its own pitch the space bar would sound like a hard
/// letter. At this one it stands as far from the letters as in the bundled packs that recorded both.
let spacePitch = 0.75

func decode(_ url: URL) throws -> Samples {
    let file = try AVAudioFile(forReading: url)
    let format = file.processingFormat
    guard format.sampleRate == rate,
          let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(file.length)),
          (try? file.read(into: buffer)) != nil, let data = buffer.floatChannelData else {
        throw CocoaError(.fileReadCorruptFile)
    }
    let channels = Int(format.channelCount)
    return (0..<Int(buffer.frameLength)).map { i in
        (0..<channels).reduce(0.0) { $0 + Double(data[$1][i]) } / Double(channels)
    }
}

/// RBJ cookbook filters.
struct Biquad {
    var b0, b1, b2, a1, a2: Double

    static func highPass(_ frequency: Double) -> Biquad {
        let w = 2 * Double.pi * frequency / rate, c = cos(w), alpha = sin(w) / 2.0.squareRoot(), a0 = 1 + alpha
        return Biquad(b0: (1 + c) / 2 / a0, b1: -(1 + c) / a0, b2: (1 + c) / 2 / a0, a1: -2 * c / a0, a2: (1 - alpha) / a0)
    }

    static func highShelf(_ frequency: Double, gain: Double) -> Biquad {
        let a = pow(10, gain / 40), w = 2 * Double.pi * frequency / rate, c = cos(w)
        let r = a.squareRoot() * sin(w) * 2.0.squareRoot(), a0 = (a + 1) - (a - 1) * c + r
        return Biquad(b0: a * ((a + 1) + (a - 1) * c + r) / a0, b1: -2 * a * ((a - 1) + (a + 1) * c) / a0,
                      b2: a * ((a + 1) + (a - 1) * c - r) / a0, a1: 2 * ((a - 1) - (a + 1) * c) / a0,
                      a2: ((a + 1) - (a - 1) * c - r) / a0)
    }

    func apply(_ x: Samples) -> Samples {
        var x1 = 0.0, x2 = 0.0, y1 = 0.0, y2 = 0.0
        return x.map { v in
            let y = b0 * v + b1 * x1 + b2 * x2 - a1 * y1 - a2 * y2
            (x2, x1, y2, y1) = (x1, v, y1, y)
            return y
        }
    }
}

let dft = try vDSP.DiscreteFourierTransform(count: 4096, direction: .forward, transformType: .complexComplex, ofType: Double.self)

let crispBand = 4_000.0..<16_000, midBand = 1_000.0..<4_000

/// Share of a band in the first 70 ms, in dB of the whole strike.
func share(_ band: Range<Double>, of x: Samples) -> Double {
    let n = min(x.count, 3360)
    var frame = Samples(repeating: 0, count: 4096)
    for i in 0..<n { frame[i] = x[i] * min(1, Double(i) / 24, Double(n - i) / 960) }
    let (re, im) = dft.transform(real: frame, imaginary: Samples(repeating: 0, count: 4096))
    func power(_ band: Range<Double>) -> Double {
        let bins = Int((band.lowerBound * 4096 / rate).rounded(.up))..<Int((band.upperBound * 4096 / rate).rounded(.up))
        return bins.reduce(1e-12) { $0 + re[$1] * re[$1] + im[$1] * im[$1] }
    }
    return 10 * log10(power(band) / power(80..<16_000))
}

/// RMS of the first 60 ms, in dBFS.
func loudness(_ x: Samples) -> Double { 10 * log10(x.prefix(2880).reduce(0) { $0 + $1 * $1 } / 2880 + 1e-12) }

func percentile(_ x: [Double], _ p: Double) -> Double { x.sorted()[min(x.count - 1, Int(p * Double(x.count)))] }

func usual(_ x: [Double]) -> ClosedRange<Double> { percentile(x, 0.05)...percentile(x, 0.95) }

/// Loudness in dB: 5 ms windows every 2 ms, with the lows removed.
func envelope(_ x: Samples) -> [Double] {
    let a = exp(-2 * Double.pi * 120 / rate)
    var state = 0.0, previous = 0.0
    let y = x.map { v -> Double in
        state = a * (state + v - previous)
        previous = v
        return state
    }
    return stride(from: 0, to: max(0, y.count - 240), by: 96).map { start in
        10 * log10(y[start..<start + 240].reduce(0) { $0 + $1 * $1 } / 240 + 1e-12)
    }
}

struct Strike {
    let samples: Samples, level: Double, crisp: Double, mid: Double

    init(_ samples: Samples) {
        self.samples = samples
        level = loudness(samples)
        crisp = share(crispBand, of: samples)
        mid = share(midBand, of: samples)
    }

    /// False when a faint first click comes well before the hit itself: the app would seem to lag.
    var hitsAtOnce: Bool { vDSP.maximumMagnitude(samples.prefix(240)) > vDSP.maximumMagnitude(samples) / 2 }

    func played(at speed: Double) -> Strike {
        Strike((0..<Int(Double(samples.count - 1) / speed)).map { i in
            let position = Double(i) * speed, j = Int(position), t = position - Double(j)
            return samples[j] * (1 - t) + samples[j + 1] * t
        })
    }
}

/// Cuts the presses that stand clear of their neighbours out of a typing session.
func strikes(in session: Samples) -> [Strike] {
    let env = envelope(session), clean = Biquad.highPass(90).apply(session)
    let floor = percentile(env, 0.05)
    var onsets: [(frame: Int, peak: Double)] = []
    for k in 8..<env.count - 12 where k - (onsets.last?.frame ?? -99) > 12 {
        let before = env[(k - 8)...(k - 2)].min() ?? 0
        if env[k] - before > 8 && env[k] > floor + 9 { onsets.append((k, env[k..<k + 10].max() ?? env[k])) }
    }
    return onsets.indices.compactMap { i in
        let (k, peak) = onsets[i]
        let since = i > 0 ? (k - onsets[i - 1].frame) * 2 : 999
        let until = i + 1 < onsets.count ? (onsets[i + 1].frame - k) * 2 : 999
        if since < 230 && peak < onsets[i - 1].peak - 4 { return nil } // the previous key coming back up
        guard until >= 76, env[k - 4] <= peak - 16 else { return nil } // cut short, or starts inside another sound
        var cut = Array(clean[k * 96..<min(clean.count, k * 96 + min(until - 6, 170) * 48)])
        // Start 1 ms before the strike: leading silence would be heard as lag.
        let top = cut.prefix(1440).map(abs).max() ?? 0
        guard top > 0, top < 0.995, let onset = cut.firstIndex(where: { abs($0) > top * 0.1 }) else { return nil }
        cut.removeFirst(max(0, onset - 48))
        for j in 0..<48 { cut[j] *= 0.5 - 0.5 * cos(Double.pi * Double(j) / 48) }
        let fade = cut.count * 2 / 5
        for j in 0..<fade { cut[cut.count - 1 - j] *= Double(j) / Double(fade) }
        return Strike(cut)
    }
}

/// One strike per step from soft to hard, the closest in loudness and tone, shelved onto the wanted tone.
func ladder(_ pool: [Strike], levels: ClosedRange<Double>, tone: (Double) -> Double) -> (steps: [Samples], nudges: [Double]) {
    var recent: [Int] = [], files: [Samples] = [], nudges: [Double] = []
    for step in 0..<steps {
        let strength = Double(step) / Double(steps - 1), wanted = tone(strength)
        let target = levels.lowerBound + (levels.upperBound - levels.lowerBound) * strength
        let distance = pool.map { abs($0.level - target) / 3 + abs($0.crisp - wanted) / 1.5 }
        guard let best = pool.indices.filter({ !recent.contains($0) }).min(by: { distance[$0] < distance[$1] }) else {
            fatalError("Too few clean strikes")
        }
        recent = recent.suffix(neighbours - 2) + [best]
        // Bisect the shelf gain that lands this strike on the wanted tone.
        var low = -20.0, high = 20.0
        for _ in 0..<14 {
            let middle = (low + high) / 2
            if share(crispBand, of: Biquad.highShelf(4_000, gain: middle).apply(pool[best].samples)) > wanted { high = middle } else { low = middle }
        }
        let shaped = Biquad.highShelf(4_000, gain: low).apply(pool[best].samples), unit = pow(10, -loudness(shaped) / 20)
        files.append(shaped.map { $0 * unit })
        nudges.append(low)
    }
    return (files, nudges)
}

func wav(_ x: Samples) -> Data {
    var data = Data()
    func put<T: FixedWidthInteger>(_ v: T) { withUnsafeBytes(of: v.littleEndian) { data.append(contentsOf: $0) } }
    data.append(contentsOf: Array("RIFF".utf8)); put(UInt32(36 + x.count * 2)); data.append(contentsOf: Array("WAVEfmt ".utf8))
    put(UInt32(16)); put(UInt16(1)); put(UInt16(1)); put(UInt32(rate)); put(UInt32(rate) * 2); put(UInt16(2)); put(UInt16(16))
    data.append(contentsOf: Array("data".utf8)); put(UInt32(x.count * 2))
    for v in x { put(Int16((max(-1, min(1, v)) * 32767).rounded())) }
    return data
}

guard CommandLine.arguments.count == 3 else {
    print("usage: build-strength-packs <freesound sources dir> <SoundPacks dir>")
    exit(64)
}
let input = URL(fileURLWithPath: CommandLine.arguments[1]), output = URL(fileURLWithPath: CommandLine.arguments[2])

for source in sources {
    let all = strikes(in: try decode(input.appendingPathComponent(source.file)))
    func median(_ strikes: [Strike], _ value: (Strike) -> Double) -> Double { percentile(strikes.map(value), 0.5) }

    let crisp = usual(all.map(\.crisp)), mid = usual(all.map(\.mid))
    let letters = all.filter { crisp.contains($0.crisp) && mid.contains($0.mid) && $0.hitsAtOnce }
    let letterLadder = ladder(letters, levels: usual(all.map(\.level)), tone: source.tone)

    // One key sounds alike every time: a strike far from the median tone is a bump or an upstroke.
    let ringing = all.filter { share(source.spaceRing, of: $0.samples) >= source.spaceShare }
    let ringingCrisp = median(ringing, \.crisp), ringingMid = median(ringing, \.mid)
    let space = ringing.filter { abs($0.crisp - ringingCrisp) <= 3 && abs($0.mid - ringingMid) <= 3 && $0.hitsAtOnce }
        .map { $0.played(at: spacePitch) }
    // It stays as much louder and duller than the letters as its strikes are.
    let lift = median(space, \.level) - median(letters, \.level), tint = median(space, \.crisp) - median(letters, \.crisp)
    let spaceLadder = ladder(space, levels: usual(space.map(\.level))) { source.tone(at: $0) + tint }
    let spaceSteps = spaceLadder.steps.map { step in step.map { $0 * pow(10, lift / 20) } }

    // As loud as the peaks allow; the manifest gain then matches the other packs (−21 dBFS RMS).
    let peak = (letterLadder.steps + spaceSteps).joined().map(abs).max() ?? 1
    let rms = min(-21, -1 - 20 * log10(peak)), scale = pow(10, rms / 20)
    let gain = pow(10, (-21 - rms + source.level) / 20)
    let url = output.appendingPathComponent(source.id + ".switchcraft")
    try? FileManager.default.removeItem(at: url)
    func write(_ steps: [Samples], as group: String) throws -> [String: [String]] {
        let folder = "sounds/\(group)/hard/"
        try FileManager.default.createDirectory(at: url.appendingPathComponent(folder), withIntermediateDirectories: true)
        return ["hard": try steps.enumerated().map { i, samples in
            let path = folder + String(format: "%02d.wav", i + 1)
            try wav(samples.map { $0 * scale }).write(to: url.appendingPathComponent(path))
            return path
        }]
    }
    let alpha = try write(letterLadder.steps, as: "alpha")
    let manifest: [String: Any] = [
        "formatVersion": 1, "id": source.id, "name": source.name, "category": source.category,
        "description": source.description, "credits": source.credits, "color": source.color,
        "gain": (gain * 1000).rounded() / 1000, "sortedByStrength": true,
        // Enter is listed because it would otherwise borrow the space bar's strikes.
        "samples": ["alpha": alpha, "enter": alpha, "space": try write(spaceSteps, as: "space")],
    ]
    try JSONSerialization.data(withJSONObject: manifest, options: [.prettyPrinted, .sortedKeys])
        .write(to: url.appendingPathComponent("manifest.json"))
    print(String(format: "%@: %d clean strikes, file level %.1f dBFS, gain %.3f", source.name, all.count, rms, gain))
    for (key, pool, nudges) in [("letters", letters, letterLadder.nudges), ("space bar", space, spaceLadder.nudges)] {
        print(String(format: "  %@: %d usable, tone nudge %.1f…%.1f dB", key, pool.count, nudges.min() ?? 0, nudges.max() ?? 0))
    }
    print(String(format: "  space bar next to the letters: %+.1f dB loudness, %+.1f dB crisp", lift, tint))
}
