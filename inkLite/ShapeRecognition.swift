import CoreGraphics

// MARK: - Recognised Shape

/// A clean shape built from the geometry of one handwritten pencil stroke.
///
/// A shape is a list of open or closed polylines rather than one path,
/// because an arrow is a shaft plus a chevron: drawing the chevron as part
/// of the shaft would trace the shaft twice and darken translucent ink.
struct RecognizedShape {

    enum Kind: String {
        case line
        case arrow
        case circle
        case ellipse
        case rectangle
        case square
        case triangle
    }

    struct Polyline {
        var points: [CGPoint]
        var isClosed: Bool
    }

    let kind: Kind
    let polylines: [Polyline]

    /// 0...1: how close the stroke came to the ideal version of its kind.
    ///
    /// It is what picks between candidates, so a shape that also looks a
    /// little like another family is still offered when no other family
    /// fits better.
    let confidence: CGFloat
}

// MARK: - Recognizer

/// Recognises a small, deliberately drawn set of shapes from pen samples.
///
/// Everything here works on the raw sample points of a single stroke, so it
/// has no PencilKit or UIKit dependency and can be checked on a Mac.
///
/// A correction is only offered after the pencil has rested at the end of a
/// stroke, which is already a clear sign of intent. So a stroke is not run
/// through a chain of hard gates: every candidate family measures it, each
/// measurement becomes a penalty between an ideal value and the worst value
/// still allowed, and the best candidate wins. Only a stroke that is poor
/// for every family stays freehand ink.
///
/// That is what keeps imperfect drawing usable: a wobbly circle is still a
/// circle rather than being lost to an oval or a box, while handwriting, a
/// spiral and a scribble fail every family at once.
enum ShapeRecognizer {

    struct Settings {
        /// A stroke shorter than this is never a shape. A deliberate small
        /// square or circle sits comfortably above it; a letter does not.
        var minimumLength: CGFloat = 24

        /// The stroke must also span this much room in one direction.
        var minimumExtent: CGFloat = 18

        var minimumSamples: Int = 4

        /// How good the best candidate has to be. Each penalty runs from 0
        /// (ideal) to 1 (as bad as allowed). The hold is a deliberate
        /// request, so this leans towards offering a plausible shape rather
        /// than leaving an imperfect one as freehand.
        var minimumConfidence: CGFloat = 0.20
    }

    static func recognize(
        _ samples: [CGPoint],
        settings: Settings = Settings()
    ) -> RecognizedShape? {

        let points = smoothed(deduplicated(samples))

        guard points.count >= settings.minimumSamples else {
            return nil
        }

        let bounds = ShapeGeometry.boundingBox(points)

        guard max(bounds.width, bounds.height) >= settings.minimumExtent
        else {
            return nil
        }

        let length = ShapeGeometry.length(of: points)

        guard length >= settings.minimumLength else {
            return nil
        }

        var candidates: [RecognizedShape] = []

        // An arrow is tried first: its shaft would pass as a line once the
        // head is ignored, and the head is what makes it an arrow.
        if let arrow = arrowShape(points) {
            candidates.append(arrow)
        }

        if let line = lineShape(points, length: length) {
            candidates.append(line)
        }

        if let closed = closedShapes(points, length: length) {
            candidates.append(contentsOf: closed)
        }

        // A loop that fits a box and an ellipse almost equally was more
        // likely drawn with corners, so the cornered shape wins a near tie.
        // A real circle fits no box at all, so it is not affected.
        func adjusted(_ shape: RecognizedShape) -> CGFloat {
            switch shape.kind {
            case .rectangle, .square, .triangle:
                return shape.confidence + 0.15

            default:
                return shape.confidence
            }
        }

        guard let best = candidates.max(
            by: { adjusted($0) < adjusted($1) }
        ), best.confidence >= settings.minimumConfidence else {
            return nil
        }

        return best
    }

    // MARK: Scoring

    /// How far a measurement is from its ideal, as 0...1.
    ///
    /// Zero means the ideal value, one means the worst value still allowed.
    /// A shape is scored by the worst of its measurements, so one badly
    /// wrong property is not averaged away by the others.
    private static func penalty(
        _ value: CGFloat,
        ideal: CGFloat,
        limit: CGFloat
    ) -> CGFloat {
        guard limit > ideal else {
            return value <= ideal ? 0 : 1
        }

        return min(1, max(0, (value - ideal) / (limit - ideal)))
    }

    /// The same, for a measurement that is best when it is large.
    private static func shortfall(
        _ value: CGFloat,
        ideal: CGFloat,
        limit: CGFloat
    ) -> CGFloat {
        guard ideal > limit else {
            return value >= ideal ? 0 : 1
        }

        return min(1, max(0, (ideal - value) / (ideal - limit)))
    }

    // MARK: Line

    private static func lineShape(
        _ points: [CGPoint],
        length: CGFloat
    ) -> RecognizedShape? {

        let start = points[0]
        let end = points[points.count - 1]
        let chord = ShapeGeometry.distance(start, end)

        guard chord >= 18 else {
            return nil
        }

        // A line is the shortest way between its ends. A hook, a corner or
        // a retraced stroke travels much farther than that; a hand-drawn
        // line only a little farther.
        let travelled = penalty(
            length / chord,
            ideal: 1.03,
            limit: 1.45
        )

        let deviation = maximumDeviation(
            points,
            from: start,
            to: end
        )

        // Wobble is judged against the stroke's own length, with a floor so
        // a short line is not rejected for a few points of hand tremor.
        let wobble = penalty(
            deviation / max(chord * 0.012, 1.2),
            ideal: 1,
            limit: 9
        )

        let confidence = 1 - max(travelled, wobble)

        guard confidence > 0.001 else {
            return nil
        }

        return RecognizedShape(
            kind: .line,
            polylines: [
                .init(points: [start, end], isClosed: false)
            ],
            confidence: confidence
        )
    }

