pragma ComponentBehavior: Bound

import QtQuick

NumberAnimation {
    id: motion

    // Velocity uses the same units as the animated property, per second.
    property real releaseVelocity: NaN
    property bool deliberate: false

    duration: 355
    easing.type: Easing.BezierSpline
    easing.bezierCurve: deliberate ? [0.38, 0, 0.25, 1, 1, 1]
        : [0.22, motion.entrySlope(), 0.26, 1, 1, 1]

    function entrySlope() {
        const distance = to - from;
        if (!Number.isFinite(releaseVelocity) || !Number.isFinite(distance) || distance === 0)
            return 0.42;
        return Math.max(0, Math.min(0.95, 0.22 * releaseVelocity * duration / 1000 / distance));
    }

    function project(position, velocity) {
        return position + velocity * duration / 2000;
    }

    function settle(position, destination, velocity = NaN) {
        stop();
        from = position;
        to = destination;
        releaseVelocity = velocity;
        start();
    }
}
