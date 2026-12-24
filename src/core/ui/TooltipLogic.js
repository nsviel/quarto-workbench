.pragma library

// Pure helpers of StatusTooltip. Rectangles are { x, y, width, height } in the coordinates of the window.

function snap(value, ratio) {
    return ratio > 0 ? Math.round(value * ratio) / ratio : value;
}

function clamp(value, low, high) {
    return Math.max(low, Math.min(value, Math.max(low, high)));
}

function fitWidth(width, bound, margin) {
    return bound > 0 ? Math.min(width, Math.max(0, bound - 2 * margin)) : width;
}

// Places a popup of `size` next to `target`, inside `bounds`, without covering the target.
// Order of preference: above, below, right, left. When none of them fits entirely, the vertical side with the
// most room is used and the height is reduced to that room. The width is capped at the window margins.
// Positions are snapped to physical pixels.
// Without bounds (window size unknown), the popup is placed above the target.
function place(target, size, bounds, options) {
    const gap = options.gap ?? 4;
    const margin = options.margin ?? 6;
    const ratio = options.ratio ?? 1;
    const width = bounds.width > 0 ? bounds.width : Infinity;
    const height = bounds.height > 0 ? bounds.height : Infinity;
    const shownWidth = fitWidth(size.width, bounds.width, margin);
    const centerX = target.x + target.width / 2;
    const centerY = target.y + target.height / 2;
    const room = {
        above: target.y - gap - margin,
        below: height - margin - (target.y + target.height + gap),
        right: width - margin - (target.x + target.width + gap),
        left: target.x - gap - margin
    };
    const prefer = options.prefer === "below" ? ["below", "above", "right", "left"] : ["above", "below", "right", "left"];
    const fits = side => (side === "above" || side === "below" ? size.height : shownWidth) <= room[side];
    let side = prefer.find(fits);
    let shown = size.height;
    if (side === undefined) {
        side = room.above >= room.below ? "above" : "below";
        shown = Math.max(0, room[side]);
    }
    let x;
    let y;
    if (side === "above" || side === "below") {
        x = clamp(centerX - shownWidth / 2, margin, width - margin - shownWidth);
        y = side === "above" ? target.y - gap - shown : target.y + target.height + gap;
    } else {
        shown = Math.min(size.height, Math.max(0, height - 2 * margin));
        x = side === "right" ? target.x + target.width + gap : target.x - gap - shownWidth;
        y = clamp(centerY - shown / 2, margin, height - margin - shown);
    }
    return { x: snap(x, ratio), y: snap(y, ratio), width: shownWidth, height: shown, side: side };
}

// "24 s ago", "3 min ago", "5 h ago", "2 d ago". Negative or invalid ages read as "now".
function formatAge(milliseconds) {
    if (!(milliseconds > 0))
        return "now";
    const seconds = Math.round(milliseconds / 1000);
    if (seconds < 60)
        return seconds + " s ago";
    const minutes = Math.round(seconds / 60);
    if (minutes < 60)
        return minutes + " min ago";
    const hours = Math.round(minutes / 60);
    return hours < 48 ? hours + " h ago" : Math.round(hours / 24) + " d ago";
}