    // MARK: Arrow

    /// A single-stroke arrow: a straight shaft ending in a chevron.
    ///
    /// The tip is the point farthest from the start of the stroke, so the
    /// two flanks must be drawn after it, and both must sit behind the tip
    /// on opposite sides of the shaft.
    private static func arrowShape(_ points: [CGPoint]) -> RecognizedShape? {

        // A shaft, a tip and at least a couple of head samples are needed.
        guard points.count >= 6 else {
            return nil
        }

        let start = points[0]

        // The last points belong to the head, so they are not candidates.
        let lastCandidate = points.count - 3

        var furthest: CGFloat = 0

        for index in 1..<lastCandidate {
            furthest = max(
                furthest,
                ShapeGeometry.distance(start, points[index])
            )
        }

        // The tip is where the stroke first reaches its farthest point.
        // A one-stroke arrow returns to the tip after drawing the first
        // flank, so taking the single farthest sample could land on that
        // second visit instead.
        var tipIndex = -1

        for index in 1..<lastCandidate
        where ShapeGeometry.distance(start, points[index]) >= furthest * 0.98 {
            tipIndex = index
            break
        }

        guard tipIndex >= 3 else {
            return nil
        }

        let tip = points[tipIndex]
        let shaft = Array(points[0...tipIndex])
        let shaftLength = ShapeGeometry.length(of: shaft)
        let chord = ShapeGeometry.distance(start, tip)

        guard shaftLength >= 24 else {
            return nil
        }

        // A hand-drawn shaft wanders a little, so it is not required to be
        // straight to the sample.
        let straightness = shortfall(
            chord / shaftLength,
            ideal: 0.99,
            limit: 0.88
        )

        let head = Array(points[tipIndex...])

        let axis = CGPoint(
            x: (tip.x - start.x) / chord,
            y: (tip.y - start.y) / chord
        )

        var left: CGFloat = 0
        var right: CGFloat = 0
        var behind: CGFloat = 0
        var reach: CGFloat = 0

        for point in head {
            let offset = CGPoint(x: point.x - tip.x, y: point.y - tip.y)

            let along = offset.x * axis.x + offset.y * axis.y
            let across = axis.x * offset.y - axis.y * offset.x

            behind = min(behind, along)
            left = max(left, -across)
            right = max(right, across)
            reach = max(reach, hypot(offset.x, offset.y))
        }

        let span = left + right

        guard span > 0, reach > 0 else {
            return nil
        }

        let spanRatio = span / shaftLength

        // The head is measured by how far its flanks reach, not by how much
        // ink it took: a one-stroke arrow retraces the flanks back to the
        // tip, which doubles that path without making the head bigger.
        let headSize = max(
            shortfall(reach / shaftLength, ideal: 0.20, limit: 0.05),
            penalty(reach / shaftLength, ideal: 0.38, limit: 0.70)
        )

        let headSpan = max(
            shortfall(spanRatio, ideal: 0.22, limit: 0.07),
            penalty(spanRatio, ideal: 0.60, limit: 0.90)
        )

        // Both flanks must exist and be roughly the same size, or the
        // stroke is a corner with a stray tick rather than an arrow.
        let smaller = min(left, right)

        let balance = shortfall(smaller / span, ideal: 0.42, limit: 0.15)

        // The flanks must travel backwards from the tip.
        let backward = -behind / shaftLength

        let flankDirection = max(
            shortfall(backward, ideal: 0.16, limit: 0.03),
            penalty(backward, ideal: 0.45, limit: 0.72)
        )

        let confidence = 1 - max(
            straightness,
            headSize,
            headSpan,
            balance,
            flankDirection
        )

        guard confidence > 0.001 else {
            return nil
        }

        let headDistance = min(
            max(reach, shaftLength * 0.15),
            shaftLength * 0.3
        )

        let halfAngle = min(
            max(atan2(smaller, max(abs(behind), 1)), 20 * .pi / 180),
            55 * .pi / 180
        )

        let back = CGPoint(x: -axis.x, y: -axis.y)

        let leftFlank = ShapeGeometry.offset(
            tip,
            along: ShapeGeometry.rotate(back, by: -halfAngle),
            distance: headDistance
        )

        let rightFlank = ShapeGeometry.offset(
            tip,
            along: ShapeGeometry.rotate(back, by: halfAngle),
            distance: headDistance
        )

        return RecognizedShape(
            kind: .arrow,
            polylines: [
                .init(points: [start, tip], isClosed: false),
                .init(
                    points: [leftFlank, tip, rightFlank],
                    isClosed: false
                )
            ],
            confidence: confidence
        )
    }

    // MARK: Closed Shapes

