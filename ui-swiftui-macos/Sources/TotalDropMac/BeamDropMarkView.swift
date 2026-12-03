// SPDX-FileCopyrightText: 2026 The TotalDrop Contributors
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import SwiftUI

/// Pure-Swift timing and cubic-bezier evaluator for the canonical ADR 0030
/// Monochrome Ink Beam Drop in-app transfer motion (Beam Pulse):
/// - 2.4 second endless cycle divided into three 0.8 second phases
/// - 0.0..0.8 s: halves open diagonally from `0` to `2.0` (112-unit coords) on
///   `cubic-bezier(0.65, 0, 0.35, 1)`
/// - 0.8..1.6 s: halves close back from `2.0` to `0` on
///   `cubic-bezier(0.65, 0, 0.35, 1)`
/// - 1.6..2.4 s: rest at `0`
/// - Strictly stationary (`0.0`) when resting, completed, or Reduce Motion is enabled.
/// - The upright droplet never rotates.
public enum BeamDropMotionCurve: Sendable {
    public static let cycleDuration: Double = 2.4
    public static let phaseDuration: Double = 0.8
    public static let maxOffset: Double = 2.0
    public static let p1x: Double = 0.65
    public static let p1y: Double = 0.0
    public static let p2x: Double = 0.35
    public static let p2y: Double = 1.0

    /// Evaluates the CSS easing curve `cubic-bezier(0.65, 0, 0.35, 1)` for `x` in `[0, 1]`.
    public static func easeInOut(_ x: Double) -> Double {
        if x <= 0.0 { return 0.0 }
        if x >= 1.0 { return 1.0 }

        var lo = 0.0
        var hi = 1.0
        var u = x
        for _ in 0..<12 {
            let bx = sampleCubic(u, p1: p1x, p2: p2x)
            let err = bx - x
            if abs(err) < 1e-7 {
                break
            }
            if err < 0.0 {
                lo = u
            } else {
                hi = u
            }
            let dx = sampleCubicDerivative(u, p1: p1x, p2: p2x)
            if abs(dx) > 1e-6 {
                let candidate = u - err / dx
                if candidate > lo && candidate < hi {
                    u = candidate
                    continue
                }
            }
            u = 0.5 * (lo + hi)
        }
        return sampleCubic(u, p1: p1y, p2: p2y)
    }

    /// Computes per-half diagonal translation in 112-unit viewBox coordinates `[0, 2.0]`
    /// at `elapsed` seconds.
    public static func beamOffset(
        elapsed: Double,
        active: Bool,
        reduceMotion: Bool
    ) -> Double {
        guard active, !reduceMotion else { return 0.0 }
        let mod = elapsed.truncatingRemainder(dividingBy: cycleDuration)
        let normalized = mod < 0.0 ? mod + cycleDuration : mod
        let phase = normalized / phaseDuration
        if phase < 1.0 {
            return easeInOut(phase) * maxOffset
        }
        if phase < 2.0 {
            return (1.0 - easeInOut(phase - 1.0)) * maxOffset
        }
        return 0.0
    }

    private static func sampleCubic(_ u: Double, p1: Double, p2: Double) -> Double {
        let inv = 1.0 - u
        return 3.0 * inv * inv * u * p1 + 3.0 * inv * u * u * p2 + u * u * u
    }

    private static func sampleCubicDerivative(_ u: Double, p1: Double, p2: Double) -> Double {
        let inv = 1.0 - u
        return 3.0 * inv * inv * p1
            + 6.0 * inv * u * (p2 - p1)
            + 3.0 * u * u * (1.0 - p2)
    }
}

/// Upper-left sender half of the canonical ADR 0030 Beam Drop mark
/// (`M56.00 13.00L77.39 34.39L28.12 83.66A35.00 35.00 0 0 1 31.25 37.75Z`).
public struct BeamDropUpperHalfShape: Shape {
    public init() {}

