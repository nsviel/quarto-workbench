.pragma library

// Qt angles are in eighths of a degree. Scrolling keeps each view's existing gain.
const notch = 120;
const scrollGain = 0.65;

function input(event) {
    const pixels = event.pixelDelta;
    const angles = event.angleDelta;
    const phase = event.phase ?? Qt.NoScrollPhase;
    return {
        pixels, angles, phase,
        hasPixels: !!(pixels.x || pixels.y),
        phased: phase !== Qt.NoScrollPhase,
        begins: phase === Qt.ScrollBegin,
        ends: phase === Qt.ScrollEnd,
        momentum: phase === Qt.ScrollMomentum,
        device: event.device?.type,
        modifiers: event.modifiers
    };
}

function distance(input, angleGain = scrollGain) {
    return input.hasPixels ? input.pixels
        : {x: input.angles.x * angleGain, y: input.angles.y * angleGain};
}

function vertical(delta) {
    return Math.abs(delta.y) > Math.abs(delta.x) ? delta.y : 0;
}

// A reversal discards travel in the old direction. Only input can cross a threshold.
function accumulate(remainder, delta, threshold) {
    const travel = (remainder * delta < 0 ? 0 : remainder) + delta;
    const steps = Math.trunc(travel / threshold);
    return {steps, remainder: travel - steps * threshold};
}

function trace(surface, input, result) {
    console.info("qwb-wheel", JSON.stringify(Object.assign({
        time: Date.now(), surface, device: input.device ?? null,
        phase: input.phase, modifiers: input.modifiers,
        angle: [input.angles.x, input.angles.y], pixel: [input.pixels.x, input.pixels.y]
    }, result)));
}