    /// Every closed candidate for a stroke that comes back to itself.
    ///
    /// A loop is scored by an ellipse, a rectangle and a triangle, and the
    /// best of the three is offered. Trying all of them is what makes the
    /// classification hold up: a wobbly circle also fits a box a little, and
    /// a box also fits an ellipse a little, so the families have to compete
    /// instead of one of them being chosen up front.
    private static func closedShapes(
        _ points: [CGPoint],
        length: CGFloat
    ) -> [RecognizedShape]? {

        let gap = ShapeGeometry.distance(
            points[0],
            points[points.count - 1]
        )

        // A rushed circle leaves a visible gap, so this only rejects a gap
        // that is large next to the whole stroke: a loop that never closed.
        guard gap <= max(18, length * 0.32) else {
            return nil
        }

        let gapRatio = gap / max(length, 1)

        // The stroke has to travel around its own centre, which rejects
        // open arcs and strokes that double back on themselves.
        guard angularCoverage(points) >= 0.60 else {
            return nil
        }

        let simplified = simplify(
            points,
            tolerance: max(2, length * 0.01)
        )

        let hull = ShapeGeometry.convexHull(simplified)

        guard hull.count >= 3 else {
            return nil
        }

        // A spiral, a scribble or a stroke that retraces itself travels far
        // more than the outline it fills. A hand-drawn shape barely exceeds
        // its own hull.
        let outline = ShapeGeometry.length(of: hull + [hull[0]])

        let loop = penalty(
            length / max(outline, 1),
            ideal: 1.25,
            limit: 2.10
        )

        guard loop < 1 else {
            return nil
        }

        var shapes: [RecognizedShape] = []

        if let ellipse = ellipseShape(
            points,
            gapRatio: gapRatio,
            loopPenalty: loop
        ) {
            shapes.append(ellipse)
        }

        if let rectangle = rectangleShape(
            points,
            hull: hull,
            loopPenalty: loop
        ) {
            shapes.append(rectangle)
        }

        if let triangle = triangleShape(
            points,
            hull: hull,
            loopPenalty: loop
        ) {
            shapes.append(triangle)
        }

        return shapes.isEmpty ? nil : shapes
    }

    private static func ellipseShape(
        _ points: [CGPoint],
        gapRatio: CGFloat,
        loopPenalty: CGFloat
    ) -> RecognizedShape? {

        guard let fit = ellipseFit(points) else {
            return nil
        }

        var maximumError: CGFloat = 0
        var totalError: CGFloat = 0

        for point in points {
            let local = ShapeGeometry.rotate(
                CGPoint(
                    x: point.x - fit.center.x,
                    y: point.y - fit.center.y
                ),
                by: -fit.angle
            )

            let scale = sqrt(
                (local.x * local.x) / (fit.a * fit.a) +
                    (local.y * local.y) / (fit.b * fit.b)
            )

            let error = abs(scale - 1)

            maximumError = max(maximumError, error)
            totalError += error
        }

        let meanError = totalError / CGFloat(points.count)

        // A missing piece of the loop also makes the least-squares fit less
        // accurate, so the bars widen with the gap instead of punishing the
        // user for not closing the circle perfectly.
        let slack = min(0.15, gapRatio * 0.6)

        // A hand-drawn loop is uneven, so these bars sit where a box or a
        // blob still fails but a wobbly loop still passes.
        // Relaxed limits for more permissive circle detection.
        let roundness = max(
            penalty(meanError, ideal: 0.05, limit: 0.25 + slack * 0.8),
            penalty(maximumError, ideal: 0.14, limit: 0.40 + slack)
        )

        // A loop goes round its centre evenly; a scribbled blob jumps in and
        // out from one sample to the next.
        let jagged = penalty(
            radialJitter(points, center: fit.center),
            ideal: 0.10,
            limit: 0.30
        )

        // A fitted ellipse grows until it reaches the corners of a box, so
        // the fit alone cannot tell a box from a long oval. Where the loop
        // turns, however, is unmistakable: a loop turns a little at every
        // step, while a box or a triangle turns almost everything at one.
        // Relaxed corner limit for hand-drawn circles with slight corners.
        let corners = penalty(
            sharpestTurn(points) * 180 / .pi,
            ideal: 42,
            limit: 95
        )

        let longest = max(fit.a, fit.b)
        let shortest = min(fit.a, fit.b)

        guard shortest >= 8 else {
            return nil
        }

        // How much of the fitted ellipse the stroke encloses. A loop fills
        // its ellipse; a rounded box fills noticeably more, which is what
        // keeps a square from being rounded off into a circle.
        let enclosed = abs(ShapeGeometry.area(of: points))
        let filled = enclosed / max(.pi * fit.a * fit.b, 1)

        // Widened fill range for more permissive circle detection.
        let fill = max(
            shortfall(filled, ideal: 0.85, limit: 0.50),
            penalty(filled, ideal: 1.10, limit: 1.25)
        )

        let confidence = 1 - max(
            loopPenalty,
            roundness,
            fill,
            corners,
            jagged
        )

        guard confidence > 0.001 else {
            return nil
        }

        // A hand-drawn circle is often a little long. Staying out of round
        // by up to about a quarter still counts as a circle; a deliberate
        // oval is well past that.
        if longest <= shortest * 1.25 {
            let radius = (fit.a + fit.b) / 2

            return RecognizedShape(
                kind: .circle,
                polylines: [
                    .init(
                        points: loop(
                            center: fit.center,
                            a: radius,
                            b: radius,
                            angle: 0
                        ),
                        isClosed: true
                    )
                ],
                confidence: confidence
            )
        }

        return RecognizedShape(
            kind: .ellipse,
            polylines: [
                .init(
                    points: loop(
                        center: fit.center,
                        a: fit.a,
                        b: fit.b,
                        angle: fit.angle
                    ),
                    isClosed: true
                )
            ],
            confidence: confidence
        )
    }

    /// Scores every rectangle the hull suggests and keeps the best one.
    ///
    /// One fitted rectangle is not enough: overshooting a corner with the
    /// pencil leaves a spike whose direction wins on area but describes the
    /// box badly. Scoring each direction fixes that without making the fit
    /// any less tolerant.
    private static func rectangleShape(
        _ points: [CGPoint],
        hull: [CGPoint],
        loopPenalty: CGFloat
    ) -> RecognizedShape? {

        let rects = ShapeGeometry.candidateRects(
            hull,
            minimumEdgeFraction: 0.06
        )

        var best: RecognizedShape?
        var bestConfidence: CGFloat = 0

        for rect in rects {
            guard let shape = rectangleShape(
                points,
                rect: rect,
                loopPenalty: loopPenalty
            ), shape.confidence > bestConfidence else {
                continue
            }

            best = shape
            bestConfidence = shape.confidence
        }

        return best
    }

