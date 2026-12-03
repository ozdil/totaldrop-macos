// SPDX-FileCopyrightText: 2026 The TotalDrop Contributors
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import SwiftUI

/// Pure-Swift timing and cubic-bezier evaluator for the canonical Kose mark motion
/// (`docs/tasarim.md` / ADR 0012):
/// - 3.2 second endless cycle divided into four 0.8 second quarters
/// - Each quarter turns 90 degrees clockwise over 0.6 seconds on
///   `cubic-bezier(0.65, 0, 0.35, 1)`, followed by a 0.2 second pause
/// - Strictly stationary (`0.0` degrees) when idle or when Reduce Motion is enabled.
public enum KoseMotionCurve: Sendable {
    public static let cycleDuration: Double = 3.2
    public static let quarterDuration: Double = 0.8
    public static let turnDuration: Double = 0.6
    public static let p1x: Double = 0.65
    public static let p1y: Double = 0.0
    public static let p2x: Double = 0.35
    public static let p2y: Double = 1.0

    /// Evaluates the CSS easing curve `cubic-bezier(0.65, 0, 0.35, 1)` for `x` in `[0, 1]`.
    public static func easeInOutQuarter(_ x: Double) -> Double {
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

    /// Computes clockwise rotation angle in degrees `[0, 360)` at `elapsed` seconds.
    public static func rotationDegrees(
        elapsed: Double,
        active: Bool,
        reduceMotion: Bool
    ) -> Double {
        guard active, !reduceMotion else { return 0.0 }
        let mod = elapsed.truncatingRemainder(dividingBy: cycleDuration)
        let normalized = mod < 0.0 ? mod + cycleDuration : mod
        let quarterIndex = min(3, max(0, Int(floor(normalized / quarterDuration))))
        let localTime = normalized - Double(quarterIndex) * quarterDuration
        let fraction = localTime >= turnDuration
            ? 1.0
            : easeInOutQuarter(localTime / turnDuration)
        let rawDegrees = (Double(quarterIndex) + fraction) * 90.0
        let wrapped = rawDegrees.truncatingRemainder(dividingBy: 360.0)
        return wrapped < 0.0 ? wrapped + 360.0 : wrapped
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

/// Canonical Kose silhouette (`M55 15H97V57A42 42 0 1 1 55 15Z` on a 112x112 canvas).
public struct KoseMarkShape: Shape {
    public init() {}

    nonisolated public func path(in rect: CGRect) -> Path {
        let side = min(rect.width, rect.height)
        let scale = side / 112.0
        let ox = rect.minX + (rect.width - side) * 0.5
        let oy = rect.minY + (rect.height - side) * 0.5

        let center = CGPoint(x: ox + 55.0 * scale, y: oy + 57.0 * scale)
        let radius = 42.0 * scale

        var path = Path()
        path.move(to: CGPoint(x: ox + 55.0 * scale, y: oy + 15.0 * scale))
        path.addLine(to: CGPoint(x: ox + 97.0 * scale, y: oy + 15.0 * scale))
        path.addLine(to: CGPoint(x: ox + 97.0 * scale, y: oy + 57.0 * scale))
        // In y-down SwiftUI coordinates, clockwise: false sweeps visually clockwise
        // from 0 deg (right) -> 90 deg (bottom) -> 180 deg (left) -> 270 deg (top).
        path.addArc(
            center: center,
            radius: radius,
            startAngle: .degrees(0),
            endAngle: .degrees(270),
            clockwise: false
        )
        path.closeSubpath()
        return path
    }
}

/// Resting check-mark stroke overlaid on the Kose circle for completed transfers.
private struct KoseDoneCheckShape: Shape {
    func path(in rect: CGRect) -> Path {
        let side = min(rect.width, rect.height)
        let scale = side / 112.0
        let ox = rect.minX + (rect.width - side) * 0.5
        let oy = rect.minY + (rect.height - side) * 0.5

        var path = Path()
        path.move(to: CGPoint(x: ox + 37.0 * scale, y: oy + 58.0 * scale))
        path.addLine(to: CGPoint(x: ox + 50.0 * scale, y: oy + 71.0 * scale))
        path.addLine(to: CGPoint(x: ox + 76.0 * scale, y: oy + 45.0 * scale))
        return path
    }
}

/// Visual state of the Kose brand mark (`docs/tasarim.md` section 2).
public enum KoseMarkState: Equatable, Sendable {
    case resting
    case active
    case completed
}

/// Renders the canonical TotalDrop Kose mark:
/// - Flat single brand violet (`#6D4AE0` light, `#A68BFF` dark), no shadow/gradient/outline
/// - Never mirrored in right-to-left locales (`ar`, `fa`, `he`, `ur`)
/// - Smoothly rotates quarter-by-quarter around `(55, 57)` when `.active`
///   unless macOS Reduce Motion is enabled.
public struct KoseMarkView: View {
    public let state: KoseMarkState
    public let size: CGFloat

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var motionStartDate: Date = .now

    public init(state: KoseMarkState = .resting, size: CGFloat = 28) {
        self.state = state
        self.size = max(16, size)
    }

    private var markColor: Color {
        if colorScheme == .dark {
            return Color(red: 0xA6 / 255.0, green: 0x8B / 255.0, blue: 0xFF / 255.0)
        }
        return Color(red: 0x6D / 255.0, green: 0x4A / 255.0, blue: 0xE0 / 255.0)
    }

    private var doneCheckColor: Color {
        if colorScheme == .dark {
            return Color(red: 0x14 / 255.0, green: 0x12 / 255.0, blue: 0x1C / 255.0)
        }
        return Color(red: 0xF4 / 255.0, green: 0xF2 / 255.0, blue: 0xFB / 255.0)
    }

    private var isAnimating: Bool {
        state == .active && !reduceMotion
    }

    public var body: some View {
        TimelineView(.animation(paused: !isAnimating)) { context in
            let elapsed = isAnimating ? context.date.timeIntervalSince(motionStartDate) : 0.0
            let degrees = KoseMotionCurve.rotationDegrees(
                elapsed: elapsed,
                active: state == .active,
                reduceMotion: reduceMotion
            )
            ZStack {
                KoseMarkShape()
                    .fill(markColor)
                    .rotationEffect(
                        .degrees(degrees),
                        anchor: UnitPoint(x: 55.0 / 112.0, y: 57.0 / 112.0)
                    )

                if state == .completed {
                    KoseDoneCheckShape()
                        .stroke(
                            doneCheckColor,
                            style: StrokeStyle(
                                lineWidth: size * (9.0 / 112.0),
                                lineCap: .round,
                                lineJoin: .round
                            )
                        )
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
