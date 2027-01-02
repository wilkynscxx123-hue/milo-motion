import AVFoundation
import CoreImage
import Vision

/// Finds out how a clip moves from frame to frame: all of it for the stabilizer, one spot or a face for the trackers. Everything happens on the phone.
enum Follow {
    /// Where something is at a moment of the file. Places are in picture widths from the top left, turns in radians clockwise, size is 1 at first.
    struct Step: Codable, Equatable { var time = 0.0, x = 0.0, y = 0.0, turn = 0.0, size = 1.0 }
    struct Found { var steps: [Step]; var aspect: Double; var lost = false }

    enum Problem: LocalizedError {
        case empty, flat, noFace
        var errorDescription: String? {
            switch self {
            case .empty: "This part of the clip has no picture to follow."
            case .flat: "There is nothing to hold on to there. Put the box on something with edges, like an eye or a logo."
            case .noFace: "No face was found in this clip."
            }
        }
    }

    // MARK: Matching two pictures

    /// A small gray picture. Rows run from the top.
    struct Gray {
        var w: Int, h: Int, v: [Float]
        var half: Gray {
            let n = w / 2, m = h / 2
            var out = [Float](repeating: 0, count: max(n * m, 0))
            for y in 0..<m { for x in 0..<n { let i = y * 2 * w + x * 2; out[y * n + x] = (v[i] + v[i + 1] + v[i + w] + v[i + w + 1]) / 4 } }
            return Gray(w: n, h: m, v: out)
        }
        func levels(_ n: Int) -> [Gray] { (1..<max(n, 1)).reduce([self]) { all, _ in all + [all.last!.half] } }
    }

    /// Where a point goes, measured from the middle of the searched box: x' = (1 + a) x - b y + tx and y' = b x + (1 + a) y + ty.
    struct Move: Equatable {
        var a = 0.0, b = 0.0, x = 0.0, y = 0.0
        var turn: Double { atan2(b, 1 + a) }
        var size: Double { hypot(1 + a, b) }
    }