    private static func rectangleShape(
        _ points: [CGPoint],
        rect: ShapeGeometry.OrientedRect,
        loopPenalty: CGFloat
    ) -> RecognizedShape? {

        guard rect.size.width >= 16, rect.size.height >= 16 else {
            return nil
        }

        let longest = max(rect.size.width, rect.size.height)
        let tolerance = max(6, longest * 0.11)

        var maximumDistance: CGFloat = 0

        for point in points {
            maximumDistance = max(
                maximumDistance,
                ShapeGeometry.distance(point, toRect: rect)
            )
        }

        let edges = ShapeGeometry.corners(of: rect)

        var minimumCoverage: CGFloat = 1

        for index in 0..<edges.count {
            minimumCoverage = min(
                minimumCoverage,
                edgeCoverage(
                    points,
                    from: edges[index],
                    to: edges[(index + 1) % edges.count],
                    tolerance: tolerance
                )
            )
        }

        // A box is drawn along its edges, so it encloses nearly all of the
        // rectangle fitted around it. A circle encloses about four fifths,
        // and that is what keeps a circle from being squaring off.
        let filled = abs(ShapeGeometry.area(of: points))
            / max(rect.size.width * rect.size.height, 1)

        let confidence = 1 - max(
            loopPenalty,
            penalty(
                maximumDistance,
                ideal: tolerance * 0.45,
                limit: tolerance
            ),
            shortfall(minimumCoverage, ideal: 0.82, limit: 0.38),
            shortfall(filled, ideal: 0.90, limit: 0.72)
        )

        guard confidence > 0.001 else {
            return nil
        }

        var size = rect.size
        var kind = RecognizedShape.Kind.rectangle

        // A square is a rectangle the user meant to be regular. The bar is
        // loose enough for an uneven hand-drawn square, and far enough apart
        // to keep a deliberate rectangle rectangular.
        if abs(size.width - size.height) <= longest * 0.12 {
            let side = (size.width + size.height) / 2
            size = CGSize(width: side, height: side)
            kind = .square
        }

        let fitted = ShapeGeometry.corners(
            center: rect.center,
            size: size,
            angle: rect.angle
        )

        return RecognizedShape(
            kind: kind,
            polylines: [.init(points: fitted, isClosed: true)],
            confidence: confidence
        )
    }

    private static func triangleShape(
        _ points: [CGPoint],
        hull: [CGPoint],
        loopPenalty: CGFloat
    ) -> RecognizedShape? {

        guard let corners = dominantTriangle(hull) else {
            return nil
        }

        let bounds = ShapeGeometry.boundingBox(points)
        let extent = max(bounds.width, bounds.height)
        let tolerance = max(6, extent * 0.14)

        // A rounded corner hides the vertex, so each fitted vertex is grown
        // out to where the stroke actually reaches, as long as it does not
        // run away from the point it started from.
        var fitted = corners
        let growth = extent * 0.35

        for _ in 0..<2 {
            for index in 0..<fitted.count {
                let first = fitted[(index + 1) % fitted.count]
                let second = fitted[(index + 2) % fitted.count]
                let current = fitted[index]

                var best = current
                var bestDistance = ShapeGeometry.distance(
                    current,
                    toSegment: first,
                    second
                )

                for point in points {
                    let distance = ShapeGeometry.distance(
                        point,
                        toSegment: first,
                        second
                    )

                    guard distance > bestDistance,
                          ShapeGeometry.distance(point, current) <= growth
                    else {
                        continue
                    }

                    bestDistance = distance
                    best = point
                }

                fitted[index] = best
            }
        }

        var maximumDistance: CGFloat = 0

        for point in points {
            maximumDistance = max(
                maximumDistance,
                ShapeGeometry.distance(point, toPolygon: fitted)
            )
        }

        var minimumCoverage: CGFloat = 1

        for index in 0..<fitted.count {
            minimumCoverage = min(
                minimumCoverage,
                edgeCoverage(
                    points,
                    from: fitted[index],
                    to: fitted[(index + 1) % fitted.count],
                    tolerance: tolerance
                )
            )
        }

        // A sliver of a triangle is a scribble, not a drawn shape.
        let area = abs(ShapeGeometry.area(of: fitted))

        guard area >= 0.05 * extent * extent else {
            return nil
        }

        let filled = abs(ShapeGeometry.area(of: points)) / max(area, 1)

        let confidence = 1 - max(
            loopPenalty,
            penalty(
                maximumDistance,
                ideal: tolerance * 0.45,
                limit: tolerance
            ),
            shortfall(minimumCoverage, ideal: 0.78, limit: 0.32),
            shortfall(filled, ideal: 0.88, limit: 0.62),
            penalty(filled, ideal: 1.15, limit: 1.50)
        )

        guard confidence > 0.001 else {
            return nil
        }

        return RecognizedShape(
            kind: .triangle,
            polylines: [.init(points: fitted, isClosed: true)],
            confidence: confidence
        )
    }

