.pragma library

// CSS colour values as written: #RGB[A], #RRGGBB[AA], rgb[a]() and hsl[a](). A value is read as
// {r, g, b, a} between 0 and 1, and written back in the notation it came from: what did not change
// keeps its own characters.

const NUMBER = /^([-+]?(?:\d*\.)?\d+)(%|deg|turn|rad)?$/i;

function clamp(value) {
    return Math.max(0, Math.min(1, value));
}

function functional(text) {
    const found = /^(rgba?|hsla?)(\(\s*)(.*?)(\s*\))$/i.exec(text);
    if (!found)
        return null;
    // Odd entries are the separators.
    const parts = found[3].split(/(\s*[,\/]\s*|\s+)/);
    const values = parts.filter((part, index) => index % 2 === 0).map(part => NUMBER.exec(part));
    if (values.length < 3 || values.length > 4 || values.some(value => !value))
        return null;
    return {name: found[1], open: found[2], parts, values, close: found[4]};
}

function degrees(value) {
    const unit = (value[2] || "").toLowerCase();
    const turns = Number(value[1]) * (unit === "turn" ? 360 : unit === "rad" ? 180 / Math.PI : 1);
    return ((turns % 360) + 360) % 360;
}

function share(value, full) {
    return clamp(Number(value[1]) / (value[2] === "%" ? 100 : full));
}

function hslToRgb(h, s, l) {
    const channel = n => {
        const k = (n + h / 30) % 12;
        return l - s * Math.min(l, 1 - l) * Math.max(-1, Math.min(k - 3, 9 - k, 1));
    };
    return {r: channel(0), g: channel(8), b: channel(4)};
}

function hueOf(r, g, b) {
    const high = Math.max(r, g, b);
    const range = high - Math.min(r, g, b);
    if (!range)
        return 0;
    const at = high === r ? (g - b) / range : high === g ? (b - r) / range + 2 : (r - g) / range + 4;
    return (at * 60 + 360) % 360;
}

function rgbToHsl(r, g, b) {
    const high = Math.max(r, g, b);
    const low = Math.min(r, g, b);
    const l = (high + low) / 2;
    const s = high === low ? 0 : (high - low) / (1 - Math.abs(2 * l - 1));
    return {h: hueOf(r, g, b), s: clamp(s), l};
}

function rgbToHsv(r, g, b) {
    const high = Math.max(r, g, b);
    return {h: hueOf(r, g, b), s: high ? (high - Math.min(r, g, b)) / high : 0, v: high};
}

function hsvToRgb(h, s, v) {
    const channel = n => {
        const k = (n + h / 60) % 6;
        return v - v * s * Math.max(0, Math.min(k, 4 - k, 1));
    };
    return {r: channel(5), g: channel(3), b: channel(1)};
}

function parse(text) {
    const hex = /^#([0-9a-f]{3,4}|[0-9a-f]{6}|[0-9a-f]{8})$/i.exec(text);
    if (hex) {
        const digits = hex[1].length < 6 ? hex[1].replace(/./g, "$&$&") : hex[1];
        const byte = at => parseInt(digits.slice(at, at + 2), 16) / 255;
        return {r: byte(0), g: byte(2), b: byte(4), a: digits.length === 8 ? byte(6) : 1};
    }
    const call = functional(text);
    if (!call)
        return null;
    const [first, second, third, fourth] = call.values;
    const rgb = call.name[0].toLowerCase() === "h"
        ? hslToRgb(degrees(first), share(second, 100), share(third, 100))
        : {r: share(first, 255), g: share(second, 255), b: share(third, 255)};
    return Object.assign(rgb, {a: fourth ? share(fourth, 1) : 1});
}

function byte(value) {
    return Math.round(clamp(value) * 255);
}

function rounded(value, digits) {
    return String(Number(value.toFixed(digits)));
}

function same(first, second) {
    return ["r", "g", "b", "a"].every(key => byte(first[key]) === byte(second[key]));
}

function formatHex(color, model) {
    const written = model.slice(1);
    const short = written.length < 6;
    let pairs = [color.r, color.g, color.b].map(value => byte(value).toString(16).padStart(2, "0"));
    if (written.length === 4 || written.length === 8 || byte(color.a) < 255)
        pairs.push(byte(color.a).toString(16).padStart(2, "0"));
    let digits = short && pairs.every(pair => pair[0] === pair[1])
        ? pairs.map(pair => pair[0]).join("") : pairs.join("");
    if (/[A-F]/.test(written) && !/[a-f]/.test(written))
        digits = digits.toUpperCase();
    return "#" + digits;
}

// `color` in the notation of `model`.
function format(color, model) {
    const before = parse(model);
    if (!before)
        return formatHex(color, "#000000");
    if (same(color, before))
        return model;
    if (model[0] === "#")
        return formatHex(color, model);
    const call = functional(model);
    const parts = call.parts.slice();
    const hsl = call.name[0].toLowerCase() === "h";
    const opaqueChanged = ["r", "g", "b"].some(key => byte(color[key]) !== byte(before[key]));
    if (opaqueChanged && hsl) {
        const value = rgbToHsl(color.r, color.g, color.b);
        const unit = call.values[0][2] || "";
        const turns = unit.toLowerCase() === "turn" ? 360 : unit.toLowerCase() === "rad" ? 180 / Math.PI : 1;
        parts[0] = rounded(value.h / turns, turns === 1 ? 0 : 3) + unit;
        parts[2] = rounded(value.s * 100, 0) + (call.values[1][2] || "");
        parts[4] = rounded(value.l * 100, 0) + (call.values[2][2] || "");
    } else if (opaqueChanged) {
        [color.r, color.g, color.b].forEach((value, index) => {
            parts[index * 2] = call.values[index][2] === "%" ? rounded(value * 100, 0) + "%" : String(byte(value));
        });
    }
    let name = call.name;
    if (byte(color.a) !== byte(before.a)) {
        const percent = call.values[3]?.[2] === "%";
        const alpha = percent ? rounded(color.a * 100, 0) + "%" : rounded(color.a, 2);
        if (call.values.length === 4) {
            parts[6] = alpha;
        } else {
            const comma = (parts[1] || "").includes(",");
            parts.push(comma ? parts[1] : " / ", alpha);
            // The comma form names its alpha.
            if (comma && name.length === 3)
                name += name === name.toUpperCase() ? "A" : "a";
        }
    }
    return name + call.open + parts.join("") + call.close;
}
