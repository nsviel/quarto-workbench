import QtQuick

// The preferences of one or several browsers, their only owner: a navigation reads them here
// and changes them through save(). Kept in memory unless a subclass stores them.
QtObject {
    id: preferences

    property string location: ""        // Last location shown.
    property var favorites: []
    property bool showHidden: false
    property string sortKey: "name"     // name | size | modified
    property bool sortReversed: false

    signal saved()

    function save(values) {
        let changed = false;
        for (const key in values) {
            if (JSON.stringify(preferences[key]) !== JSON.stringify(values[key])) {
                preferences[key] = values[key];
                changed = true;
            }
        }
        if (changed)
            saved();
    }
}