    /// The three hull points that enclose the most area.
    ///
    /// Counting sharp corners breaks on a triangle whose corners were drawn
    /// round; the widest spanning three points do not care.
    private static func dominantTriangle(
        _ hull: [CGPoint]
    ) -> [CGPoint]? {

        guard hull.count >= 3 else {
            return nil
        }

        let center = ShapeGeometry.centroid(hull)

        var first = hull[0]
        var firstDistance: CGFloat = 0

        for point in hull {
            let distance = ShapeGeometry.distance(point, center)

            if distance > firstDistance {
                firstDistance = distance
                first = point
            }
        }

        var second = hull[0]
        var secondDistance: CGFloat = 0

        for point in hull {
            let distance = ShapeGeometry.distance(point, first)

            if distance > secondDistance {
                secondDistance = distance
                second = point
            }
        }

        var third = hull[0]
        var thirdDistance: CGFloat = 0

        for point in hull {
            let distance = ShapeGeometry.distance(
                point,
                toSegment: first,
                second
            )

            if distance > thirdDistance {
                thirdDistance = distance
                third = point
            }
        }

        guard thirdDistance > 1 else {
            return nil
        }

        return [first, second, third]
    }

    // MARK: Ellipse Fit

    private struct EllipseFit {
        let center: CGPoint
        let a: CGFloat
        let b: CGFloat
        let angle: CGFloat
    }

    /// Fits an ellipse to a closed stroke.
    ///
    /// The orientation comes from the point spread, then the two radii are
    /// solved by least squares in that rotated frame. That keeps the shape
    /// where the user drew it, at the angle they drew it.
    private static func ellipseFit(
        _ points: [CGPoint]
    ) -> EllipseFit? {

        guard points.count >= 8 else {
            return nil
        }

        let center = ShapeGeometry.centroid(points)

        var xx: CGFloat = 0
        var yy: CGFloat = 0
        var xy: CGFloat = 0

        for point in points {
            let dx = point.x - center.x
            let dy = point.y - center.y

            xx += dx * dx
            yy += dy * dy
            xy += dx * dy
        }

        let angle = 0.5 * atan2(2 * xy, xx - yy)

        var sxxxx: CGFloat = 0
        var sxxyy: CGFloat = 0
        var syyyy: CGFloat = 0
        var sxx: CGFloat = 0
        var syy: CGFloat = 0

        for point in points {
            let local = ShapeGeometry.rotate(
                CGPoint(
                    x: point.x - center.x,
                    y: point.y - center.y
                ),
                by: -angle
            )

            let x2 = local.x * local.x
            let y2 = local.y * local.y

            sxxxx += x2 * x2
            sxxyy += x2 * y2
            syyyy += y2 * y2
            sxx += x2
            syy += y2
        }

        let determinant = sxxxx * syyyy - sxxyy * sxxyy

        guard abs(determinant) > 0.0001 else {
            return nil
        }

        let u = (sxx * syyyy - sxxyy * syy) / determinant
        let v = (sxxxx * syy - sxxyy * sxx) / determinant

        guard u > 0, v > 0 else {
            return nil
        }

        var a = 1 / sqrt(u)
        var b = 1 / sqrt(v)
        var rotation = angle

        guard a.isFinite, b.isFinite, a > 0, b > 0 else {
            return nil
        }

        if b > a {
            swap(&a, &b)
            rotation += .pi / 2
        }

        return EllipseFit(center: center, a: a, b: b, angle: rotation)
    }

    private static func loop(
        center: CGPoint,
        a: CGFloat,
        b: CGFloat,
        angle: CGFloat
    ) -> [CGPoint] {

        let steps = 72

        return (0...steps).map { step in
            let t = 2 * CGFloat.pi * CGFloat(step) / CGFloat(steps)

            let local = CGPoint(
                x: a * cos(t),
                y: b * sin(t)
            )

            let rotated = ShapeGeometry.rotate(local, by: angle)

            return CGPoint(
                x: center.x + rotated.x,
                y: center.y + rotated.y
            )
        }
    }

    // MARK: Measurements

    /// How unevenly a loop travels around its centre.
    ///
    /// A hand-drawn loop changes radius gradually; a scribbled blob jumps in
    /// and out from one sample to the next.
    private static func radialJitter(
        _ points: [CGPoint],
        center: CGPoint
    ) -> CGFloat {
        guard points.count > 2 else {
            return 0
        }

        var total: CGFloat = 0

        for point in points {
            total += ShapeGeometry.distance(point, center)
        }

        let mean = total / CGFloat(points.count)

        guard mean > 1 else {
            return 0
        }

        var maximum: CGFloat = 0

        for index in 1..<points.count {
            let previous = ShapeGeometry.distance(points[index - 1], center)
            let current = ShapeGeometry.distance(points[index], center)

            maximum = max(maximum, abs(current - previous) / mean)
        }

        return maximum
    }

    /// One light pass of neighbour averaging.
    ///
    /// A pencil report carries a little high-frequency tremble that inflates
    /// a stroke's measured length and deviation without being part of the
    /// shape the user drew.
    private static func smoothed(_ points: [CGPoint]) -> [CGPoint] {
        guard points.count > 2 else {
            return points
        }

        var result = points

        for index in 1..<(points.count - 1) {
            result[index] = CGPoint(
                x: (points[index - 1].x + 2 * points[index].x
                    + points[index + 1].x) / 4,
                y: (points[index - 1].y + 2 * points[index].y
                    + points[index + 1].y) / 4
            )
        }

        return result
    }