    /// Slides one picture over the other, smallest copies first, until the box fits best. `off` is what stays different: 0 is the same, 1 is nothing alike.
    static func match(_ from: [Gray], _ to: [Gray], _ box: CGRect, start: Move = Move(), search: Int = 0) -> (move: Move, off: Double)? {
        var m = start, off: Double?
        for level in from.indices.reversed() {
            let k = Double(1 << level), f = from[level], t = to[level], cx = box.midX / k, cy = box.midY / k
            let x0 = max(Int(box.minX / k), 0), x1 = min(Int((box.maxX / k).rounded(.up)), f.w), y0 = max(Int(box.minY / k), 0), y1 = min(Int((box.maxY / k).rounded(.up)), f.h)
            guard x1 - x0 >= 6, y1 - y0 >= 6, t.w > 2, t.h > 2 else { continue }
            let skip = max(Int((Double((x1 - x0) * (y1 - y0)) / 7000).squareRoot()), 1), opening = off == nil
            f.v.withUnsafeBufferPointer { f0 in
                t.v.withUnsafeBufferPointer { t0 in
                    /// The picture there, and how it rises to the right and downwards.
                    func look(_ x: Double, _ y: Double) -> (v: Double, x: Double, y: Double)? {
                        let u = x - 0.5, w = y - 0.5
                        guard u > -1, w > -1, u < Double(t.w), w < Double(t.h) else { return nil }
                        let p = min(max(u, 0), Double(t.w) - 1.001), q = min(max(w, 0), Double(t.h) - 1.001), i = Int(p), j = Int(q), n = j * t.w + i, a = p - Double(i), b = q - Double(j)
                        let c00 = Double(t0[n]), c10 = Double(t0[n + 1]), c01 = Double(t0[n + t.w]), c11 = Double(t0[n + t.w + 1]), top = c00 + (c10 - c00) * a, low = c01 + (c11 - c01) * a
                        return (top + (low - top) * b, (c10 - c00) * (1 - b) + (c11 - c01) * b, low - top)
                    }
                    if opening, search > 0 {   // a fast move may have left the reach of the steps below
                        var best = Double.infinity, at = (0, 0)
                        for dy in -search...search { for dx in -search...search {
                            var sum = 0.0, n = 0.0
                            for y in y0..<y1 { for x in x0..<x1 {
                                let px = Double(x) + 0.5 - cx, py = Double(y) + 0.5 - cy
                                guard let s = look(cx + (1 + m.a) * px - m.b * py + m.x / k + Double(dx), cy + m.b * px + (1 + m.a) * py + m.y / k + Double(dy)) else { continue }
                                let r = s.v - Double(f0[y * f.w + x]); sum += r * r; n += 1
                            } }
                            if n > Double((x1 - x0) * (y1 - y0)) * 0.5, sum / n < best { best = sum / n; at = (dx, dy) }
                        } }
                        m.x += Double(at.0) * k; m.y += Double(at.1) * k
                    }
                    var lift = 0.0
                    for _ in 0..<(level == 0 ? 6 : 10) {
                        var h = [Double](repeating: 0, count: 16), g = [Double](repeating: 0, count: 4), sum = 0.0, all = 0.0, n = 0.0, mean = 0.0, square = 0.0, total = 0.0
                        var y = y0
                        while y < y1 {
                            var x = x0
                            while x < x1 {
                                total += 1
                                let px = Double(x) + 0.5 - cx, py = Double(y) + 0.5 - cy, base = Double(f0[y * f.w + x])
                                if let s = look(cx + (1 + m.a) * px - m.b * py + m.x / k, cy + m.b * px + (1 + m.a) * py + m.y / k) {
                                    let raw = s.v - base, r = raw - lift, w = 1 / (1 + r * r * 120)   // what moves by itself counts for little
                                    sum += raw; all += r * r; n += 1; mean += base; square += base * base
                                    let j = (s.x * px + s.y * py, s.y * px - s.x * py, s.x, s.y)
                                    h[0] += w * j.0 * j.0; h[1] += w * j.0 * j.1; h[2] += w * j.0 * j.2; h[3] += w * j.0 * j.3
                                    h[5] += w * j.1 * j.1; h[6] += w * j.1 * j.2; h[7] += w * j.1 * j.3
                                    h[10] += w * j.2 * j.2; h[11] += w * j.2 * j.3; h[15] += w * j.3 * j.3
                                    g[0] -= w * r * j.0; g[1] -= w * r * j.1; g[2] -= w * r * j.2; g[3] -= w * r * j.3
                                }
                                x += skip
                            }
                            y += skip
                        }
                        guard n > total * 0.4, n > 20 else { off = 1; break }
                        let spread = max(square / n - (mean / n) * (mean / n), 1e-6)
                        off = (all / n / spread).squareRoot(); lift = sum / n   // a change of light is not a change of place
                        for (i, j) in [(1, 4), (2, 8), (3, 12), (6, 9), (7, 13), (11, 14)] { h[j] = h[i] }
                        let free = opening && level > 0 ? [2, 3] : [0, 1, 2, 3]   // the smallest copies only tell a shift
                        guard let d = solve(h, g, free) else { break }
                        m.a += d[0]; m.b += d[1]; m.x += d[2] * k; m.y += d[3] * k
                        if abs(d[2]) + abs(d[3]) < 0.01, abs(d[0]) + abs(d[1]) < 0.0002 { break }
                    }
                }
            }
        }
        guard let off, m.x.isFinite, m.y.isFinite, m.a.isFinite, m.b.isFinite else { return nil }
        return (m, off)
    }

    private static func solve(_ h: [Double], _ g: [Double], _ free: [Int]) -> [Double]? {
        let n = free.count
        var a: [[Double]] = free.map { (i: Int) -> [Double] in free.map { (j: Int) -> Double in j == i ? h[i * 4 + j] * 1.0005 : h[i * 4 + j] } + [g[i]] }
        for c in 0..<n {
            guard let p = (c..<n).max(by: { abs(a[$0][c]) < abs(a[$1][c]) }), abs(a[p][c]) > 1e-9 else { return nil }
            a.swapAt(c, p)
            for r in 0..<n where r != c { let q = a[r][c] / a[c][c]; for j in c...n { a[r][j] -= q * a[c][j] } }
        }
        var out = [0.0, 0, 0, 0]
        for (i, f) in free.enumerated() { out[f] = a[i][n] / a[i][i] }
        return out
    }

    // MARK: Reading clips

    static func gray(_ image: CIImage, _ w: Int, _ context: CIContext) -> Gray {
        let e = image.extent, s = Double(w) / e.width, h = max(Int((e.height * s).rounded()), 2)
        var bytes = [UInt8](repeating: 0, count: w * h)
        let small = image.transformed(by: CGAffineTransform(scaleX: s, y: Double(h) / e.height).translatedBy(x: -e.minX, y: -e.minY), highQualityDownsample: true)
        context.render(small, toBitmap: &bytes, rowBytes: w, bounds: CGRect(x: 0, y: 0, width: w, height: h), format: .L8, colorSpace: CGColorSpace(name: CGColorSpace.genericGrayGamma2_2))
        return Gray(w: w, h: h, v: bytes.map { Float($0) / 255 })
    }

