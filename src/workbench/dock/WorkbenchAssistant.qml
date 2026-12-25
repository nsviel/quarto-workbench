pragma ComponentBehavior: Bound

import QtQuick
import "../../ui"
import "../Logic.js" as Logic
import "../../assistant"

// The session assistant applied to a part of the deck. Changes are proposed, reviewed, then applied
// through the same guarded write as typing.
AssistantPanel {
    id: root

    contextual: true
    tooltipsEnabled: false

    required property var app
    property string scope: "slide"
    property var target: null           // {doc, start, base, text} of the lines that may be replaced
    property var proposal: null

    newConversationVisible: false
    framed: false
    headerContent: Component {
        Item {
            id: scopes
            readonly property var choices: [{id: "slide", label: "Slide"}, {id: "selection", label: "Selection"},
                {id: "block", label: "Block"}, {id: "document", label: "Lecture"}]
            // Tabs where they can be read, a selector in a narrow column.
            readonly property bool narrow: width < 300
            implicitHeight: narrow ? selector.implicitHeight : tabs.implicitHeight

            PanelTabBar {
                id: tabs
                visible: !scopes.narrow
                width: parent.width
                background: null
                variant: PanelTab.Secondary
                Repeater {
                    model: scopes.choices
                    delegate: PanelTab {
                        required property var modelData
                        glyph: ""
                        text: modelData.label
                        selected: root.scope === modelData.id
                        onClicked: root.scope = modelData.id
                    }
                }
            }
            PreferenceChoice {
                id: selector
                visible: scopes.narrow
                anchors.right: parent.right
                anchors.verticalCenter: parent.verticalCenter
                width: Math.min(parent.width, implicitWidth)
                panelWidth: root.width
                Accessible.name: "Scope of the question"
                model: scopes.choices
                selectedValue: root.scope
                onActivated: root.scope = currentValue
            }
        }
    }

    onConversationReset: {
        target = null;
        proposal = null;
    }

    function bytes(text) {
        return unescape(encodeURIComponent(text)).length;
    }

    onRequested: (instruction, file, refs) => {
        root.proposal = null;
        root.app.assistantContext(root.scope, context => {
            if (!context) {
                root.complete("Select slides before asking.", true);
                return;
            }
            let source = context.text;
            let truncated = false;
            while (root.bytes(source) > 15000) {
                source = source.slice(0, Math.floor(source.length * 0.9));
                truncated = true;
            }
            const editable = context.editable && !truncated;
            // A selection inside lines is replaced there: the rest of those lines is kept around it.
            root.target = editable ? {doc: context.doc, start: context.start, base: context.base ?? context.text,
                prefix: context.prefix, suffix: context.suffix, title: context.title} : null;
            // One selected picture is shown to the model; the other resources are named.
            const pictures = context.resources.filter(name => /\.(png|jpe?g)$/i.test(name));
            const attached = String(file) || (pictures.length === 1
                ? "file://" + context.folder + "/" + pictures[0] : "");
            root.submit({
                version: 1, instruction, file: attached,
                context: {document: context.label, scope: context.title, source, truncated,
                    resources: context.resources.slice(0, 40),
                    blockDescriptions: context.blocks},
                instructions: "The context holds Quarto Reveal.js source (QMD). Keep its syntax, classes, "
                    + "shortcodes and block comments. " + (editable
                    ? "If asked to change the slides, return in replacement the complete new source of the "
                        + "given scope, otherwise an empty replacement."
                    : "Only answer: use an empty replacement."),
                schema: {type: "object",
                    properties: {answer: {type: "string"}, replacement: {type: "string"}},
                    required: ["answer", "replacement"], additionalProperties: false}
            });
        });
    }

    onReceived: result => {
        if (typeof result?.answer !== "string" || result.answer.length > 12000
                || typeof result.replacement !== "string" || result.replacement.length > 40000) {
            root.complete("The provider returned an invalid answer.", true);
            return;
        }
        let replacement = root.target ? result.replacement : "";
        if (replacement && !replacement.endsWith("\n"))
            replacement += "\n";
        if (replacement && root.target.prefix !== undefined)
            replacement = root.target.prefix + replacement.slice(0, -1) + root.target.suffix + "\n";
        root.proposal = replacement && replacement !== root.target.base
            ? Object.assign({text: replacement}, root.target) : null;
        root.complete(result.answer, false, !!root.proposal);
    }

    proposalContent: Component {
        Column {
            spacing: 4
            PopupActionButton {
                visible: root.proposal !== null
                text: "Review changes"
                onClicked: root.app.review(root.proposal, () => root.proposal = null)
            }
        }
    }
}