    /// The sharpest turn a loop makes over one step of its own length.
    ///
    /// The loop is resampled at equal arc length so the measurement does not
    /// depend on how fast the user drew, then lightly smoothed so sample
    /// tremor is not mistaken for a corner.
    private static func sharpestTurn(_ points: [CGPoint]) -> CGFloat {
        let steps = 24

        guard points.count > steps else {
            return 0
        }

        // The stroke itself, not a closed copy of it: closing a loop that
        // was left open would put a corner at each end of the gap.
        let loop = points
        let perimeter = ShapeGeometry.length(of: loop)

        guard perimeter > 0 else {
            return 0
        }

        let step = perimeter / CGFloat(steps)

        var sampled: [CGPoint] = [loop[0]]
        var travelled: CGFloat = 0
        var target = step
        var index = 1

        while index < loop.count, sampled.count < steps {
            let start = loop[index - 1]
            let end = loop[index]
            let segment = ShapeGeometry.distance(start, end)

            while travelled + segment >= target, sampled.count < steps {
                let t = (target - travelled) / max(segment, 0.0001)

                sampled.append(
                    CGPoint(
                        x: start.x + (end.x - start.x) * t,
                        y: start.y + (end.y - start.y) * t
                    )
                )

                target += step
            }

            travelled += segment
            index += 1
        }

        guard sampled.count >= 5 else {
            return 0
        }

        var smoothPass = sampled

        for position in 1..<(sampled.count - 1) {
            smoothPass[position] = CGPoint(
                x: (sampled[position - 1].x
                    + 2 * sampled[position].x
                    + sampled[position + 1].x) / 4,
                y: (sampled[position - 1].y
                    + 2 * sampled[position].y
                    + sampled[position + 1].y) / 4
            )
        }

        var sharpest: CGFloat = 0

        for position in 1..<(smoothPass.count - 1) {
            let before = CGPoint(
                x: smoothPass[position].x - smoothPass[position - 1].x,
                y: smoothPass[position].y - smoothPass[position - 1].y
            )
            let after = CGPoint(
                x: smoothPass[position + 1].x - smoothPass[position].x,
                y: smoothPass[position + 1].y - smoothPass[position].y
            )

            sharpest = max(
                sharpest,
                ShapeGeometry.angle(between: before, after)
            )
        }

        return sharpest
    }

    private static func deduplicated(_ points: [CGPoint]) -> [CGPoint] {
        var result: [CGPoint] = []

        for point in points {
            if let last = result.last,
               ShapeGeometry.distance(last, point) < 0.4 {
                continue
            }

            result.append(point)
        }

        return result
    }

    private static func maximumDeviation(
        _ points: [CGPoint],
        from start: CGPoint,
        to end: CGPoint
    ) -> CGFloat {
        var maximum: CGFloat = 0

        for point in points {
            maximum = max(
                maximum,
                ShapeGeometry.distance(point, toSegment: start, end)
            )
        }

        return maximum
    }

    /// How much of a stroke's direction range is covered around its centre.
    ///
    /// A closed loop covers nearly every direction; an arc leaves a gap.
    private static func angularCoverage(_ points: [CGPoint]) -> CGFloat {
        let center = ShapeGeometry.centroid(points)
        let bins = 16

        var filled = Set<Int>()

        for point in points {
            let angle = atan2(point.y - center.y, point.x - center.x)
            let normalized = (angle + 2 * CGFloat.pi)
                .truncatingRemainder(dividingBy: 2 * CGFloat.pi)

            var index = Int(normalized / (2 * CGFloat.pi) * CGFloat(bins))

            index = min(bins - 1, max(0, index))
            filled.insert(index)
        }

        return CGFloat(filled.count) / CGFloat(bins)
    }

    /// Fraction of an edge that has ink lying along it.
    ///
    /// A corner or an open side leaves most of the edge empty, which is how
    /// a "V" is kept from becoming a triangle.
    private static func edgeCoverage(
        _ points: [CGPoint],
        from start: CGPoint,
        to end: CGPoint,
        tolerance: CGFloat
    ) -> CGFloat {

        let bins = 12
        let edge = CGPoint(x: end.x - start.x, y: end.y - start.y)
        let lengthSquared = edge.x * edge.x + edge.y * edge.y

        guard lengthSquared > 1 else {
            return 0
        }

        var filled = Set<Int>()

        for point in points {
            let offset = CGPoint(
                x: point.x - start.x,
                y: point.y - start.y
            )

            let t = (offset.x * edge.x + offset.y * edge.y)
                / lengthSquared

            guard t >= -0.05, t <= 1.05 else {
                continue
            }

            let closest = CGPoint(
                x: start.x + edge.x * t,
                y: start.y + edge.y * t
            )

            guard ShapeGeometry.distance(point, closest) <= tolerance else {
                continue
            }

            filled.insert(
                min(bins - 1, max(0, Int(t * CGFloat(bins))))
            )
        }

        return CGFloat(filled.count) / CGFloat(bins)
    }

    /// Ramer–Douglas–Peucker simplification.
    private static func simplify(
        _ points: [CGPoint],
        tolerance: CGFloat
    ) -> [CGPoint] {

        guard points.count > 2 else {
            return points
        }

        var keep = [Bool](repeating: false, count: points.count)

        keep[0] = true
        keep[points.count - 1] = true

        var pending: [(Int, Int)] = [(0, points.count - 1)]

        while let (start, end) = pending.popLast() {
            guard end > start + 1 else {
                continue
            }

            var index = -1
            var maximum: CGFloat = tolerance

            for candidate in (start + 1)..<end {
                let distance = ShapeGeometry.distance(
                    points[candidate],
                    toSegment: points[start],
                    points[end]
                )

                if distance > maximum {
                    maximum = distance
                    index = candidate
                }
            }

            if index > 0 {
                keep[index] = true

                pending.append((start, index))
                pending.append((index, end))
            }
        }

        return points.enumerated().compactMap {
            keep[$0.offset] ? $0.element : nil
        }
    }
}

// MARK: - Geometry Helpers

/// Small vector, hull and fitted-shape maths shared by the recognizer and
/// the canvas that builds PencilKit strokes from its result.
enum ShapeGeometry {

