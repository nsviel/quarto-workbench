import QtQuick

// Navigation state over any FileProvider: history, order, filter, selection and favorites.
// It never touches files.
QtObject {
    id: navigation

    required property FileProvider provider
    property var back: []
    property var forward: []
    property FilePreferences preferences: FilePreferences {}
    readonly property string sortKey: preferences.sortKey
    readonly property bool sortReversed: preferences.sortReversed
    readonly property bool showHidden: preferences.showHidden
    readonly property var favorites: preferences.favorites      // Locations added by the user.
    property string filter: ""
    property string error: ""

    property var selected: ({})             // id -> true
    property int current: -1                // Keyboard cursor in `visible`.
    property int anchor: -1
    property string step: ""                // History move waiting for the provider.

    // Each step is redone only when what it depends on changes: reversing or showing the
    // hidden files does not sort again.
    readonly property var ordered: order(provider.entries, sortKey)
    readonly property var arranged: sortReversed ? reverse(ordered) : ordered
    readonly property var sorted: showHidden ? arranged
        : arranged.filter(entry => !entry.name.startsWith("."))
    readonly property var visible: filter === "" ? sorted
        : sorted.filter(entry => entry.name.toLowerCase().includes(filter.toLowerCase()))
    readonly property var selection: visible.filter(entry => selected[entry.id] === true)
    // Of the selection, else of the folder as listed, whatever the filter.
    readonly property var stats: measure(selection.length ? selection : sorted)
    readonly property var places: provider.places.concat(favorites
        .filter(location => !provider.places.some(place => place.location === location))
        .map(location => ({ label: provider.labelOf(location), location: location, user: true })))
    readonly property bool isFavorite: favorites.includes(provider.location)

    // Keep the cursor on the same entry when the listing changes under it.
    property string currentId: ""
    onVisibleChanged: {
        const index = visible.findIndex(entry => entry.id === currentId);
        current = index >= 0 ? index : visible.length ? Math.max(0, Math.min(current, visible.length - 1)) : -1;
        anchor = current;
    }
    onCurrentChanged: if (current >= 0 && current < visible.length) currentId = visible[current].id

    // Ascending, folders first.
    function order(entries, key) {
        const folders = [], files = [];
        for (const entry of entries) {
            // Digits are padded so that "file 2" comes before "file 10".
            (entry.dir ? folders : files).push({ entry: entry, name: entry.name.toLowerCase()
                .replace(/\d+/g, digits => digits.padStart(12, "0")),
                value: key === "size" ? entry.size : key === "modified" ? Number(entry.modified || 0) : 0 });
        }
        const compare = (left, right) => left.value - right.value
            || (left.name < right.name ? -1 : left.name > right.name ? 1 : 0);
        return mergeSort(folders, compare).concat(mergeSort(files, compare)).map(row => row.entry);
    }

    // Not Array.sort: the one of this engine turns quadratic on some orders a folder is
    // listed in, 20 s instead of 0.3 s for 100 000 entries.
    function mergeSort(rows, compare) {
        let from = rows, to = new Array(rows.length);
        for (let width = 1; width < rows.length; width *= 2) {
            for (let low = 0; low < rows.length; low += 2 * width) {
                const middle = Math.min(low + width, rows.length), high = Math.min(low + 2 * width, rows.length);
                let at = low, left = low, right = middle;
                while (left < middle && right < high)
                    to[at++] = compare(from[left], from[right]) <= 0 ? from[left++] : from[right++];
                while (left < middle)
                    to[at++] = from[left++];
                while (right < high)
                    to[at++] = from[right++];
            }
            [from, to] = [to, from];
        }
        return from;
    }

    // Folders stay first.
    function reverse(entries) {
        let folders = 0;
        while (folders < entries.length && entries[folders].dir)
            folders++;
        return entries.slice(0, folders).reverse().concat(entries.slice(folders).reverse());
    }

    // Only what the listing already tells: folders, broken links and unknown sizes (-1) are
    // left out, which makes the total partial; size is -1 when nothing is known.
    function measure(entries) {
        let size = 0, known = 0;
        for (const entry of entries) {
            if (!entry.dir && entry.link !== "broken" && entry.size >= 0) {
                size += entry.size;
                known++;
            }
        }
        return { count: entries.length, size: known ? size : -1, partial: known < entries.length };
    }

    function sortBy(key) {
        preferences.save({ sortReversed: sortKey === key && !sortReversed, sortKey: key });
    }
    function toggleHidden() { preferences.save({ showHidden: !showHidden }); }

    function go(location) {
        step = "go";
        provider.go(location);
    }
    function goBack() {
        if (!back.length)
            return;
        step = "back";
        provider.go(back[back.length - 1]);
    }
    function goForward() {
        if (!forward.length)
            return;
        step = "forward";
        provider.go(forward[forward.length - 1]);
    }
    function cancel() {
        step = "";
        provider.cancel();
        // Cancelled while restoring the last location: show something.
        if (provider.location === "")
            provider.go(provider.home);
    }
    function up() {
        const parent = provider.parentOf(provider.location);
        if (parent !== provider.location)
            go(parent);
    }

    property string previous: ""
    function arrived(location) {
        error = "";
        const from = previous;
        previous = location;
        const move = step;
        step = "";
        if (from === location || from === "" || move === "")
            return;
        if (move === "back") {
            back = back.slice(0, -1);
            forward = forward.concat([from]);
        } else if (move === "forward") {
            forward = forward.slice(0, -1);
            back = back.concat([from]);
        } else {
            back = back.concat([from]).slice(-50);
            forward = [];
        }
        filter = "";
        clearSelection();
        currentId = "";
        current = visible.length ? 0 : -1;
        anchor = current;
    }

    function failed(location, message) {
        step = "";
        error = provider.labelOf(location) + ": " + message;
        // The current folder is gone: climb until one can be read.
        if (location === provider.location || provider.location === "") {
            const parent = provider.parentOf(location);
            if (parent !== location)
                provider.go(parent);
            else if (provider.location === "" && provider.home !== location)
                provider.go(provider.home);
        }
    }

    // A name removed then created again is another file: it does not come back selected.
    function prune() {
        const chosen = Object.keys(selected);
        if (!chosen.length || provider.loading)
            return;
        // A plain object: Set and Map search linearly in this engine.
        const listed = Object.create(null);
        for (const entry of provider.entries)
            listed[entry.id] = true;
        if (chosen.every(id => listed[id] === true))
            return;
        const next = {};
        for (const id of chosen) {
            if (listed[id] === true)
                next[id] = true;
        }
        selected = next;
    }

    property Connections arrivals: Connections {
        target: navigation.provider
        function onEntriesChanged() { navigation.prune(); }
        function onArrived(location) { navigation.arrived(location); }
        function onFailed(location, message) { navigation.failed(location, message); }
    }

    // `extend` selects from the anchor (Shift), `toggle` adds or removes one (Ctrl).
    function select(index, extend, toggle) {
        if (index < 0 || index >= visible.length)
            return;
        let next = toggle ? Object.assign({}, selected) : {};
        if (extend && anchor >= 0) {
            for (let row = Math.min(anchor, index); row <= Math.max(anchor, index); row++)
                next[visible[row].id] = true;
        } else {
            anchor = index;
            const id = visible[index].id;
            if (toggle && next[id])
                delete next[id];
            else
                next[id] = true;
        }
        current = index;
        selected = next;
    }
    function move(delta, extend, keep) {
        if (!visible.length)
            return;
        const index = Math.max(0, Math.min(visible.length - 1, current + delta));
        if (keep)
            current = index;
        else
            select(index, extend, false);
    }
    function selectAll() {
        const next = {};
        for (const entry of visible)
            next[entry.id] = true;
        selected = next;
    }
    function clearSelection() { selected = {}; }
    function selectedIds() { return selection.map(entry => entry.id); }

    // Enter a folder, or open the selected files with their application.
    function activate(index) {
        const entry = visible[index];
        if (!entry || entry.link === "broken")
            return;
        if (entry.dir || entry.container) {
            go(entry.id);
            return;
        }
        if (!provider.canOpen)
            return;
        const files = selected[entry.id] ? selection.filter(item => !item.dir && !item.container && item.link !== "broken") : [entry];
        provider.open(files.map(item => item.id));
    }

    function toggleFavorite() {
        if (!provider.canFavorite)
            return;
        const location = provider.location;
        preferences.save({ favorites: isFavorite ? favorites.filter(item => item !== location)
            : favorites.concat([location]) });
    }
}
