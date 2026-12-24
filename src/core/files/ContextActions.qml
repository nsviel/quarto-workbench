import QtQuick
import "../ui/FileTypes.js" as Types

// The actions the contextual menu adds to the operations of the provider. Each entry of `list`
// says where it shows; adding one takes no change to the browser.
//   on       natures it applies to: "blank" (the current folder), "folder", "file"
//   several  whether it takes more than one entry
//   tool     program the provider must have found (provider.tools)
//   path     "disk": a path of this computer; "text": a path worth copying
//   accepts  optional test of each entry
//   request  what files.py is asked to do with the paths
//   group    "open" or "clipboard": where the menu puts it
QtObject {
    property var list: [
        { text: "Open in terminal", glyph: "󰆍", group: "open", on: ["blank", "folder"],
            tool: "terminal", path: "disk",
            request: paths => ({ op: "terminal", target: paths[0] }) },
        { text: "Open in Zed", glyph: "󰅩", group: "open", on: ["blank", "folder", "file"], several: true,
            tool: "editor", path: "disk", accepts: entry => entry.dir || editable(entry),
            request: paths => ({ op: "editor", sources: paths }) },
        { text: "Copy path", glyph: "󰌷", group: "clipboard", on: ["blank", "folder", "file"], several: true,
            tool: "clipboard", path: "text",
            request: paths => ({ op: "text", lines: paths }) }
    ]

    // Whether a text editor makes something of the file; an unknown type is given the benefit.
    function editable(entry) {
        const binary = ["archive", "pdf", "spreadsheet", "data", "presentation", "image", "audio",
            "video", "executable"];
        return !binary.includes(Types.typeOf(entry.name, entry.mime, "file")) && !/\.(docx?|odt)$/i.test(entry.name);
    }

    // Menu entries for the selected `entries`, or for the current folder when there are none.
    function offered(provider, entries) {
        const natures = entries.length ? entries.map(entry => entry.dir ? "folder" : "file") : ["blank"];
        const targets = entries.length ? entries.map(entry => entry.id) : [provider.location];
        const result = [];
        for (const action of list) {
            if (provider.tools[action.tool] !== true || !natures.every(nature => action.on.includes(nature))
                    || entries.length > 1 && !action.several)
                continue;
            // A broken link has a path to copy, but nothing to open.
            if (action.path === "disk" && entries.some(entry => entry.link === "broken"))
                continue;
            if (action.accepts && !entries.every(entry => action.accepts(entry)))
                continue;
            const paths = targets.map(target => action.path === "disk"
                ? provider.diskPath(target) : provider.pathText(target));
            if (paths.some(path => path === ""))
                continue;
            result.push({ text: action.text, glyph: action.glyph, group: action.group,
                run: () => provider.jobs.start(action.request(paths), "", false) });
        }
        return result;
    }
}