    struct OrientedRect {
        let center: CGPoint
        let size: CGSize
        let angle: CGFloat
    }

    static func distance(_ a: CGPoint, _ b: CGPoint) -> CGFloat {
        hypot(b.x - a.x, b.y - a.y)
    }

    static func rotate(_ vector: CGPoint, by angle: CGFloat) -> CGPoint {
        let cosine = cos(angle)
        let sine = sin(angle)

        return CGPoint(
            x: vector.x * cosine - vector.y * sine,
            y: vector.x * sine + vector.y * cosine
        )
    }

    static func offset(
        _ point: CGPoint,
        along direction: CGPoint,
        distance: CGFloat
    ) -> CGPoint {
        CGPoint(
            x: point.x + direction.x * distance,
            y: point.y + direction.y * distance
        )
    }

    static func length(of points: [CGPoint]) -> CGFloat {
        guard points.count > 1 else {
            return 0
        }

        var total: CGFloat = 0

        for index in 1..<points.count {
            total += distance(points[index - 1], points[index])
        }

        return total
    }

    static func boundingBox(_ points: [CGPoint]) -> CGRect {
        guard let first = points.first else {
            return .zero
        }

        var minX = first.x
        var maxX = first.x
        var minY = first.y
        var maxY = first.y

        for point in points {
            minX = min(minX, point.x)
            maxX = max(maxX, point.x)
            minY = min(minY, point.y)
            maxY = max(maxY, point.y)
        }

        return CGRect(
            x: minX,
            y: minY,
            width: maxX - minX,
            height: maxY - minY
        )
    }

    static func centroid(_ points: [CGPoint]) -> CGPoint {
        guard !points.isEmpty else {
            return .zero
        }

        var x: CGFloat = 0
        var y: CGFloat = 0

        for point in points {
            x += point.x
            y += point.y
        }

        return CGPoint(
            x: x / CGFloat(points.count),
            y: y / CGFloat(points.count)
        )
    }

    static func angle(between first: CGPoint, _ second: CGPoint) -> CGFloat {
        let lengths = hypot(first.x, first.y) * hypot(second.x, second.y)

        guard lengths > 0 else {
            return 0
        }

        let cosine = max(
            -1,
            min(1, (first.x * second.x + first.y * second.y) / lengths)
        )

        return acos(cosine)
    }

    static func distance(
        _ point: CGPoint,
        toSegment start: CGPoint,
        _ end: CGPoint
    ) -> CGFloat {

        let edge = CGPoint(x: end.x - start.x, y: end.y - start.y)
        let lengthSquared = edge.x * edge.x + edge.y * edge.y

        guard lengthSquared > 0 else {
            return distance(point, start)
        }

        let offset = CGPoint(x: point.x - start.x, y: point.y - start.y)

        let t = max(
            0,
            min(
                1,
                (offset.x * edge.x + offset.y * edge.y) / lengthSquared
            )
        )

        let closest = CGPoint(
            x: start.x + edge.x * t,
            y: start.y + edge.y * t
        )

        return distance(point, closest)
    }

    static func distance(_ point: CGPoint, toPolygon vertices: [CGPoint])
        -> CGFloat {

        guard vertices.count >= 2 else {
            return .greatestFiniteMagnitude
        }

        var minimum = CGFloat.greatestFiniteMagnitude

        for index in 0..<vertices.count {
            minimum = min(
                minimum,
                distance(
                    point,
                    toSegment: vertices[index],
                    vertices[(index + 1) % vertices.count]
                )
            )
        }

        return minimum
    }

    static func distance(_ point: CGPoint, toRect rect: OrientedRect)
        -> CGFloat {

        let local = rotate(
            CGPoint(
                x: point.x - rect.center.x,
                y: point.y - rect.center.y
            ),
            by: -rect.angle
        )

        let halfWidth = rect.size.width / 2
        let halfHeight = rect.size.height / 2

        let dx = abs(local.x) - halfWidth
        let dy = abs(local.y) - halfHeight

        if dx > 0 || dy > 0 {
            return hypot(max(dx, 0), max(dy, 0))
        }

        return min(-dx, -dy)
    }

    static func area(of vertices: [CGPoint]) -> CGFloat {
        guard vertices.count >= 3 else {
            return 0
        }

        var total: CGFloat = 0

        for index in 0..<vertices.count {
            let current = vertices[index]
            let next = vertices[(index + 1) % vertices.count]

            total += current.x * next.y - next.x * current.y
        }

        return total / 2
    }

    static func corners(of rect: OrientedRect) -> [CGPoint] {
        corners(
            center: rect.center,
            size: rect.size,
            angle: rect.angle
        )
    }

    static func corners(
        center: CGPoint,
        size: CGSize,
        angle: CGFloat
    ) -> [CGPoint] {

        let halfWidth = size.width / 2
        let halfHeight = size.height / 2

        let local = [
            CGPoint(x: -halfWidth, y: -halfHeight),
            CGPoint(x: halfWidth, y: -halfHeight),
            CGPoint(x: halfWidth, y: halfHeight),
            CGPoint(x: -halfWidth, y: halfHeight)
        ]

        return local.map { point in
            let rotated = rotate(point, by: angle)

            return CGPoint(
                x: center.x + rotated.x,
                y: center.y + rotated.y
            )
        }
    }