    nonisolated public func path(in rect: CGRect) -> Path {
        let side = min(rect.width, rect.height)
        let scale = side / 112.0
        let ox = rect.minX + (rect.width - side) * 0.5
        let oy = rect.minY + (rect.height - side) * 0.5

        let center = CGPoint(x: ox + 56.0 * scale, y: oy + 62.5 * scale)
        let radius = 35.0 * scale
        let startRad = atan2(83.66 - 62.5, 28.12 - 56.0)
        let endRad = atan2(37.75 - 62.5, 31.25 - 56.0) + 2.0 * .pi

        var path = Path()
        path.move(to: CGPoint(x: ox + 56.0 * scale, y: oy + 13.0 * scale))
        path.addLine(to: CGPoint(x: ox + 77.39 * scale, y: oy + 34.39 * scale))
        path.addLine(to: CGPoint(x: ox + 28.12 * scale, y: oy + 83.66 * scale))
        // In y-down SwiftUI coordinates, clockwise: false sweeps visually clockwise
        // from ~142.8 deg (lower-left) through 180 deg (left) to 225 deg (upper-left).
        path.addArc(
            center: center,
            radius: radius,
            startAngle: .radians(startRad),
            endAngle: .radians(endRad),
            clockwise: false
        )
        path.closeSubpath()
        return path
    }
}

/// Lower-right receiver half of the canonical ADR 0030 Beam Drop mark
/// (`M83.88 41.34A35.00 35.00 0 0 1 34.84 90.38Z`).
public struct BeamDropLowerHalfShape: Shape {
    public init() {}

    nonisolated public func path(in rect: CGRect) -> Path {
        let side = min(rect.width, rect.height)
        let scale = side / 112.0
        let ox = rect.minX + (rect.width - side) * 0.5
        let oy = rect.minY + (rect.height - side) * 0.5

        let center = CGPoint(x: ox + 56.0 * scale, y: oy + 62.5 * scale)
        let radius = 35.0 * scale
        let startRad = atan2(41.34 - 62.5, 83.88 - 56.0)
        let endRad = atan2(90.38 - 62.5, 34.84 - 56.0)

        var path = Path()
        path.move(to: CGPoint(x: ox + 83.88 * scale, y: oy + 41.34 * scale))
        // Sweeps visually clockwise from ~-37.2 deg (upper-right) through 0 deg
        // (right) and 90 deg (bottom) to ~127.2 deg (lower-left).
        path.addArc(
            center: center,
            radius: radius,
            startAngle: .radians(startRad),
            endAngle: .radians(endRad),
            clockwise: false
        )
        path.closeSubpath()
        return path
    }
}

/// Unified intact droplet shown when a transfer completes (`done` state, ADR 0030):
/// (`M56.00 13.00L80.75 37.75A35.00 35.00 0 1 1 31.25 37.75Z`).
public struct BeamDropSolidShape: Shape {
    public init() {}

    nonisolated public func path(in rect: CGRect) -> Path {
        let side = min(rect.width, rect.height)
        let scale = side / 112.0
        let ox = rect.minX + (rect.width - side) * 0.5
        let oy = rect.minY + (rect.height - side) * 0.5

        let center = CGPoint(x: ox + 56.0 * scale, y: oy + 62.5 * scale)
        let radius = 35.0 * scale

        var path = Path()
        path.move(to: CGPoint(x: ox + 56.0 * scale, y: oy + 13.0 * scale))
        path.addLine(to: CGPoint(x: ox + 80.75 * scale, y: oy + 37.75 * scale))
        // 270-degree major arc sweeping visually clockwise from -45 deg through
        // right, bottom, and left to 225 deg.
        path.addArc(
            center: center,
            radius: radius,
            startAngle: .degrees(-45.0),
            endAngle: .degrees(225.0),
            clockwise: false
        )
        path.closeSubpath()
        return path
    }
}

