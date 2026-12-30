//
//  AT3Encoder.swift
//  EBOOT Studio
//
//  Encodes sound as ATRAC3, the format of the menu's music (SND0.AT3).
//

#if !EBOOT_PORTABLE
import Accelerate
#endif
import Foundation

// The Mac has no ATRAC3 encoder, so this is one. ATRAC3 is defined by what
// its decoders do: every number a decoder relies on (the filter, the window,
// the bands, the code tables) is taken from FFmpeg's decoder, and the file
// around the sound copies what Sony's own tools write. The encoder is the
// simple kind. It uses neither of the format's two refinements, tonal
// components and gain control, which a decoder doesn't miss.

nonisolated enum AT3Error: LocalizedError {
    case noSound
    case unsupportedBitRate
    case tooLong

    var errorDescription: String? {
        switch self {
        case .noSound:
            return "There is no sound to convert."
        case .unsupportedBitRate:
            return "ATRAC3 sound for the PSP's menu comes at 105 or 132 kbit/s."
        case .tooLong:
            return "The sound is too long for an ATRAC3 file."
        }
    }
}

nonisolated enum AT3Encoder {
    static let sampleRate = 44_100
    static let bitRates = [105, 132]

    // A frame holds 1024 samples of each channel. In these two modes the
    // channels are coded apart, each in its own half of the frame.
    static let frameSamples = 1024
    static let cdAudioUnitSize = 192
    private static let unitSizes = [105: 152, 132: cdAudioUnitSize]

    // The whole SND0.AT3 for `samples`: 16-bit stereo at 44 100 Hz, left
    // before right. With `loops` the file asks to be played round and round.
    static func file(fromStereo44k samples: [Int16], kbps: Int = 132, loops: Bool = true,
                     progress: (Double) -> Void = { _ in },
                     isCancelled: () -> Bool = { false }) throws -> Data {
        guard let unitSize = unitSizes[kbps] else { throw AT3Error.unsupportedBitRate }
        let layout = try Layout(pairs: samples.count / 2, loops: loops)

        var sound = [UInt8]()
        sound.reserveCapacity(layout.frameCount * unitSize * 2)
        try encodeFrames(layout: layout, unitSize: unitSize, read: { range in
            Array(samples[(range.lowerBound * 2)..<(range.upperBound * 2)])
        }) { frame, bytes in
            if isCancelled() { throw CancellationError() }
            sound += bytes
            progress(Double(frame + 1) / Double(layout.frameCount))
        }
        return Data(container(sound: sound, unitSize: unitSize, layout: layout))
    }

    // MARK: Where the sound sits

    // What comes out of a decoder is late: by a frame, because each frame
    // only completes the one before it, and by 69 samples more that the
    // decoder's filter holds back. A file says where its sound begins among
    // the decoded samples, in a count that leaves those 69 out, and a PSP
    // refuses a file whose sound would end after its last frame does
    // (measured on hardware by the pspautotests project).
    struct Layout {
        // Samples of each channel.
        let sampleCount: Int
        let frameCount: Int
        // Where the sound begins, as the file states it.
        let firstSample: Int
        let loops: Bool
        // How many of the samples were given. The rest is silence.
        fileprivate let given: Int

        static let decoderDelay = 69
        // FFmpeg distrusts the length a file states once its frames come to
        // two bits or more for each sample, which the extra frames around a
        // very short sound make them. Anything shorter than this is drawn
        // out with silence.
        static let shortest = 8192

        init(pairs: Int, loops: Bool) throws {
            guard pairs > 0 else { throw AT3Error.noSound }
            // Every length in the file is a 32-bit number.
            guard pairs < 1 << 30 else { throw AT3Error.tooLong }
            given = pairs
            sampleCount = max(pairs, Layout.shortest)
            self.loops = loops

            let needed = frameSamples + Layout.decoderDelay + sampleCount
            frameCount = (needed + frameSamples - 1) / frameSamples
            // Sony's tool starts a sound that loops late enough for it to
            // end exactly with the last frame, and one that doesn't right
            // after the first.
            firstSample = loops
                ? frameCount * frameSamples - Layout.decoderDelay - sampleCount
                : frameSamples
        }
    }

    // Stream a track without buffering an entire CD's worth of samples.
    // Read consecutive ranges of stereo pairs, and pad both ends with
    // silence so the filter's overlap never wraps around the loop.
    static func encodeFrames(layout: Layout, unitSize: Int,
                             read: (Range<Int>) throws -> [Int16],
                             write: (_ frame: Int, _ bytes: [UInt8]) throws -> Void) throws {
        var analyses = [Analysis(), Analysis()]
        // The analysis below is 69 samples late itself, so it's fed that
        // much ahead: the decoder's own 69 are then all that's left. Before
        // the first frame comes one that isn't kept, which the first needs
        // for the half it shares with it.
        let ahead = Layout.decoderDelay - (layout.firstSample - frameSamples)
        for frame in -1..<layout.frameCount {
            let start = frame * frameSamples + ahead
            let begin = max(0, start)
            let end = min(start + frameSamples, layout.given)
            let samples = begin < end ? try read(begin..<end) : []
            guard samples.count == max(0, end - begin) * 2 else { throw AT3Error.noSound }
            var bytes = [UInt8]()
            for channel in 0..<2 {
                var block = [Float](repeating: 0, count: frameSamples)
                for index in 0..<(samples.count / 2) {
                    block[begin - start + index] = Float(samples[index * 2 + channel])
                }
                let spectrum = analyses[channel].spectrum(of: block)
                if frame >= 0 {
                    bytes += Plan(fitting: spectrum, into: unitSize * 8).soundUnit(size: unitSize)
                }
            }
            if frame >= 0 { try write(frame, bytes) }
        }
    }

    // MARK: From samples to a spectrum

    // A decoder builds its output from four bands a quarter as wide, each
    // made of overlapping blocks that come from 256 spectral lines. This is
    // that in reverse, one channel's worth, a frame at a time.
    struct Analysis {
        private var splits = [Split](repeating: Split(), count: 3)
        // Each band's samples from the frame before, for the overlap.
        private var previous = [[Float]](repeating: [Float](repeating: 0, count: 256), count: 4)

        mutating func spectrum(of block: [Float]) -> [Float] {
            let halves = splits[0].halves(of: block)
            let lower = splits[1].halves(of: halves.low)
            let upper = splits[2].halves(of: halves.high)
            // Halving folds the upper half over, which leaves its higher
            // part in front. The decoder puts it back the same way round.
            let bands = [lower.low, lower.high, upper.high, upper.low]

            var lines = [Float](repeating: 0, count: 1024)
            for band in 0..<4 {
                Analysis.transform(previous[band], bands[band], band: band, into: &lines)
                previous[band] = bands[band]
            }
            return lines
        }

        // A windowed MDCT of two successive blocks, written as the cosine
        // transform it folds into. The window is the one that the decoder's
        // undoes: together they add up to 2 wherever two frames overlap.
        private static func transform(_ previous: [Float], _ current: [Float], band: Int,
                                      into lines: inout [Float]) {
            let window = Tables.window
            var folded = [Float](repeating: 0, count: 256)
            for index in 0..<128 {
                folded[index] = -current[127 - index] * window[128 + index]
                    - current[128 + index] * window[127 - index]
                folded[128 + index] = previous[index] * window[index]
                    - previous[255 - index] * window[255 - index]
            }

            // Every line is the folded block times one row of cosines. As a
            // loop here this would be most of the encoder's work, and in a
            // build that isn't optimised a hundred times slower than this.
            var transformed = [Float](repeating: 0, count: 256)
            vDSP_mmul(Tables.cosines, 1, folded, 1, &transformed, 1, 256, 1, 256)

            let first = band * 256
            // The folding over also turns every other band's lines around.
            let isTurned = band % 2 == 1
            for line in 0..<256 {
                lines[first + (isTurned ? 255 - line : line)] = transformed[line]
            }
        }
    }

    // Halves a signal into its lower and upper half band, each at half the
    // rate: the mirror image of the filter a decoder joins two bands with.
    struct Split {
        // The filter reaches back over 46 samples of the block before.
        private var history = [Float](repeating: 0, count: 46)

        mutating func halves(of input: [Float]) -> (low: [Float], high: [Float]) {
            let count = input.count / 2
            var low = [Float](repeating: 0, count: count)
            var high = low
            let samples = history + input
            samples.withUnsafeBufferPointer { samples in
                Tables.halfBand.withUnsafeBufferPointer { taps in
                    for index in 0..<count {
                        let newest = 47 + index * 2
                        var even: Float = 0
                        var odd: Float = 0
                        for tap in stride(from: 0, to: 48, by: 2) {
                            even += samples[newest - tap] * taps[tap]
                            odd += samples[newest - tap - 1] * taps[tap + 1]
                        }
                        low[index] = even + odd
                        high[index] = even - odd
                    }
                }
            }
            history = Array(samples.suffix(46))
            return (low, high)
        }
    }

    // MARK: From a spectrum to bits

    // A sound unit codes the spectrum in 32 subbands. Each has a selector
    // from 0 to 7, which says how finely its lines are stored (0: not at
    // all), and a scale factor that the stored numbers are multiples of.
    struct Plan {
        private(set) var selectors = [Int](repeating: 0, count: 32)
        private(set) var scales = [Int](repeating: 0, count: 32)
        private(set) var mantissas = [Int](repeating: 0, count: 1024)
        // The lines are stored in a variable-length code or in a fixed
        // number of bits each, whichever a unit says it uses.
        private(set) var usesHuffman = true

        // How much a band's noise counts for less where the band is loud:
        // 0 weighs all noise alike, which gives the least noise overall but
        // drops the quiet upper bands entirely, and 1 gives every band the
        // same share of noise to signal. Halfway is the usual compromise.
        static let shaping = 0.5
        // A band of noise whose lines reach this far is about one step of
        // a 16-bit sample loud.
        private static let faintest: Float = 1 / 16

        // One way to store a subband, and what it costs.
        private struct Choice {
            var selector = 0
            var scale = 0
            var error: Float
            var huffmanBits = 0
            var fixedBits = 0

            func bits(huffman: Bool) -> Int {
                selector == 0 ? 0 : 6 + (huffman ? huffmanBits : fixedBits)
            }
        }

        // Silence.
        init() {}

        // The best that fits a unit of `budget` bits.
        init(fitting lines: [Float], into budget: Int, shaping: Double = Plan.shaping) {
            var choices = [[Choice]]()
            var weights = [Double]()
            for subband in 0..<32 {
                let range = Tables.edges[subband]..<Tables.edges[subband + 1]
                let all = Plan.choices(for: lines, in: range)
                // A subband's first choice is to leave it out, at the cost
                // of everything in it.
                let power = Double(all[0].error) / Double(range.count)
                weights.append(pow(max(power, 1), -shaping))
                choices.append(all)
            }

            let huffman = Plan.pick(from: choices, weights: weights, budget: budget, huffman: true)
            let fixed = Plan.pick(from: choices, weights: weights, budget: budget, huffman: false)
            usesHuffman = huffman.error <= fixed.error
            let picks = usesHuffman ? huffman.picks : fixed.picks
            for subband in 0..<32 {
                store(lines, subband: subband, selector: choices[subband][picks[subband]].selector,
                      scale: choices[subband][picks[subband]].scale)
            }
        }

        // Every subband as finely as the format goes, whatever that takes.
        // No unit a PSP plays has room for this: it's for telling the
        // analysis's own errors from those of storing coarsely.
        init(finest lines: [Float]) {
            usesHuffman = false
            for subband in 0..<32 {
                let range = Tables.edges[subband]..<Tables.edges[subband + 1]
                let finest = Plan.choices(for: lines, in: range).filter { $0.selector == 7 }
                guard let best = finest.min(by: { $0.error < $1.error }) else { continue }
                store(lines, subband: subband, selector: 7, scale: best.scale)
            }
        }

        // The spectrum a decoder gets out of this.
        var decoded: [Float] {
            var lines = [Float](repeating: 0, count: 1024)
            for subband in 0..<32 where selectors[subband] != 0 {
                let step = Tables.scaleFactors[scales[subband]] / Tables.steps[selectors[subband]]
                for line in Tables.edges[subband]..<Tables.edges[subband + 1] {
                    lines[line] = Float(mantissas[line]) * step
                }
            }
            return lines
        }

        private mutating func store(_ lines: [Float], subband: Int, selector: Int, scale: Int) {
            selectors[subband] = selector
            scales[subband] = scale
            guard selector != 0 else { return }
            let step = Tables.scaleFactors[scale] / Tables.steps[selector]
            let limit = Float(Tables.levels[selector])
            for line in Tables.edges[subband]..<Tables.edges[subband + 1] {
                mantissas[line] = Int(max(-limit, min(limit, (lines[line] / step).rounded())))
            }
        }

        // What a subband could be stored as: not at all, or with each
        // selector at the few scale factors that suit its largest line. A
        // factor below the largest line cuts that line short but stores the
        // others more finely, which is sometimes the better trade.
        private static func choices(for lines: [Float], in range: Range<Int>) -> [Choice] {
            var energy: Float = 0
            var peak: Float = 0
            for line in range {
                energy += lines[line] * lines[line]
                peak = max(peak, abs(lines[line]))
            }
            var choices = [Choice(error: energy)]
            // Lines this small are what rounding to 16 bits put there.
            guard peak >= Plan.faintest else { return choices }

            let factors = Tables.scaleFactors
            let top = factors.firstIndex { $0 >= peak } ?? factors.count - 1
            for selector in 1...7 {
                for scale in max(top - 2, 0)...top {
                    var choice = Choice(selector: selector, scale: scale, error: 0)
                    let measured = measure(lines, in: range, selector: selector, scale: scale)
                    choice.error = measured.error
                    choice.huffmanBits = measured.huffmanBits
                    // The coarsest selector stores its lines in pairs.
                    choice.fixedBits = selector == 1
                        ? range.count / 2 * Tables.fixedWidths[1]
                        : range.count * Tables.fixedWidths[selector]
                    choices.append(choice)
                }
            }
            return choices
        }

        // The error of storing `range` one way, and its size in the
        // variable-length code.
        private static func measure(_ lines: [Float], in range: Range<Int>, selector: Int,
                                    scale: Int) -> (error: Float, huffmanBits: Int) {
            let step = Tables.scaleFactors[scale] / Tables.steps[selector]
            let level = Tables.levels[selector]
            let limit = Float(level)
            let codes = Tables.codes[selector]
            var error: Float = 0
            var bits = 0
            var pair = 0
            for line in range {
                let mantissa = max(-limit, min(limit, (lines[line] / step).rounded()))
                let difference = lines[line] - mantissa * step
                error += difference * difference
                if selector == 1 {
                    // Two lines share a code word.
                    if (line - range.lowerBound) % 2 == 0 {
                        pair = (Int(mantissa) + 1) * 3
                    } else {
                        bits += codes[pair + Int(mantissa) + 1].length
                    }
                } else {
                    bits += codes[Int(mantissa) + level].length
                }
            }
            return (error, bits)
        }

        // Chooses for every subband the way to store it, for the least
        // weighted error that `budget` bits allow. Returns the index of
        // each subband's choice.
        private static func pick(from choices: [[Choice]], weights: [Double], budget: Int,
                                 huffman: Bool) -> (picks: [Int], error: Double) {
            // What each choice costs and leaves, in plain numbers.
            let bits = choices.map { $0.map { $0.bits(huffman: huffman) } }
            let errors = zip(choices, weights).map { all, weight in all.map { Double($0.error) * weight } }

            func size(_ picks: [Int]) -> Int {
                var size = headerBits(subbandCount: subbandCount(lastStored: picks.lastIndex { $0 != 0 }))
                for subband in 0..<32 { size += bits[subband][picks[subband]] }
                return size
            }

            // The best choices when a bit is worth `price` in error: each
            // subband's own, as the price is the same for all of them.
            func picks(at price: Double) -> [Int] {
                (0..<32).map { subband in
                    var best = 0
                    var bestCost = errors[subband][0]
                    for index in 1..<choices[subband].count {
                        let cost = errors[subband][index] + price * Double(bits[subband][index])
                        if cost < bestCost {
                            best = index
                            bestCost = cost
                        }
                    }
                    return best
                }
            }

            // Search for the lowest price at which everything fits. At a
            // high enough price nothing is stored, which always fits.
            var picked = picks(at: 0)
            if size(picked) > budget {
                let largest = errors.map { $0[0] }.max() ?? 0
                var low = -80.0
                var high = 80.0
                picked = [Int](repeating: 0, count: 32)
                for _ in 0..<32 {
                    let middle = (low + high) / 2
                    let trial = picks(at: largest * pow(2, middle))
                    if size(trial) <= budget {
                        picked = trial
                        high = middle
                    } else {
                        low = middle
                    }
                }
            }

            // That leaves some bits over, as choices come in whole steps.
            // Spend them where they still buy the most.
            var used = size(picked)
            while true {
                let last = picked.lastIndex { $0 != 0 }
                let header = headerBits(subbandCount: subbandCount(lastStored: last))
                var best: (subband: Int, index: Int, size: Int)?
                var bestRate = 0.0
                for subband in 0..<32 {
                    let current = picked[subband]
                    // Storing a subband past the last one lengthens the list.
                    let longer = headerBits(subbandCount: subbandCount(lastStored: max(last ?? 0, subband)))
                    for index in 1..<choices[subband].count where index != current {
                        let gain = errors[subband][current] - errors[subband][index]
                        guard gain > 0 else { continue }
                        let trialSize = used - bits[subband][current] + bits[subband][index] + longer - header
                        guard trialSize <= budget else { continue }
                        let cost = trialSize - used
                        let rate = cost <= 0 ? Double.infinity : gain / Double(cost)
                        if rate > bestRate {
                            best = (subband, index, trialSize)
                            bestRate = rate
                        }
                    }
                }
                guard let best else { break }
                picked[best.subband] = best.index
                used = best.size
            }

            var error = 0.0
            for subband in 0..<32 { error += errors[subband][picked[subband]] }
            return (picked, error)
        }

        // MARK: The unit itself

        // A unit lists its subbands up to the last one it stores. FFmpeg
        // works out from the number listed which of the four bands to
        // decode, and counts one short: a list that ends with the first
        // subband of a band leaves that band out. One more entry, of a
        // subband not stored, gets around it.
        private static func subbandCount(lastStored: Int?) -> Int {
            guard let lastStored else { return 1 }
            return Tables.edges[lastStored] % 256 == 0 ? lastStored + 2 : lastStored + 1
        }

        private var subbandCount: Int {
            Plan.subbandCount(lastStored: selectors.lastIndex { $0 != 0 })
        }

        // The bits a unit takes before any subband's own.
        private static func headerBits(subbandCount: Int) -> Int {
            6 + 2 + 4 * 3 + 5 + 5 + 1 + subbandCount * 3
        }

        func soundUnit(size: Int) -> [UInt8] {
            var bits = Bits(size: size)
            bits.put(0x28, width: 6)
            // All four bands, always, as the encoder the PSP scene uses
            // does. Each says how many times its volume changes: never.
            bits.put(3, width: 2)
            for _ in 0..<4 { bits.put(0, width: 3) }
            // No tonal components.
            bits.put(0, width: 5)

            let count = subbandCount
            bits.put(count - 1, width: 5)
            bits.put(usesHuffman ? 0 : 1, width: 1)
            for subband in 0..<count { bits.put(selectors[subband], width: 3) }
            for subband in 0..<count where selectors[subband] != 0 { bits.put(scales[subband], width: 6) }

            for subband in 0..<count where selectors[subband] != 0 {
                let selector = selectors[subband]
                let range = Tables.edges[subband]..<Tables.edges[subband + 1]
                let codes = Tables.codes[selector]
                let level = Tables.levels[selector]
                let width = Tables.fixedWidths[selector]
                if selector == 1 {
                    for line in stride(from: range.lowerBound, to: range.upperBound, by: 2) {
                        let (first, second) = (mantissas[line], mantissas[line + 1])
                        if usesHuffman {
                            bits.put(codes[(first + 1) * 3 + second + 1])
                        } else {
                            // Two bits each: 0, 1, and 3 for -1.
                            bits.put((first & 3) << 2 | second & 3, width: width)
                        }
                    }
                } else {
                    for line in range {
                        if usesHuffman {
                            bits.put(codes[mantissas[line] + level])
                        } else {
                            bits.put(mantissas[line] & (1 << width - 1), width: width)
                        }
                    }
                }
            }

            // The plan was made to fit. Should it ever not, silence is
            // better than a unit that runs into the next one.
            guard bits.fits else { return Plan().soundUnit(size: size) }
            return bits.bytes
        }
    }

    // Bits written from each byte's top down, as ATRAC3 has them.
    struct Bits {
        private(set) var bytes: [UInt8]
        private var count = 0

        init(size: Int) {
            bytes = [UInt8](repeating: 0, count: size)
        }

        var fits: Bool { count <= bytes.count * 8 }

        mutating func put(_ value: Int, width: Int) {
            for shift in stride(from: width - 1, through: 0, by: -1) {
                if value >> shift & 1 == 1, count / 8 < bytes.count {
                    bytes[count / 8] |= UInt8(0x80 >> (count % 8))
                }
                count += 1
            }
        }

        mutating func put(_ code: Tables.Code) {
            put(code.bits, width: code.length)
        }
    }

    // MARK: The file around the sound

    // A RIFF WAVE file with the chunks Sony's tools write, in their order.
    // `frameFactor` multiplies the size of a frame, which FFmpeg accepts
    // and nothing else is known to: it's 1 in any file meant to be played.
    static func container(sound: [UInt8], unitSize: Int, layout: Layout, frameFactor: Int = 1) -> [UInt8] {
        var bytes = [UInt8]()
        func put16(_ value: Int) {
            bytes += [UInt8(value & 0xFF), UInt8(value >> 8 & 0xFF)]
        }
        func put32(_ value: Int) {
            put16(value & 0xFFFF)
            put16(value >> 16 & 0xFFFF)
        }
        func putName(_ name: String) {
            bytes += Array(name.utf8)
        }

        let frameSize = unitSize * 2
        putName("RIFF")
        // The file's size from here on, filled in at the end.
        put32(0)
        putName("WAVE")

        putName("fmt ")
        put32(32)
        put16(0x0270)
        put16(2)
        put32(sampleRate)
        put32(frameSize * sampleRate / frameSamples)
        put16(frameSize)
        // Bits per sample, which ATRAC3 has none of.
        put16(0)
        // ATRAC3's own 14 bytes: a 1, the size of a frame once decoded (two
        // channels of 1024 16-bit samples), whether the channels are coded
        // jointly, twice, and the frame factor.
        put16(14)
        put16(1)
        put32(frameSamples * 2 * 2)
        put16(0)
        put16(0)
        put16(frameFactor)
        put16(0)

        putName("fact")
        put32(8)
        put32(layout.sampleCount)
        put32(layout.firstSample)

        if layout.loops {
            // A sampler's chunk, of which the PSP reads the one loop. These
            // are the values in the SND0.AT3 of retail games, down to the 24
            // where the size of what follows the loops belongs. The loop's
            // ends count from the same place as the sound's beginning.
            putName("smpl")
            put32(60)
            put32(0)
            put32(0)
            // A sample's duration in nanoseconds.
            put32((1_000_000_000 + sampleRate / 2) / sampleRate)
            // Middle C.
            put32(60)
            put32(0)
            put32(0)
            put32(0)
            // One loop.
            put32(1)
            put32(24)
            put32(0)
            put32(0)
            put32(layout.firstSample)
            put32(layout.firstSample + layout.sampleCount - 1)
            put32(0)
            put32(0)
        }

        putName("data")
        put32(sound.count)
        bytes += sound

        let size = bytes.count - 8
        for index in 0..<4 { bytes[4 + index] = UInt8(size >> (index * 8) & 0xFF) }
        return bytes
    }

    // MARK: What the format fixes

    enum Tables {
        // The first line of each subband, and the end of the last.
        static let edges = [
            0, 8, 16, 24, 32, 40, 48, 56, 64, 80, 96, 112, 128, 144, 160, 176, 192,
            224, 256, 288, 320, 352, 384, 416, 448, 480, 512, 576, 640, 704, 768, 896, 1024,
        ]

        // Per selector: the largest number it stores, what a full-size line
        // is divided by to get it, and the bits it takes when every line
        // gets the same (the coarsest selector's 4 are for a pair).
        static let levels = [0, 1, 2, 3, 4, 7, 15, 31]
        static let steps: [Float] = [0, 1.5, 2.5, 3.5, 4.5, 7.5, 15.5, 31.5]
        static let fixedWidths = [0, 4, 3, 3, 4, 4, 5, 6]

        // Scale factors a third of an octave apart, 1 at index 15.
        static let scaleFactors: [Float] = (0..<64).map { Float(pow(2, Double($0 - 15) / 3)) }

        // The rising half of the window that goes over two blocks.
        static let window: [Float] = (0..<256).map {
            Float(sin(((Double($0) + 0.5) / 256 - 0.5) * .pi) + 1)
        }

        // The band-halving filter's 48 taps, the same from either end.
        static let halfBand: [Float] = {
            let half: [Float] = [
                -0.00001461907, -0.00009205479, -0.000056157569, 0.00030117269,
                0.0002422519, -0.00085293897, -0.0005205574, 0.0020340169,
                0.00078333891, -0.0042153862, -0.00075614988, 0.0078402944,
                -0.000061169922, -0.01344162, 0.0024626821, 0.021736089,
                -0.007801671, -0.034090221, 0.01880949, 0.054326009,
                -0.043596379, -0.099384367, 0.13207909, 0.46424159,
            ]
            return half + half.reversed()
        }()

        // The cosines of the transform, line by line, with its scale: the
        // decoder's transform of 256 lines is 128 times too large and the
        // two windows make it 2 more. And its sign: FFmpeg plays ATRAC3
        // upside down from Sony's decoders (as the vgmstream project found
        // against Sony's tools), and this is right way up for Sony's.
        static let cosines: [Float] = {
            var cosines = [Float](repeating: 0, count: 256 * 256)
            for line in 0..<256 {
                for index in 0..<256 {
                    let angle = Double.pi / 256 * (Double(index) + 0.5) * (Double(line) + 0.5)
                    cosines[line * 256 + index] = Float(polarity * cos(angle) / 256)
                }
            }
            return cosines
        }()
        static let polarity = 1.0

        struct Code {
            var bits = 0
            var length = 0
        }

        // The variable-length codes of each selector. They are given as
        // lengths, in the order that fixes the code words: each takes the
        // next free word of its length. A length stands for a size and its
        // negative, in that order, except the coarsest selector's, which
        // stand for pairs of lines.
        private static let lengths: [[(size: Int, length: Int)]] = [
            [],
            [(0, 1), (1, 3), (2, 3), (3, 4), (4, 4), (5, 5), (6, 5), (7, 5), (8, 5)],
            [(0, 1), (1, 3), (2, 3)],
            [(0, 1), (1, 3), (2, 4), (3, 4)],
            [(0, 1), (1, 3), (2, 4), (3, 5), (4, 5)],
            [(0, 2), (1, 3), (2, 4), (3, 4), (7, 4), (4, 5), (5, 6), (6, 6)],
            [(0, 3), (1, 4), (2, 4), (3, 4), (15, 4), (4, 5), (5, 5), (6, 5), (7, 6), (8, 6), (9, 6), (10, 6),
             (11, 7), (12, 7), (13, 7), (14, 7)],
            [(0, 3), (31, 4), (1, 5), (2, 5), (3, 5), (4, 5), (5, 5), (6, 6), (7, 6), (8, 6), (9, 6), (10, 6),
             (11, 6), (12, 6), (13, 6), (14, 7), (15, 7), (16, 7), (17, 7), (18, 7), (19, 7), (20, 7), (21, 8),
             (22, 8), (23, 8), (24, 8), (25, 8), (26, 8), (27, 8), (28, 8), (29, 8), (30, 8)],
        ]
        // The pairs of the coarsest selector, in the order of its codes.
        private static let pairs = [(0, 0), (0, 1), (0, -1), (1, 0), (-1, 0), (1, 1), (1, -1), (-1, 1), (-1, -1)]

        // Per selector, the code of a number, found at the number plus the
        // selector's largest. The coarsest selector's are found at three
        // times the first line of a pair plus the second, each plus one.
        static let codes: [[Code]] = (0..<8).map { selector in
            var codes = [Code](repeating: Code(), count: selector == 1 ? 9 : levels[selector] * 2 + 1)
            // The next free code word, as a fraction of 2 to the 16th.
            var next = 0
            func assign(_ index: Int, _ length: Int) {
                codes[index] = Code(bits: next >> (16 - length), length: length)
                next += 1 << (16 - length)
            }
            for (size, length) in lengths[selector] {
                if selector == 1 {
                    assign((pairs[size].0 + 1) * 3 + pairs[size].1 + 1, length)
                } else {
                    assign(levels[selector] + size, length)
                    if size != 0 { assign(levels[selector] - size, length) }
                }
            }
            return codes
        }
    }
}