    /// Andrew's monotone chain hull.
    static func convexHull(_ points: [CGPoint]) -> [CGPoint] {
        guard points.count > 3 else {
            return points
        }

        let sorted = points.sorted {
            $0.x == $1.x ? $0.y < $1.y : $0.x < $1.x
        }

        func cross(_ origin: CGPoint, _ a: CGPoint, _ b: CGPoint) -> CGFloat {
            (a.x - origin.x) * (b.y - origin.y) -
                (a.y - origin.y) * (b.x - origin.x)
        }

        var lower: [CGPoint] = []

        for point in sorted {
            while lower.count >= 2,
                  cross(
                    lower[lower.count - 2],
                    lower[lower.count - 1],
                    point
                  ) <= 0 {
                lower.removeLast()
            }

            lower.append(point)
        }

        var upper: [CGPoint] = []

        for point in sorted.reversed() {
            while upper.count >= 2,
                  cross(
                    upper[upper.count - 2],
                    upper[upper.count - 1],
                    point
                  ) <= 0 {
                upper.removeLast()
            }

            upper.append(point)
        }

        lower.removeLast()
        upper.removeLast()

        return lower + upper
    }

    /// The smallest rectangle, at any angle, that contains the hull.
    ///
    /// Using the hull's own edges as candidate directions keeps a slightly
    /// rotated rectangle from becoming a much larger axis-aligned box.
    /// The rectangles suggested by the hull's own edge directions.
    ///
    /// `minimumEdgeFraction` ignores edges shorter than that share of the
    /// hull's outline, so the little spikes left by overshooting a corner
    /// with the pencil are not offered as directions.
    static func candidateRects(
        _ hull: [CGPoint],
        minimumEdgeFraction: CGFloat = 0
    ) -> [OrientedRect] {
        guard hull.count >= 3 else {
            return []
        }

        var perimeter: CGFloat = 0

        for index in 0..<hull.count {
            perimeter += distance(hull[index], hull[(index + 1) % hull.count])
        }

        let shortest = perimeter * minimumEdgeFraction

        var rects: [OrientedRect] = []
        var angles: [CGFloat] = []

        for index in 0..<hull.count {
            let origin = hull[index]
            let next = hull[(index + 1) % hull.count]

            let edge = CGPoint(x: next.x - origin.x, y: next.y - origin.y)
            let edgeLength = hypot(edge.x, edge.y)

            guard edgeLength > 0.01, edgeLength >= shortest else {
                continue
            }

            let angle = atan2(edge.y, edge.x)
            let duplicate = angles.contains {
                angleApart($0, angle) < 0.05
            }

            guard !duplicate else {
                continue
            }

            angles.append(angle)

            var minimumX = CGFloat.greatestFiniteMagnitude
            var maximumX = -CGFloat.greatestFiniteMagnitude
            var minimumY = CGFloat.greatestFiniteMagnitude
            var maximumY = -CGFloat.greatestFiniteMagnitude

            for point in hull {
                let local = rotate(
                    CGPoint(x: point.x - origin.x, y: point.y - origin.y),
                    by: -angle
                )

                minimumX = min(minimumX, local.x)
                maximumX = max(maximumX, local.x)
                minimumY = min(minimumY, local.y)
                maximumY = max(maximumY, local.y)
            }

            let width = maximumX - minimumX
            let height = maximumY - minimumY
            let localCenter = CGPoint(
                x: (minimumX + maximumX) / 2,
                y: (minimumY + maximumY) / 2
            )

            let centered = offset(
                origin,
                along: rotate(localCenter, by: angle),
                distance: 1
            )

            rects.append(
                OrientedRect(
                    center: centered,
                    size: CGSize(width: width, height: height),
                    angle: angle
                )
            )
        }

        if rects.isEmpty, minimumEdgeFraction > 0 {
            return candidateRects(hull)
        }

        return rects
    }

    /// The smallest rectangle at any angle that contains the hull.
    static func minimumAreaRect(
        _ hull: [CGPoint],
        minimumEdgeFraction: CGFloat = 0
    ) -> OrientedRect? {
        candidateRects(hull, minimumEdgeFraction: minimumEdgeFraction).min {
            $0.size.width * $0.size.height
                < $1.size.width * $1.size.height
        }
    }

    /// How far apart two directions are, treating opposite as the same.
    private static func angleApart(_ first: CGFloat, _ second: CGFloat)
        -> CGFloat {

        let full = CGFloat.pi
        var difference = abs(first - second)
            .truncatingRemainder(dividingBy: full)

        if difference > full / 2 {
            difference = full - difference
        }

        return difference
    }

    /// Evenly spaced points along a polyline, so a stroke built from a shape
    /// follows straight edges and curves closely.
    static func densified(
        _ points: [CGPoint],
        closed: Bool,
        spacing: CGFloat
    ) -> [CGPoint] {

        guard !points.isEmpty else {
            return []
        }

        var input = points

        if closed,
           let first = points.first,
           let last = points.last,
           distance(first, last) > 0.01 {
            input.append(first)
        }

        guard input.count >= 2 else {
            return input
        }

        let step = max(0.5, spacing)

        var result: [CGPoint] = [input[0]]

        for index in 1..<input.count {
            let start = input[index - 1]
            let end = input[index]
            let segment = distance(start, end)

            guard segment > 0.01 else {
                continue
            }

            let count = max(1, Int(ceil(segment / step)))

            for position in 1...count {
                let t = CGFloat(position) / CGFloat(count)

                result.append(
                    CGPoint(
                        x: start.x + (end.x - start.x) * t,
                        y: start.y + (end.y - start.y) * t
                    )
                )
            }
        }

        return result
    }

    /// The shape as one path, for on-screen preview.
    static func path(for shape: RecognizedShape) -> CGPath {
        let path = CGMutablePath()

        for line in shape.polylines {
            guard let first = line.points.first else {
                continue
            }

            path.move(to: first)

            for point in line.points.dropFirst() {
                path.addLine(to: point)
            }

            if line.isClosed {
                path.closeSubpath()
            }
        }

        return path
    }
}
