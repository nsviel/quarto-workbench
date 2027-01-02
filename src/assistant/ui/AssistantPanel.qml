pragma ComponentBehavior: Bound

import QtQuick
import "AssistantContext.js" as Context
import "../../ui" as Shared
import QtQuick.Controls
import QtQuick.Layouts
import ".."

Item {
    id: root

    required property var service
    property bool contextual: false
    property bool contextAvailable: true
    property bool retainDocument: false
    property bool tooltipsEnabled: true
    property Component proposalContent
    property Component contextContent
    property Component contextOptions
    property bool newConversationVisible: true
    property bool framed: true
    // Typed and not sent yet.
    readonly property alias draft: instruction.text
    property bool locked: false
    property real bottomInset: 0
    property url attachment: ""
    property var references: []
    property var documentSelection: ({})
    property var pendingDocument: null
    property var documentCache: []
    property string recentDocument: ""
    property string activeDocument: ""

    function referencedDocument(text) {
        const query = text.toLowerCase();
        return documentCache.find(entry => query.includes(filename(entry.file).toLowerCase()))?.file || "";
    }

    function cachedAttachment(file, selection) {
        return Context.cachedAttachment(documentCache, file, selection);
    }

    function rememberDocument(file, payload, bytes) {
        documentCache = Context.rememberDocument(documentCache, pendingDocument, file, payload, bytes);
        activeDocument = file;
    }
    readonly property bool pdfAttached: /\.pdf$/i.test(String(attachment))
    readonly property bool spreadsheetAttached: /\.(xlsx|ods|xls|csv|tsv)$/i.test(String(attachment))
    readonly property bool structuredAttachment: pdfAttached || spreadsheetAttached

    onAttachmentChanged: {
        documentSelection = {};
        documentReview.clear();
    }
    onLockedChanged: if (locked) {
        documentReview.close();
        documentReview.clear();
    }
    property bool focusPending: false
    property var turnSettings: null
    signal conversationChanged()

    function snapshotTurns() {
        const history = [];
        for (let i = 0; i < turns.count; ++i) {
            const row = turns.get(i);
            const interrupted = i === activeTurn;
            history.push({prompt: row.prompt, file: row.file, provider: row.provider,
                reply: interrupted ? "Request interrupted." : row.reply,
                failed: interrupted || row.failed, usedContext: row.usedContext});
        }
        return history;
    }

    function restoreDraft(text) { instruction.text = text; }

    function restoreTurns(history) {
        for (const row of history.slice(-40))
            turns.append(row);
        viewport.followTail = true;
        Qt.callLater(scrollToEnd);
    }
    property string composerNotice: ""
    readonly property var attachments: String(attachment)
        ? [{ title: filename(attachment), details: documentSelection.pages ? filename(attachment) + " · Pages " + documentSelection.pages : documentSelection.ranges || filename(attachment), glyph: "󰈙" }].concat(references)
        : references
    property int activeTurn: -1
    property int proposalTurn: -1
    readonly property bool waiting: activeTurn >= 0
    readonly property bool preferencesEnabled: !!service && !service.busy && !waiting && !locked
    readonly property bool canAttach: !waiting && !locked
    readonly property bool canSend: contextAvailable && service && !service.busy && !waiting && !locked
        && service.provider === provider && !service.selectionError && instruction.length <= 6000
        && (instruction.text.trim().length > 0 || references.length > 0
            || (!!String(attachment) && (!retainDocument || !cachedAttachment(String(attachment), documentSelection))))
    property double quotaTime: Date.now()
    property string assignedProvider: ""
    readonly property string provider: assignedProvider || service?.provider || ""
    readonly property bool ownsProvider: service?.owner === root
    readonly property var quotaWindows: (service?.quotaByProvider?.[provider] ?? [])
        .filter(row => !(row.resetsAt > 0) || row.resetsAt * 1000 > quotaTime)

    function refreshQuota() {
        if (visible) {
            quotaTime = Date.now();
            service?.refreshQuota?.();
            service?.refreshModels?.();
        }
    }

    onVisibleChanged: {
        refreshQuota();
        if (visible && focusPending)
            Qt.callLater(focusPrompt);
    }
    onProviderChanged: refreshQuota()

    Timer {
        interval: 60000
        running: root.visible
        repeat: true
        onTriggered: root.refreshQuota()
    }

    signal requested(string instruction, url attachment, var references, string retainedFile)
    signal received(var result)
    signal conversationReset()

    function localDocument(url) {
        const path = String(url);
        return /^file:\/\/\//i.test(path) && /\.(pdf|png|jpe?g|txt|md|xlsx|ods|xls|csv|tsv)$/i.test(path);
    }

    function attach(urls) {
        if (!canAttach || urls.length !== 1 || !localDocument(urls[0]))
            return false;
        attachment = urls[0];
        return true;
    }

    function addReference(reference) {
        const existing = references.findIndex(item => item.key === reference.key);
        if (existing < 0 && references.length >= 8)
            return false;
        references = existing < 0 ? references.concat([reference])
            : references.map((item, index) => index === existing ? reference : item);
        return true;
    }

    function removeReference(key) {
        references = references.filter(item => item.key !== key);
    }

    function focusPrompt() {
        focusPending = !visible;
        if (visible)
            instruction.forceActiveFocus();
    }

    function filename(url) {
        const name = String(url).split("/").pop();
        try { return decodeURIComponent(name); } catch (_) { return name; }
    }

    property var exchangeRequest: null
    readonly property var authRetry: exchangeRequest?.loginCount === undefined ? null : exchangeRequest
    readonly property string metadataSignInError: authRetry?.settings.provider === provider
        ? "" : service?.metadataAuthError || ""
    readonly property bool authResumable: authRetry !== null
        && (service?.login?.successes[authRetry.settings.provider] || 0) > authRetry.loginCount

    function submit(request, resumeFile = "") {
        const cached = documentCache.find(entry => entry.file === resumeFile);
        const prepared = Object.assign({}, request, {
            conversation: Context.conversation(activeTurn, index => turns.get(index)),
            instructions: "Answer in the user's language. Use concise plain text. "
                + (request.instructions || "")
        });
        if (pendingDocument && String(request.file) === pendingDocument.file)
            prepared.document = pendingDocument.selection;
        const settings = exchangeRequest?.settings || turnSettings || service.requestSettings;
        if (!service.submit(root, prepared, cached?.payload || "", settings)) {
            complete("Another assistant request is in progress.", true);
            return;
        }
        exchangeRequest = {request: prepared, cache: cached?.payload || "", settings};
        if (cached) {
            activeDocument = cached.file;
            markContextUsed();
        }
    }

    function pauseForSignIn(error, settings) {
        if (!waiting || !exchangeRequest)
            return;
        exchangeRequest = Object.assign({}, exchangeRequest, {
            turn: activeTurn, settings, loginCount: service.login.successes[settings.provider]
        });
        turns.setProperty(activeTurn, "reply", error);
        turns.setProperty(activeTurn, "failed", true);
        activeTurn = -1;
        conversationChanged();
        turnCompleted(error, true);
    }

    function resumeAfterSignIn() {
        if (!authResumable || waiting || locked || service.busy)
            return;
        const retry = authRetry;
        const input = Context.retrySubmission(retry);
        if (service.submit(root, input.request, input.cache, retry.settings)) {
            exchangeRequest = Object.assign(input, {settings: retry.settings});
            activeTurn = retry.turn;
            turns.setProperty(activeTurn, "failed", false);
        }
    }

    function discardAuthRetry() {
        if (!authRetry)
            return;
        exchangeRequest = null;
        activeDocument = "";
        pendingDocument = null;
    }

    function showRecoveredProposal(prompt, reply) {
        proposalTurn = turns.count;
        turns.append({ prompt, file: "", provider: "", reply, failed: false, usedContext: true });
    }

    function markContextUsed() {
        if (activeTurn >= 0)
            turns.setProperty(activeTurn, "usedContext", true);
    }

    signal turnCompleted(string reply, bool failed)

    function complete(reply, failed, proposals) {
        if (activeTurn < 0)
            return;
        turns.setProperty(activeTurn, "reply", reply);
        turns.setProperty(activeTurn, "failed", Boolean(failed));
        if (proposals !== undefined)
            proposalTurn = proposals ? activeTurn : -1;
        activeTurn = -1;
        exchangeRequest = null;
        const cachedThisTurn = !!activeDocument;
        recentDocument = activeDocument;
        activeDocument = "";
        if (failed && pendingDocument && !cachedThisTurn) {
            if (!String(attachment)) {
                attachment = pendingDocument.file;
                documentSelection = pendingDocument.selection;
            }
            references = pendingDocument.references;
            if (!instruction.length)
                instruction.text = pendingDocument.instruction;
        }
        pendingDocument = null;
        conversationChanged();
        turnCompleted(reply, Boolean(failed));
        if (visible)
            quotaAfterExchange.restart();
    }

    Timer {
        id: quotaAfterExchange
        interval: 1500
        onTriggered: if (root.visible) root.service?.refreshQuota?.(true)
    }

    function scrollToEnd() {
        if (viewport.followTail && !viewport.dragging && !scrollBar.pressed)
            viewport.contentY = Math.max(0, viewport.contentHeight - viewport.height);
    }

    function newConversation() {
        if (waiting || locked)
            return;
        discardAuthRetry();
        proposalTurn = -1;
        turns.clear();
        documentCache = [];
        recentDocument = "";
        viewport.followTail = true;
        instruction.clear();
        attachment = "";
        references = [];
        conversationReset();
        conversationChanged();
        instruction.forceActiveFocus();
    }

    function suggestInstruction(text) {
        instruction.text = [instruction.text.trim(), text].filter(Boolean).join("\n");
        instruction.cursorPosition = instruction.length;
        instruction.forceActiveFocus();
    }

    function updateTurnReply(index, reply) {
        if (index >= 0 && index < turns.count)
            turns.setProperty(index, "reply", reply);
    }

    function send() {
        if (!canSend)
            return;
        discardAuthRetry();
        turnSettings = service.requestSettings;
        const prompt = instruction.text.trim();
        if (turns.count >= 40) {
            turns.remove(0);
            proposalTurn = Math.max(-1, proposalTurn - 1);
        }
        const retained = retainDocument && structuredAttachment;
        const cached = retained ? cachedAttachment(String(attachment), documentSelection) : null;
        const file = cached ? "" : attachment;
        const refs = references;
        pendingDocument = structuredAttachment && !cached
            ? {file: String(file), selection: documentSelection, instruction: prompt, references: refs} : null;
        const provider = service.providerLabel;
        activeTurn = turns.count;
        turns.append({ prompt: prompt, file: (cached ? refs : attachments).map(item => item.title).join(" · "),
            provider: provider, reply: "", failed: false, usedContext: !!String(file) || refs.length > 0 });
        instruction.clear();
        if (!retained)
            attachment = "";
        references = [];
        conversationChanged();
        if (contextual) {
            requested(prompt, file, refs, cached?.file || "");
        } else {
            submit({
                version: 1, instruction: prompt, file: String(file), context: {},
                schema: { type: "object", properties: { answer: { type: "string" } },
                    required: ["answer"], additionalProperties: false }
            }, !String(file) ? referencedDocument(prompt) || recentDocument : "");
        }
    }

    DocumentReview {
        id: documentReview
        parent: root
        width: Math.min(root.width, 520)
        height: Math.min(root.height, 580)
        anchors.centerIn: parent
        service: root.service
        requester: root
        spreadsheet: root.spreadsheetAttached
        file: root.structuredAttachment ? String(root.attachment) : ""
        onSelected: selection => root.documentSelection = selection
    }

    ListModel { id: turns }

    Connections {
        target: root.service
        ignoreUnknownSignals: true
        function onDocumentCached(requester, file, payload, size) {
            if (requester === root) {
                if (root.exchangeRequest)
                    root.exchangeRequest = Object.assign({}, root.exchangeRequest, {checkpoint: {payload}});
                root.rememberDocument(file, payload, size);
            }
        }
        function onCompleted(requester, result, error, authSettings) {
            if (requester !== root)
                return;
            if (authSettings && root.service.login)
                root.pauseForSignIn(error, authSettings);
            else if (error)
                root.complete(error, true);
            else if (root.contextual)
                root.received(result);
            else if (typeof result?.answer === "string" && result.answer.length <= 12000)
                root.complete(result.answer);
            else
                root.complete("The provider returned an invalid answer.", true);
        }
    }

    Rectangle {
        visible: root.framed
        anchors.left: parent.left
        anchors.top: parent.top
        anchors.bottom: parent.bottom
        width: Shared.Config.borderWidth
        color: Shared.Config.border
    }

    ColumnLayout {
        anchors.fill: parent
        anchors.leftMargin: Shared.Config.controlSpacing
        anchors.rightMargin: anchors.leftMargin
        anchors.bottomMargin: root.bottomInset
        spacing: Shared.Config.compactSpacing

        RowLayout {
            Layout.fillWidth: true
            spacing: Shared.Config.compactSpacing

            ProviderChoice {
                panelWidth: root.width
                selectedValue: root.provider
                enabled: root.preferencesEnabled
                onActivated: root.service.selectProvider(currentValue)
            }

            ProviderUsage {
                Layout.fillWidth: true
                Layout.minimumWidth: 0
                visible: root.provider.length > 0
                provider: root.provider
                windows: root.quotaWindows
                tooltipsEnabled: root.tooltipsEnabled
            }

            Shared.PopupActionButton {
                visible: root.newConversationVisible
                glyph: "+"
                Accessible.name: "New conversation"
                tooltip: root.tooltipsEnabled ? "New conversation" : ""
                quiet: true
                implicitHeight: Shared.Config.controlHeight
                enabled: !root.waiting && !root.locked && (turns.count > 0
                    || instruction.length > 0 || root.attachments.length > 0)
                onClicked: root.newConversation()
            }
        }

        Shared.Separator {
            objectName: "assistantProviderSeparator"
            Layout.fillWidth: true
            Layout.leftMargin: -Shared.Config.controlSpacing
            Layout.rightMargin: -Shared.Config.controlSpacing
        }

        Text {
            Layout.fillWidth: true
            visible: text.length > 0
            text: root.metadataSignInError || root.service?.selectionError || ""
            textFormat: Text.PlainText
            wrapMode: Text.Wrap
            color: Shared.Config.danger
            font.family: Shared.Config.fontFamily
            font.pixelSize: Shared.Config.popupFontCaption
        }

        AssistantSignIn {
            Layout.fillWidth: true
            visible: !!root.metadataSignInError
            login: root.service?.login
            provider: root.provider
        }

        Flickable {
            id: viewport
            property bool followTail: true
            Layout.fillWidth: true
            Layout.fillHeight: true
            clip: true
            contentHeight: Math.max(height, messages.y + messages.implicitHeight)
            boundsBehavior: Flickable.StopAtBounds
            ScrollBar.vertical: ScrollBar { id: scrollBar }
            onContentYChanged: followTail = contentY >= contentHeight - height - Shared.Config.compactSpacing
            onContentHeightChanged: Qt.callLater(root.scrollToEnd)
            onHeightChanged: Qt.callLater(root.scrollToEnd)

            Column {
                id: messages
                y: Shared.Config.popupSpacing
                width: viewport.width
                spacing: Shared.Config.popupSpacing

                Repeater {
                    model: turns
                    delegate: Column {
                        id: exchange
                        required property int index
                        required property string prompt
                        required property string file
                        required property string provider
                        required property string reply
                        required property bool failed
                        width: messages.width
                        spacing: Shared.Config.controlSpacing
                        readonly property bool active: index === root.activeTurn

                        Rectangle {
                            visible: userMessage.length > 0
                            x: parent.width - width
                            width: Math.min(parent.width, userMetrics.implicitWidth + 2 * Shared.Config.popupSpacing)
                            height: userMessage.implicitHeight + 2 * Shared.Config.controlSpacing
                            radius: 8
                            color: Shared.Config.conversationUserSurface

                            Text {
                                id: userMetrics
                                visible: false
                                text: userMessage.text
                                font: userMessage.font
                                textFormat: Text.PlainText
                            }

                            ConversationText {
                                id: userMessage
                                x: Shared.Config.popupSpacing
                                y: Shared.Config.controlSpacing
                                width: parent.width - 2 * Shared.Config.popupSpacing
                                text: [exchange.prompt, exchange.file].filter(Boolean).join("\n")
                            }
                        }
                        RowLayout {
                            width: parent.width
                            visible: exchange.provider.length > 0 || exchange.active
                            spacing: Shared.Config.controlSpacing

                            Text {
                                visible: exchange.active
                                text: "󰑓"
                                color: Shared.Config.accent
                                font.family: Shared.Config.iconFontFamily
                                font.pixelSize: Shared.Config.iconSize
                                RotationAnimator on rotation {
                                    running: exchange.active && exchange.visible
                                    from: 0
                                    to: 360
                                    duration: 1200
                                    loops: Animation.Infinite
                                }
                            }

                            Text {
                                Layout.fillWidth: true
                                text: exchange.active
                                    ? [exchange.provider, (root.ownsProvider ? root.service.progress || "Working…" : "Preparing context…")].filter(Boolean).join(" · ")
                                    : exchange.provider
                                textFormat: Text.PlainText
                                wrapMode: Text.Wrap
                                color: Shared.Config.textSecondary
                                font.family: Shared.Config.fontFamily
                                font.pixelSize: Shared.Config.popupFontCaption
                            }
                        }

                        ConversationText {
                            width: parent.width
                            visible: length > 0
                            text: exchange.active ? (root.ownsProvider ? root.service.preview || "" : "")
                                : exchange.index === root.proposalTurn ? "" : exchange.reply
                            color: exchange.failed ? Shared.Config.danger : Shared.Config.text
                        }
                        AssistantSignIn {
                            width: parent.width
                            visible: exchange.index === root.authRetry?.turn
                            login: root.service?.login
                            provider: root.authRetry?.settings.provider ?? ""
                            canResume: root.authResumable
                            resumeEnabled: !root.waiting && !root.locked && !root.service?.busy
                            onResumeRequested: root.resumeAfterSignIn()
                        }
                        Loader {
                            width: parent.width
                            active: exchange.index === root.proposalTurn && !!root.proposalContent
                            visible: active
                            sourceComponent: root.proposalContent
                        }
                    }
                }
            }
        }

        Text {
            Layout.fillWidth: true
            visible: instruction.length > 6000 || root.composerNotice.length > 0
            text: instruction.length > 6000 ? "6,000 character limit" : root.composerNotice
            color: Shared.Config.danger
            font.family: Shared.Config.fontFamily
            font.pixelSize: Shared.Config.popupFontCaption
        }

        Shared.Separator {
            objectName: "assistantComposerSeparator"
            visible: root.contextContent !== null
            Layout.fillWidth: true
            Layout.leftMargin: -Shared.Config.controlSpacing
            Layout.rightMargin: -Shared.Config.controlSpacing
        }

        Item {
            id: composer
            Layout.fillWidth: true
            Layout.preferredHeight: controls.height + promptView.height + 2 * Shared.Config.compactSpacing
                + (contextRow.visible ? contextRow.height : 0)
                + (chips.visible ? chips.height + Shared.Config.compactSpacing : 0)

            RowLayout {
                id: contextRow
                anchors.top: parent.top
                anchors.left: parent.left
                anchors.right: parent.right
                visible: contextPicker.active || optionsPicker.active
                height: visible ? implicitHeight : 0
                spacing: Shared.Config.compactSpacing

                Loader {
                    id: contextPicker
                    active: root.contextContent !== null
                    visible: active
                    sourceComponent: root.contextContent
                }

                Item { Layout.fillWidth: true }

                Loader {
                    id: optionsPicker
                    Layout.maximumWidth: contextRow.width * 0.55
                    active: root.contextOptions !== null
                    visible: active
                    sourceComponent: root.contextOptions
                }
            }

            Flow {
                id: chips
                anchors.top: contextRow.bottom
                anchors.left: parent.left
                anchors.right: parent.right
                height: implicitHeight
                spacing: Shared.Config.compactSpacing
                visible: root.attachments.length > 0

                Repeater {
                    model: root.attachments
                    delegate: Rectangle {
                        id: chip
                        required property var modelData
                        width: Math.min(chips.width, chipContents.implicitWidth + 2 * Shared.Config.compactSpacing)
                        height: Shared.Config.actionHeight
                        color: Shared.Config.surfaceControl
                        radius: Shared.Config.controlRadius
                        Shared.StatusTooltip {
                            visible: root.tooltipsEnabled && chipHover.hovered
                            text: chip.modelData.details
                        }

                        HoverHandler { id: chipHover }

                        RowLayout {
                            id: chipContents
                            anchors.fill: parent
                            anchors.leftMargin: Shared.Config.compactSpacing
                            spacing: Shared.Config.compactSpacing

                            Text {
                                text: chip.modelData.glyph
                                color: Shared.Config.textMuted
                                font.family: Shared.Config.iconFontFamily
                                font.pixelSize: Shared.Config.iconSize
                            }

                            Text {
                                Layout.fillWidth: true
                                Layout.minimumWidth: 0
                                text: chip.modelData.title
                                textFormat: Text.PlainText
                                elide: Text.ElideRight
                                color: Shared.Config.text
                                font.family: Shared.Config.fontFamily
                                font.pixelSize: Shared.Config.popupFontCaption
                            }

                            Shared.PopupActionButton {
                                visible: !chip.modelData.key && root.structuredAttachment
                                    && typeof root.service?.inspectDocument === "function"
                                enabled: !root.service?.busy && root.canAttach
                                glyph: "↗"
                                Accessible.name: root.spreadsheetAttached ? "Review spreadsheet" : "Review PDF"
                                tooltip: root.spreadsheetAttached ? "Review spreadsheet and choose sheets or ranges" : "Review PDF and choose pages"
                                onClicked: documentReview.review(root.documentSelection)
                            }

                            Shared.PopupActionButton {
                                glyph: "×"
                                quiet: true
                                Accessible.name: "Remove " + chip.modelData.title
                                onClicked: {
                                    if (!chip.modelData.key)
                                        root.attachment = "";
                                    else
                                        root.removeReference(chip.modelData.key);
                                }
                            }
                        }
                    }
                }
            }

            ScrollView {
                id: promptView
                anchors.top: parent.top
                anchors.left: parent.left
                anchors.right: parent.right
                anchors.topMargin: contextRow.height + Shared.Config.compactSpacing
                    + (chips.visible ? chips.height + Shared.Config.compactSpacing : 0)
                height: Math.max(66, Math.min(instruction.implicitHeight, Shared.Config.controlHeight * 3))
                contentWidth: availableWidth
                ScrollBar.horizontal.policy: ScrollBar.AlwaysOff
                clip: true

                TextArea {
                    id: instruction
                    Accessible.name: "Message"
                    placeholderText: root.contextual ? "Ask or describe a change…" : "Ask anything…"
                    color: Shared.Config.text
                    placeholderTextColor: Shared.Config.textMuted
                    font.family: Shared.Config.fontFamily
                    font.pixelSize: Shared.Config.popupFontBody
                    wrapMode: Text.Wrap
                    textFormat: TextEdit.PlainText
                    verticalAlignment: TextEdit.AlignTop
                    rightPadding: Shared.Config.controlSpacing
                    leftPadding: 7
                    topPadding: 5
                    background: null

                    function submitOnEnter(event) {
                        event.accepted = !(event.modifiers & Qt.ShiftModifier);
                        if (event.accepted)
                            root.send();
                    }

                    Keys.onReturnPressed: event => submitOnEnter(event)
                    Keys.onEnterPressed: event => submitOnEnter(event)
                }
            }

            RowLayout {
                id: controls
                anchors.left: parent.left
                anchors.right: parent.right
                anchors.bottom: parent.bottom
                anchors.margins: Shared.Config.compactSpacing
                height: implicitHeight
                spacing: 3

                ComposerChoice {
                    panelWidth: composer.width
                    popupViewport: root
                    Accessible.name: "Reasoning"
                    glyph: "󰧑"
                    visible: !!root.service?.effortOptions
                    model: root.service?.effortOptions ?? []
                    selectedValue: root.service?.selectedEffort || ""
                    loadingText: selectedValue ? "" : "Effort"
                    enabled: root.preferencesEnabled
                        && (model.length > 1 || selectedValue.length > 0) && !!root.service.selectedCatalogModel
                    onActivated: root.service.selectEffort(currentValue)
                }

                Item { Layout.fillWidth: true }

                ComposerChoice {
                    panelWidth: composer.width
                    popupViewport: root
                    Accessible.name: "Model"
                    enabled: root.preferencesEnabled
                    visible: !!root.service?.modelOptions
                    model: root.service?.modelOptions ?? []
                    selectedValue: root.service?.selectedModel || ""
                    loadingText: root.service?.loadingModels ? "Loading…" : selectedValue ? "" : "Model"
                    onActivated: root.service.selectModel(currentValue)
                }

                Shared.PopupActionButton {
                    glyph: root.waiting ? "󰓛" : "󰁝"
                    Accessible.name: root.waiting ? "Stop generation" : "Send message"
                    primary: true
                    compact: true
                    implicitHeight: 34
                    implicitWidth: implicitHeight
                    cornerRadius: height / 2
                    foreground: Shared.Config.surfacePanel
                    buttonColor: Shared.Config.textPrimary
                    hoverColor: Shared.Config.text
                    pressedColor: Shared.Config.textSecondary
                    tooltip: root.tooltipsEnabled
                        ? root.waiting ? "Stop generation" : "Send (Enter) · New line (Shift+Enter)"
                        : ""
                    enabled: root.waiting || root.canSend
                    onClicked: {
                        if (!root.waiting)
                            root.send();
                        else if (root.service.owner === root)
                            root.service.cancel(root);
                        else
                            root.complete("Generation canceled.", true);
                    }
                }
            }
        }
    }

    DropArea {
        id: dropZone
        anchors.fill: parent
        enabled: root.canAttach
        onEntered: drag => drag.accepted = drag.urls.length === 1 && root.localDocument(drag.urls[0])
        onDropped: drop => {
            if (root.attach(drop.urls))
                drop.acceptProposedAction();
        }
    }

    Rectangle {
        anchors.fill: parent
        visible: dropZone.containsDrag && root.canAttach
        radius: Shared.Config.controlRadius
        color: Shared.Config.accentSurface
        border.color: Shared.Config.accent
        border.width: 2 * Shared.Config.borderWidth

        Text {
            anchors.centerIn: parent
            text: "Drop to attach"
            font.bold: true
            color: Shared.Config.text
            font.family: Shared.Config.fontFamily
            font.pixelSize: Shared.Config.popupFontTitle
        }
    }
}