    /// Hands over the frames between two moments of a file, upright, until told to stop.
    private static func frames(_ name: String, _ turns: Int, _ range: ClosedRange<Double>, _ each: (Double, CIImage) throws -> Bool) async throws {
        let asset = AVURLAsset(url: Files.media(name))
        guard let track = try await asset.loadTracks(withMediaType: .video).first else { throw Problem.empty }
        let reader = try AVAssetReader(asset: asset), output = AVAssetReaderTrackOutput(track: track, outputSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
        output.alwaysCopiesSampleData = false
        reader.add(output)
        reader.timeRange = CMTimeRange(start: cm(max(range.lowerBound, 0)), end: cm(range.upperBound))
        guard reader.startReading() else { throw reader.error ?? CocoaError(.fileReadCorruptFile) }
        defer { reader.cancelReading() }
        while true {
            try Task.checkCancellation()
            let more: Bool = try autoreleasepool {
                guard let sample = output.copyNextSampleBuffer() else { return false }
                guard let buffer = CMSampleBufferGetImageBuffer(sample) else { return true }
                return try each(CMSampleBufferGetPresentationTimeStamp(sample).seconds, CIImage(cvPixelBuffer: buffer).upright(turns))
            }
            if !more { break }
        }
        if reader.status == .failed { throw reader.error ?? CocoaError(.fileReadCorruptFile) }
    }

    /// How the whole picture wanders, step by step added up. Size is kept as a logarithm here, so it adds up as well.
    static func wander(_ name: String, turns: Int, _ range: ClosedRange<Double>, _ progress: @escaping (Double) -> Void) async throws -> [Step] {
        var out: [Step] = [], last: [Gray]?
        let context = CIContext(options: [.cacheIntermediates: false]), long = max(range.upperBound - range.lowerBound, 0.01)
        try await frames(name, turns, range) { time, image in
            let now = gray(image, 256, context).levels(4)
            var s = out.last ?? Step(size: 0)
            s.time = time
            if let last {
                let whole = CGRect(x: 8, y: 8, width: now[0].w - 16, height: now[0].h - 16)
                // A cut to another scene is not a shake.
                if let found = match(last, now, whole, search: 2), found.off < 0.7 { s.x += found.move.x / 256; s.y += found.move.y / 256; s.turn += found.move.turn; s.size += log(max(found.move.size, 0.01)) }
            }
            out.append(s); last = now
            progress((time - range.lowerBound) / long)
            return true
        }
        if out.isEmpty { throw Problem.empty }
        return out
    }

    /// Follows one spot from the start of the range. `at` is its place in the picture from 0 to 1, `side` how wide the box is.
    static func object(_ name: String, turns: Int, _ range: ClosedRange<Double>, at: CGPoint, side: Double, _ progress: @escaping (Double) -> Void) async throws -> Found {
        let w = 512, context = CIContext(options: [.cacheIntermediates: false]), long = max(range.upperBound - range.lowerBound, 0.01)
        struct Pose { var x = 0.0, y = 0.0, turn = 0.0, size = 1.0 }
        var out: [Step] = [], aspect = 1.0, like: [Gray] = [], before: [Gray] = [], box = CGRect.zero, anchor = Pose(), now = Pose(), pace = (0.0, 0.0), missing = 0, levels = 3
        func square(_ p: Pose) -> CGRect { let s = max(side * Double(w), 16) * p.size; return CGRect(x: p.x - s / 2, y: p.y - s / 2, width: s, height: s) }
        try await frames(name, turns, range) { time, image in
            let flat = gray(image, w, context)
            defer { progress((time - range.lowerBound) / long) }
            if out.isEmpty {
                aspect = Double(image.extent.width / image.extent.height)
                now = Pose(x: at.x * Double(w), y: at.y * Double(flat.h)); anchor = now; box = square(now)
                levels = min(max(Int(log2(Double(box.width) / 9)) + 1, 1), 4)
                like = flat.levels(levels); before = like
                var sum = 0.0, all = 0.0, n = 0.0
                for y in max(Int(box.minY), 0)..<max(min(Int(box.maxY), flat.h), 1) { for x in max(Int(box.minX), 0)..<max(min(Int(box.maxX), w), 1) { let v = Double(flat.v[min(y, flat.h - 1) * w + min(x, w - 1)]); sum += v; all += v * v; n += 1 } }
                if n < 30 || all / n - (sum / n) * (sum / n) < 0.0002 { throw Problem.flat }
            } else {
                let next = flat.levels(levels)
                func start(from p: Pose) -> Move {
                    let s = now.size / p.size, a = now.turn - p.turn
                    return Move(a: s * cos(a) - 1, b: s * sin(a), x: now.x - p.x + pace.0, y: now.y - p.y + pace.1)
                }
                func take(_ m: Move, from p: Pose) -> Pose { Pose(x: p.x + m.x, y: p.y + m.y, turn: p.turn + m.turn, size: p.size * m.size) }
                func fits(_ p: Pose) -> Bool { (0.75...1.34).contains(p.size / now.size) && hypot(p.x - now.x, p.y - now.y) < Double(w) * 0.25 }
                var got: (Pose, Double)?
                // The first look of it keeps the place exact. When that no longer fits, the frame before takes over.
                for (picture, pose, search) in [(like, anchor, 0), (like, anchor, 5), (before, now, 5)] where got == nil {
                    if let f = match(picture, next, square(pose), start: start(from: pose), search: search), f.off < 0.6 { let p = take(f.move, from: pose); if fits(p) { got = (p, f.off) } }
                }
                if let (p, off) = got {
                    pace = missing == 0 ? (p.x - now.x, p.y - now.y) : (0, 0)
                    now = p; missing = 0; before = next
                    if off > 0.35 || p.size / anchor.size > 1.4 || p.size / anchor.size < 0.7 { like = next; anchor = p }
                } else {
                    missing += 1; pace = (0, 0)
                    if missing > 15 { return false }   // gone
                    return true
                }
            }
            out.append(Step(time: time, x: now.x / Double(w), y: now.y / Double(w), turn: now.turn, size: now.size))
            return true
        }
        if out.isEmpty { throw Problem.empty }
        return Found(steps: out, aspect: aspect, lost: missing > 0)
    }

    /// Follows the largest face, then the one nearest to where it was.
    static func face(_ name: String, turns: Int, _ range: ClosedRange<Double>, _ progress: @escaping (Double) -> Void) async throws -> Found {
        var out: [Step] = [], aspect = 1.0, last: CGRect?, first = 1.0, due = -1.0
        let long = max(range.upperBound - range.lowerBound, 0.01)
        try await frames(name, turns, range) { time, image in
            guard time >= due else { return true }
            due = time + 0.06   // a face does not need every frame
            defer { progress((time - range.lowerBound) / long) }
            aspect = Double(image.extent.width / image.extent.height)
            let ask = VNDetectFaceRectanglesRequest()
            try VNImageRequestHandler(ciImage: image, options: [:]).perform([ask])
            let all = (ask.results ?? []).map(\.boundingBox)
            let hit = last.map { l in all.min { hypot($0.midX - l.midX, $0.midY - l.midY) < hypot($1.midX - l.midX, $1.midY - l.midY) } } ?? all.max { $0.width < $1.width }
            guard let hit else { return true }
            if last == nil { first = max(hit.width, 0.001) }
            last = hit
            out.append(Step(time: time, x: hit.midX, y: (1 - hit.midY) / aspect, size: hit.width / first))
            return true
        }
        if out.isEmpty { throw Problem.noFace }
        return Found(steps: out, aspect: aspect)
    }

    // MARK: What to make of it

    /// The path without its shakes at one moment: a straight line laid through what is near, so the ends of a clip do not sag.
    static func smooth(_ path: [Step], _ time: Double, over: Double) -> Step {
        guard let first = path.first else { return Step() }
        let wide = max(over / 2, 0.001), reach = wide * 3
        var low = 0, high = path.count
        while low < high { let m = (low + high) / 2; if path[m].time < time - reach { low = m + 1 } else { high = m } }
        var s0 = 0.0, s1 = 0.0, s2 = 0.0, a = [0.0, 0, 0, 0], b = a, i = low
        while i < path.count, path[i].time <= time + reach {
            let p = path[i], u = p.time - time, w = exp(-u * u / (2 * wide * wide))
            s0 += w; s1 += w * u; s2 += w * u * u
            for (n, v) in [p.x, p.y, p.turn, p.size].enumerated() { a[n] += w * v; b[n] += w * u * v }
            i += 1
        }
        guard s0 > 1e-9 else { return time < first.time ? first : path[path.count - 1] }
        let d = s0 * s2 - s1 * s1, r = (0..<4).map { abs(d) < 1e-9 ? a[$0] / s0 : (s2 * a[$0] - s1 * b[$0]) / d }
        return Step(time: time, x: r[0], y: r[1], turn: r[2], size: r[3])
    }

    /// What to do to the frame of this moment so that the path runs smoothly.
    static func correction(_ path: [Step], _ time: Double, over: Double) -> Step {
        guard !path.isEmpty else { return Step(size: 0) }
        var low = 0, high = path.count - 1   // the frame on screen: the last one that has begun
        while low < high { let m = (low + high + 1) / 2; if path[m].time <= time + 0.002 { low = m } else { high = m - 1 } }
        let now = path[low], want = smooth(path, now.time, over: over)
        return Step(time: time, x: want.x - now.x, y: want.y - now.y, turn: want.turn - now.turn, size: want.size - now.size)
    }

    /// As few keyframes as will do. None of the values is further off than `close`.
    static func keys(_ points: [(Double, Double)], close: Double) -> [Key] {
        guard let first = points.first, points.count > 1 else { return points.map { Key(time: $0.0, value: $0.1, ease: .linear) } }
        var keep = IndexSet([0, points.count - 1]), open = [(0, points.count - 1)]
        while let (a, b) = open.popLast() {
            guard b - a > 1 else { continue }
            var worst = close, at: Int?
            for i in (a + 1)..<b {
                let t = (points[i].0 - points[a].0) / max(points[b].0 - points[a].0, 1e-9), off = abs(points[i].1 - points[a].1 - (points[b].1 - points[a].1) * t)
                if off > worst { worst = off; at = i }
            }
            if let at { keep.insert(at); open += [(a, at), (at, b)] }
        }
        if keep.count == 2, abs(points[points.count - 1].1 - first.1) <= close { return [Key(time: first.0, value: first.1, ease: .linear)] }
        return keep.map { Key(time: points[$0].0, value: points[$0].1, ease: .linear) }
    }

    /// How large the whole picture of a clip is on the canvas, before the layer is scaled.
    static func size(_ l: Layer, aspect: Double, canvas: CGSize) -> CGSize {
        let room = l.box.map { CGSize(width: $0.width, height: $0.height) } ?? canvas
        let w = l.box?.fill == true ? max(room.width, room.height * aspect) : min(room.width, room.height * aspect)
        return CGSize(width: w, height: w / aspect)
    }

    /// A layer without a picture that goes where the steps went. It belongs to the clip, so it also follows when the clip itself is moved.
    static func follower(_ found: Found, of l: Layer, canvas: CGSize, steadiness: Double = 0) -> Layer {
        let size = size(l, aspect: found.aspect, canvas: canvas), pieces = l.segments()
        var null = Layer(name: "Follower", kind: .null), x: [(Double, Double)] = [], y = x, turn = x, scale = x
        for s in found.steps {
            guard let p = pieces.last(where: { s.time >= $0.source - 0.001 }) ?? pieces.first else { continue }
            let t = p.local + (s.time - p.source) / p.rate, q = steadiness > 0 ? smooth(found.steps, s.time, over: steadiness) : s
            x.append((t, (q.x - 0.5) * size.width)); y.append((t, q.y * size.width - size.height / 2)); turn.append((t, q.turn * 180 / .pi)); scale.append((t, max(q.size, 0.01) * 100))
        }
        func animated(_ p: [(Double, Double)], _ close: Double) -> Animated {
            let k = keys(p, close: close)
            return k.count < 2 ? Animated(k.first?.value ?? 0) : Animated(k[0].value, keys: k)
        }
        null.start = l.start; null.duration = l.duration; null.parent = l.id; null.group = l.group
        null[.x] = animated(x, 1.2); null[.y] = animated(y, 1.2); null[.rotation] = animated(turn, 0.6); null[.scale] = animated(scale, 1.2)
        return null
    }

    /// The paths of clips that were studied. They can be made again at any time, so they live beside the project and not in it.
    final class Shelf: @unchecked Sendable {
        static let shared = Shelf()
        private let lock = NSLock()
        private var paths: [String: [Step]] = [:]
        static func file(_ name: String) -> URL { Files.paths.appending(path: Files.media(name).lastPathComponent + ".json") }

        func path(_ name: String) -> [Step]? {
            lock.withLock {
                if let hit = paths[name] { return hit.isEmpty ? nil : hit }
                let read = (try? Data(contentsOf: Self.file(name))).flatMap { try? JSONDecoder().decode([Step].self, from: $0) } ?? []
                paths[name] = read
                return read.isEmpty ? nil : read
            }
        }
        func keep(_ path: [Step], _ name: String) throws {
            try JSONEncoder().encode(path).write(to: Self.file(name), options: .atomic)
            lock.withLock { paths[name] = path }
        }
    }
}
