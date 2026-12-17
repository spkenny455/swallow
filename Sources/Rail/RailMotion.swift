import CoreGraphics
import Foundation

/// Screen-space edges let the rail change direction or size without moving its anchor.
struct RailMotion {
    struct Axis {
        var position: CGFloat
        var velocity: CGFloat = 0

        func moving(to target: CGFloat, elapsed t: Double, opening: Bool, horizontal: Bool) -> Axis {
            let delta = position - target
            if !opening {
                // Fold vertically a little ahead of the sides. End at rest.
                let duration = horizontal ? 0.25 : 0.22
                let u = min(1, t / duration)
                let v = velocity * duration * exp(-30*t)
                return Axis(position: target + (1-u)*(1-u)*(delta*(1+2*u) + v*u),
                            velocity: (1-u)*(v*(1-3*u - 30*t*(1-u)) - 6*u*delta) / duration)
            }

            // Closed form of a damped spring, sampled at the next display refresh.
            // Width leads height. No numerical integration or catch-up after dropped frames.
            let decay = horizontal ? 26.0 : 23.0
            let rate = horizontal ? 13.0 : 9.3
            let phase = rate*t
            let b = (velocity + decay*delta) / rate
            let envelope = exp(-decay*t)
            let offset = envelope*(delta*cos(phase) + b*sin(phase))
            return Axis(position: target + offset,
                        velocity: envelope*rate*(b*cos(phase) - delta*sin(phase)) - decay*offset)
        }
    }

    struct Pose {
        var left, right, bottom, top: Axis

        init(_ frame: CGRect) {
            left = Axis(position:frame.minX)
            right = Axis(position:frame.maxX)
            bottom = Axis(position:frame.minY)
            top = Axis(position:frame.maxY)
        }

        var frame: CGRect {
            CGRect(x:left.position, y:bottom.position, width:right.position-left.position,
                   height:top.position-bottom.position)
        }
    }

    let start: Pose
    let target: CGRect
    let opening: Bool
    var duration: TimeInterval { opening ? 0.32 : 0.25 }

    func sample(_ elapsed: TimeInterval) -> Pose {
        if elapsed <= 0 { return start }
        if elapsed >= duration { return Pose(target) }
        var result = start
        result.left = start.left.moving(to:target.minX,elapsed:elapsed,opening:opening,horizontal:true)
        result.right = start.right.moving(to:target.maxX,elapsed:elapsed,opening:opening,horizontal:true)
        result.bottom = start.bottom.moving(to:target.minY,elapsed:elapsed,opening:opening,horizontal:false)
        result.top = start.top.moving(to:target.maxY,elapsed:elapsed,opening:opening,horizontal:false)
        return result
    }
}
