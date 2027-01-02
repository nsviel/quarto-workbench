pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Controls as Controls
import QtQuick.Layouts
import "../../ui"
import "../../assistant"

// The session assistant applied to a part of the deck. Changes are proposed, reviewed, then applied
// through the same guarded write as typing.
AssistantPanel {
    id: root

    contextual: true
    contextAvailable: scopes.some(choice => choice.id === activeScope && choice.enabled)
    tooltipsEnabled: false

    required property var app
    required property var backend
    required property var modeHost
    required property var execution
    readonly property bool extensions: execution?.mode === "extensions"
    property bool started: false
    property string sessionProvider: ""
    assignedProvider: sessionProvider
    property string extensionFile: ""
    property var extensionFiles: []
    property string inventoryToken: ""
    property var pendingExtension: null
    property int requestSerial: 0

    function historyText(text) {
        // Runtime credentials never enter the state. Remove recognizable tokens
        // that were pasted or echoed in the conversation as well.
        return text.replace(/(\bBearer\s+)[A-Za-z0-9._~+\/=\-]{8,}/gi, "$1[redacted]")
            .replace(/\b(?:sk-(?:ant-|proj-)?|gh[pousr]_|github_pat_)[A-Za-z0-9_-]{20,}\b/g, "[redacted]")
            .replace(/(\b(?:access_token|refresh_token|api_key|client_secret)["']?\s*[:=]\s*["']?)[^\s"',;}\]]{8,}/gi,
                "$1[redacted]");
    }

    function snapshot() {
        const turns = snapshotTurns().map(turn => Object.assign(turn, {
            prompt: historyText(turn.prompt), reply: historyText(turn.reply), file: historyText(turn.file)
        }));
        return {key, provider: sessionProvider, scope, draft: historyText(draft), extensionFile, turns};
    }

    function restore(record) {
        sessionProvider = record.provider === "codex" || record.provider === "claude"
            ? record.provider : service.provider;
        scope = ["slide", "selection", "block", "document", "project"].includes(record.scope) ? record.scope : "slide";
        extensionFile = record.extensionFile || "";
        restoreDraft(record.draft || "");
        restoreTurns(Array.isArray(record.turns) ? record.turns : []);
        started = true;
        if (visible && extensions)
            listExtensionSources();
    }

    function listExtensionSources() {
        inventoryToken = modeHost.nextToken();
        backend.send("extension_source", {identity: execution.identity, token: inventoryToken});
    }

    onVisibleChanged: if (visible && started && extensions) listExtensionSources()

    Connections {
        target: root.service
        function onProviderChanged() {
            if (root.started && root.modeHost.assistant === root.key && root.visible)
                root.sessionProvider = root.service.provider;
        }
    }

    Connections {
        target: root.backend
        function onLost() {
            if (root.waiting && !root.ownsProvider)
                root.complete("The workspace service stopped while preparing the request.", true);
        }
        function onMessage(event) {
            if (!root.extensions)
                return;
            if (event.type === "extensionSourcesChanged" && event.identity === root.execution.identity && root.visible)
                root.listExtensionSources();
            if (event.type !== "extensionSource" || event.identity !== root.execution.identity)
                return;
            if (event.token === root.inventoryToken) {
                root.extensionFiles = event.files ?? [];
                if (!event.error && !event.truncated && root.extensionFile
                        && !root.extensionFiles.includes(root.extensionFile))
                    root.extensionFile = "";
                root.composerNotice = event.error || (event.truncated ? "Showing the first 500 source files." : "");
                return;
            }
            if (event.token !== root.pendingExtension?.token)
                return;
            const request = root.pendingExtension;
            root.pendingExtension = null;
            if (!root.waiting)
                return;
            if (event.error)
                root.complete(event.error, true);
            else
                root.submitExtension(request, event);
        }
    }
    property string scope: "slide"
    property var target: null           // {doc, start, base, text} of the lines that may be replaced
    property var proposal: null

    newConversationVisible: false
    framed: false
    readonly property var scopes: [
        {id: "slide", label: "Slide", glyph: "󰐨", color: Config.accent, enabled: app.assistantScopeAvailable("slide")},
        {id: "selection", label: "Selection", glyph: "󰒇", color: Config.stateGood, enabled: app.assistantScopeAvailable("selection")},
        {id: "block", label: "Block", glyph: "󰆧", color: Config.structureBlock, enabled: app.assistantScopeAvailable("block")},
        {id: "document", label: "Lecture", glyph: "󰈙", color: Config.accent, enabled: app.assistantScopeAvailable("document")},
        {id: "project", label: "Project", glyph: "󰉋", color: Config.archive, enabled: !!modeHost.contexts?.project},
        {id: "extensions", label: "Extensions", glyph: "󰘦", color: Config.code, enabled: modeHost.extensionsAvailable}
    ]
    readonly property string activeScope: extensions ? "extensions"
        : scopes.find(choice => choice.id === scope && choice.enabled)?.id
            ?? scopes.find(choice => choice.enabled && choice.id !== "extensions")?.id ?? "project"

    contextContent: Component {
        PopupActionButton {
            id: contextChoice
            compact: true
            quiet: true
            implicitWidth: chosen.implicitWidth + 2 * Config.controlSpacing
            buttonColor: contextMenu.opened ? Config.surfaceHover : "transparent"
            Accessible.name: "Assistant context"
            enabled: root.contextAvailable
            readonly property var selectedChoice: root.scopes.find(choice => choice.id === root.activeScope)
            onClicked: contextMenu.visible ? contextMenu.close() : contextMenu.open()

            contentItem: RowLayout {
                id: chosen
                spacing: Config.compactSpacing

                Caption {
                    objectName: "assistantContextGlyph"
                    text: contextChoice.selectedChoice?.glyph ?? ""
                    color: contextChoice.selectedChoice?.color ?? Config.textMuted
                    font.family: Config.iconFontFamily
                    font.pixelSize: Config.iconSize
                }

                Caption {
                    Layout.fillWidth: true
                    text: contextChoice.selectedChoice?.label ?? ""
                    font.bold: true
                }

                Caption {
                    text: "\ueab4"
                    font.family: Config.iconFontFamily
                    color: Config.textSecondary
                }
            }

            ActionMenu {
                id: contextMenu
                parent: contextChoice
                y: -height
                closePolicy: Controls.Popup.CloseOnEscape | Controls.Popup.CloseOnPressOutsideParent
                selectionMenu: true
                implicitWidth: preferredEntriesWidth
                entries: root.scopes.map(choice => ({
                    text: choice.label, enabled: choice.enabled,
                    glyph: choice.id === root.activeScope ? "\ueab2" : " ",
                    selected: choice.id === root.activeScope,
                    run: () => {
                        if (choice.id === "extensions")
                            root.modeHost.selectMode("extensions");
                        else
                            root.modeHost.selectProjectScope(choice.id);
                    }
                }))
            }

            HoverHandler { id: contextHover }
            StatusTooltip {
                visible: contextHover.hovered && !contextMenu.visible
                readonly property var activeContext: root.modeHost.execution ?? root.execution
                text: activeContext
                    ? activeContext.logical + (activeContext.logical !== activeContext.directory
                        ? "\n→ " + activeContext.directory : "")
                        + (activeContext.gitRoot ? "\nGit · " + activeContext.gitRoot : "")
                    : "Open a Quarto project."
            }
        }
    }

    contextOptions: extensions ? extensionSources : null

    Component {
        id: extensionSources
        ComposerChoice {
            panelWidth: root.width
            popupViewport: root
            Accessible.name: "Extension source"
            enabled: !root.waiting
            model: [{id: "", label: "Choose source…"}].concat(root.extensionFiles.map(name => ({id: name, label: name})))
            selectedValue: root.extensionFile
            onActivated: root.extensionFile = currentValue
        }
    }

    onWaitingChanged: if (!waiting) {
        pendingExtension = null;
        ++requestSerial;
    }

    onConversationReset: {
        target = null;
        proposal = null;
    }

    function bytes(text) {
        return unescape(encodeURIComponent(text)).length;
    }

    function submitExtension(request, snapshot) {
        const name = request.name;
        root.target = name ? {extension: true, identity: execution.identity, name, title: name,
            base: snapshot.source, fileIdentity: snapshot.fileIdentity, gitRoot: snapshot.gitRoot} : null;
        submit({
            version: 1, instruction: request.instruction, file: request.file, executionContext: execution,
            context: {scope: "Quarto extensions", sourceFile: name,
                source: snapshot.source ?? "", availableSources: extensionFiles.slice(0, 40)},
            instructions: "Work on the local Quarto extensions. The selected source is reference data. "
                + (name ? "When asked to edit it, return the complete replacement for that file only. "
                    : "No file was selected. Explain what to do and which source to select. ")
                + "Use an empty replacement when no edit is needed.",
            schema: {type: "object", properties: {answer: {type: "string"}, replacement: {type: "string"}},
                required: ["answer", "replacement"], additionalProperties: false}
        });
    }

    onRequested: (instruction, file, refs) => {
        root.proposal = null;
        root.target = null;
        if (root.extensions) {
            const request = {token: root.modeHost.nextToken(), name: root.extensionFile,
                instruction, file: String(file)};
            if (!request.name)
                root.submitExtension(request, {});
            else {
                root.pendingExtension = request;
                root.backend.send("extension_source", {identity: root.execution.identity,
                    token: request.token, name: request.name});
            }
            return;
        }
        const scope = root.activeScope;
        if (scope === "project") {
            const context = root.app.assistantProjectContext(root.execution);
            if (!context) {
                root.complete("Open a Quarto project before asking.", true);
                return;
            }
            root.submit({
                version: 1, instruction, file: String(file), executionContext: root.execution, context,
                instructions: "Work across the current Quarto project using its presentation outlines. "
                    + "Use an empty replacement. For an edit, ask the user to choose a specific scope.",
                schema: {type: "object", properties: {answer: {type: "string"}, replacement: {type: "string"}},
                    required: ["answer", "replacement"], additionalProperties: false}
            });
            return;
        }
        const serial = ++root.requestSerial;
        root.app.assistantContext(scope, context => {
            if (serial !== root.requestSerial)
                return;
            if (!context || context.error) {
                root.complete(context?.error || "Select slides before asking.", true);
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
                version: 1, instruction, file: attached, executionContext: root.execution,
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
        }, root.execution?.identity ?? "");
    }

    onReceived: result => {
        if (typeof result?.answer !== "string" || result.answer.length > 12000
                || typeof result.replacement !== "string" || result.replacement.length > 40000) {
            root.complete("The provider returned an invalid answer.", true);
            return;
        }
        let replacement = root.target ? result.replacement : "";
        if (replacement && !root.extensions && !replacement.endsWith("\n"))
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