/// Centred inverse check-mark stroke overlaid on the unified droplet in the `done` state
/// (`M41 63L52 74L72 52` on a 112x112 canvas).
private struct BeamDropDoneCheckShape: Shape {
    nonisolated func path(in rect: CGRect) -> Path {
        let side = min(rect.width, rect.height)
        let scale = side / 112.0
        let ox = rect.minX + (rect.width - side) * 0.5
        let oy = rect.minY + (rect.height - side) * 0.5

        var path = Path()
        path.move(to: CGPoint(x: ox + 41.0 * scale, y: oy + 63.0 * scale))
        path.addLine(to: CGPoint(x: ox + 52.0 * scale, y: oy + 74.0 * scale))
        path.addLine(to: CGPoint(x: ox + 72.0 * scale, y: oy + 52.0 * scale))
        return path
    }
}

/// Visual state of the Monochrome Ink Beam Drop brand mark (ADR 0030).
public enum BeamDropMarkState: Equatable, Sendable {
    case resting
    case active
    case completed
}

/// Renders the canonical TotalDrop Monochrome Ink Beam Drop mark (ADR 0030):
/// - Flat Obsidian Ink (`#14161D`) on light backgrounds, Chalk White (`#F2F4F8`)
///   on dark backgrounds, zero shadows/gradients/blur
/// - Never mirrored in right-to-left locales (`ar`, `fa`, `he`, `ur`)
/// - Never rotates; when `.active` (and Reduce Motion is off), breathes its two
///   halves diagonally across the 45-degree beam on the 2.4 s Beam Pulse loop
/// - Unites into the intact droplet with a centred inverse check when `.completed`.
public struct BeamDropMarkView: View {
    public let state: BeamDropMarkState
    public let size: CGFloat

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var motionStartDate: Date = .now

    public init(state: BeamDropMarkState = .resting, size: CGFloat = 28) {
        self.state = state
        self.size = max(16, size)
    }

    private var markColor: Color {
        if colorScheme == .dark {
            return Color(red: 0xF2 / 255.0, green: 0xF4 / 255.0, blue: 0xF8 / 255.0)
        }
        return Color(red: 0x14 / 255.0, green: 0x16 / 255.0, blue: 0x1D / 255.0)
    }

    private var doneCheckColor: Color {
        if colorScheme == .dark {
            return Color(red: 0x14 / 255.0, green: 0x16 / 255.0, blue: 0x1D / 255.0)
        }
        return Color(red: 0xF2 / 255.0, green: 0xF4 / 255.0, blue: 0xF8 / 255.0)
    }

    private var isAnimating: Bool {
        state == .active && !reduceMotion
    }

    public var body: some View {
        TimelineView(.animation(paused: !isAnimating)) { context in
            let elapsed = isAnimating ? context.date.timeIntervalSince(motionStartDate) : 0.0
            let offsetUnits = BeamDropMotionCurve.beamOffset(
                elapsed: elapsed,
                active: state == .active,
                reduceMotion: reduceMotion
            )
            let shift = CGFloat(offsetUnits) * (size / 112.0)

            ZStack {
                if state == .completed {
                    BeamDropSolidShape()
                        .fill(markColor)
                    BeamDropDoneCheckShape()
                        .stroke(
                            doneCheckColor,
                            style: StrokeStyle(
                                lineWidth: size * (9.0 / 112.0),
                                lineCap: .round,
                                lineJoin: .round
                            )
                        )
                } else {
                    BeamDropUpperHalfShape()
                        .fill(markColor)
                        .offset(x: -shift, y: -shift)
                    BeamDropLowerHalfShape()
                        .fill(markColor)
                        .offset(x: shift, y: shift)
                }
            }
            .frame(width: size, height: size)
        }
        .environment(\.layoutDirection, .leftToRight)
        .onChange(of: state) { _, newState in
            if newState == .active {
                motionStartDate = .now
            }
        }
        .accessibilityHidden(true)
    }
}
