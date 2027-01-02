.pragma library
.import QtQuick 6.0 as Quick

// Qt angles are in eighths of a degree. Scrolling keeps each view's existing gain.
const notch = 120;
const scrollGain = 0.65;

function input(event) {
    const pixels = event.pixelDelta;
    const angles = event.angleDelta;
    const phase = event.phase ?? Qt.NoScrollPhase;
    const device = event.device?.type;
    const phased = phase !== Qt.NoScrollPhase;
    // Some platforms also label unphased wheel packets as TouchPad.
    const touchpadGesture = phased && device === Quick.PointerDevice.TouchPad;
    const hasAngles = !!(angles.x || angles.y);
    // Prefer angles when the channels report the same motion, except in a phased touch gesture.
    return {
        pixels, angles, phase, device,
        usesPixels: (touchpadGesture || !hasAngles) && !!(pixels.x || pixels.y),
        angular: !touchpadGesture && hasAngles,
        phased,
        begins: phase === Qt.ScrollBegin,
        ends: phase === Qt.ScrollEnd,
        momentum: phase === Qt.ScrollMomentum,
        modifiers: event.modifiers
    };
}

function distance(input, angleGain = scrollGain) {
    return input.usesPixels ? input.pixels
        : {x: input.angles.x * angleGain, y: input.angles.y * angleGain};
}

function navigationDelta(input) {
    if (input.angular)
        return input.angles.y;
    const delta = input.usesPixels ? input.pixels : input.angles;
    if (Math.abs(delta.y) <= Math.abs(delta.x))
        return 0;
    // Keep gesture travel in angle units, using the existing 48 px threshold.
    return delta.y * (input.usesPixels ? notch / 48 : 1);
}

// A reversal discards travel in the old direction. Only input can cross a threshold.
function accumulate(remainder, delta) {
    const travel = (remainder * delta < 0 ? 0 : remainder) + delta;
    const steps = Math.trunc(travel / notch);
    return {steps, remainder: travel - steps * notch};
}

function trace(surface, input, result) {
    console.info("qwb-wheel", JSON.stringify(Object.assign({
        time: Date.now(), surface, device: input.device ?? null,
        phase: input.phase, modifiers: input.modifiers,
        angle: [input.angles.x, input.angles.y], pixel: [input.pixels.x, input.pixels.y]
    }, result)));
}
