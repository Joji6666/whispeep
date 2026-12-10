import SwiftUI

// MARK: - 병아리 도형

/// Flat chick silhouette: a dome that ends in a torn, zig-zag edge.
struct ChickBodyShape: Shape {
    func path(in rect: CGRect) -> Path {
        func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: rect.minX + x * rect.width, y: rect.minY + y * rect.height)
        }

        var path = Path()
        path.move(to: p(0.03, 0.70))
        path.addCurve(to: p(0.50, 0.02), control1: p(0.03, 0.22), control2: p(0.22, 0.02))
        path.addCurve(to: p(0.97, 0.70), control1: p(0.78, 0.02), control2: p(0.97, 0.22))
        // Torn bottom edge, right to left.
        path.addLine(to: p(0.88, 0.84))
        path.addLine(to: p(0.80, 0.66))
        path.addLine(to: p(0.67, 0.92))
        path.addLine(to: p(0.56, 0.67))
        path.addLine(to: p(0.44, 0.96))
        path.addLine(to: p(0.33, 0.67))
        path.addLine(to: p(0.21, 0.91))
        path.addLine(to: p(0.12, 0.66))
        path.closeSubpath()
        return path
    }
}

/// Rounded triangle pointing down.
struct ChickBeakShape: Shape {
    func path(in rect: CGRect) -> Path {
        let w = rect.width
        let h = rect.height
        var path = Path()
        path.move(to: CGPoint(x: rect.minX + w * 0.10, y: rect.minY + h * 0.26))
        path.addQuadCurve(
            to: CGPoint(x: rect.maxX - w * 0.10, y: rect.minY + h * 0.26),
            control: CGPoint(x: rect.midX, y: rect.minY - h * 0.12)
        )
        path.addQuadCurve(
            to: CGPoint(x: rect.midX, y: rect.maxY),
            control: CGPoint(x: rect.maxX + w * 0.02, y: rect.maxY - h * 0.12)
        )
        path.addQuadCurve(
            to: CGPoint(x: rect.minX + w * 0.10, y: rect.minY + h * 0.26),
            control: CGPoint(x: rect.minX - w * 0.02, y: rect.maxY - h * 0.12)
        )
        path.closeSubpath()
        return path
    }
}

// 앱(`ChickListener`)과 위젯 확장이 **각자 컴파일**해 함께 쓴다. 순수 기하라
// 색에 의존하지 않는다 — 색은 쓰는 쪽에서 입힌다.
