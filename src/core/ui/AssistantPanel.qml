pragma ComponentBehavior: Bound

import QtQuick
import "../ai/AssistantContext.js" as Context
import QtQuick.Controls
import QtQuick.Layouts
import "." as Shared

Item {
    id: root

    required property var service
    property bool contextual: false
    property bool retainDocument: false
    property bool tooltipsEnabled: true
    property Component proposalContent
    // For hosts that keep several conversations: their own choice beside the provider, no rule
    // on the side, and no "new conversation" button since each session has its tab.
    property Component headerContent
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
    property string composerNotice: ""
    readonly property var attachments: String(attachment)
        ? [{ title: filename(attachment), details: documentSelection.pages ? filename(attachment) + " · Pages " + documentSelection.pages : documentSelection.ranges || filename(attachment), glyph: "󰈙" }].concat(references)
        : references
    property int activeTurn: -1
    property int proposalTurn: -1
    readonly property bool waiting: activeTurn >= 0
    readonly property bool canAttach: !waiting && !locked
    readonly property bool canSend: service && !service.busy && !waiting && !locked
        && !service.selectionError && instruction.length <= 6000
        && (instruction.text.trim().length > 0 || references.length > 0
            || (!!String(attachment) && (!retainDocument || !cachedAttachment(String(attachment), documentSelection))))
    property double quotaTime: Date.now()
    readonly property string provider: service?.provider ?? ""
    readonly property var quotaWindows: (service?.quotaByProvider?.[provider] ?? [])
        .filter(row => !(row.resetsAt > 0) || row.resetsAt * 1000 > quotaTime)

    function refreshQuota() {
        if (visible) {
            quotaTime = Date.now();
            service?.refreshQuota?.();
            service?.refreshModels?.();
        }
    }

    function quotaText(row) {
        return row.remaining === null ? "—" : Number(row.remaining.toFixed(1)) + "%";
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
        const settings = exchangeRequest?.settings || service.requestSettings;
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

    Shared.DocumentReview {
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
        anchors.leftMargin: 2 * Shared.Config.controlSpacing
        anchors.rightMargin: anchors.leftMargin
        anchors.bottomMargin: root.bottomInset
        spacing: Shared.Config.compactSpacing

        RowLayout {
            Layout.fillWidth: true
            spacing: Shared.Config.compactSpacing

            Shared.PanelTabBar {
                currentIndex: root.provider === "codex" ? 1 : 0
                enabled: root.service && !root.service.busy && !root.waiting && !root.locked
                background: null

                Shared.PanelTab {
                    width: 2 * Shared.Config.actionHeight
                    glyph: ""
                    text: "Claude"
                    selected: root.provider === "claude"
                    onClicked: root.service.selectProvider("claude")
                }
                Shared.PanelTab {
                    width: 2 * Shared.Config.actionHeight
                    glyph: ""
                    text: "Codex"
                    selected: root.provider === "codex"
                    onClicked: root.service.selectProvider("codex")
                }
            }

            Loader {
                Layout.fillWidth: true
                Layout.minimumWidth: 0
                active: root.headerContent !== null
                visible: active
                sourceComponent: root.headerContent
            }

            Item {
                Layout.fillWidth: true
                visible: root.headerContent === null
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

        RowLayout {
            Layout.fillWidth: true
            spacing: Shared.Config.controlSpacing

            Shared.PreferenceChoice {
                panelWidth: root.width
                Accessible.name: "Model"
                enabled: root.service && !root.service.busy && !root.waiting && !root.locked
                visible: !!root.service?.modelOptions
                model: root.service?.modelOptions ?? []
                selectedValue: root.service?.selectedModel || ""
                loadingText: root.service?.loadingModels ? "Loading models…" : ""
                onActivated: root.service.selectModel(currentValue)
            }

            Shared.PreferenceChoice {
                Layout.leftMargin: Shared.Config.compactSpacing
                panelWidth: root.width
                Accessible.name: "Reasoning"
                visible: !!root.service?.effortOptions
                model: root.service?.effortOptions ?? []
                selectedValue: root.service?.selectedEffort || ""
                enabled: root.service && !root.service.busy && !root.waiting && !root.locked
                    && (model.length > 1 || selectedValue.length > 0) && !!root.service.selectedCatalogModel
                onActivated: root.service.selectEffort(currentValue)
            }

            Flickable {
                id: quotaStrip
                Layout.fillWidth: true
                Layout.preferredHeight: Shared.Config.controlHeight
                clip: true
                contentWidth: Math.max(width, quotaItems.implicitWidth)
                contentHeight: height
                flickableDirection: Flickable.HorizontalFlick
                boundsBehavior: Flickable.StopAtBounds

                Row {
                    id: quotaItems
                    x: Math.max(0, quotaStrip.width - implicitWidth)
                    y: (quotaStrip.height - height) / 2
                    spacing: Shared.Config.controlSpacing

                    Text {
                        visible: root.quotaWindows.length === 0
                        text: "Usage —"
                        color: Shared.Config.textMuted
                        font.family: Shared.Config.fontFamily
                        font.pixelSize: Shared.Config.popupFontCaption
                        HoverHandler { id: unavailableHover }
                        Shared.StatusTooltip {
                            visible: root.tooltipsEnabled && unavailableHover.hovered
                            text: root.provider === "claude"
                                ? "Claude Code did not report quota windows for this session."
                                : "Codex has not reported a quota window."
                        }
                    }

                    Repeater {
                        model: root.quotaWindows
                        delegate: Row {
                            id: quotaMeter
                            required property var modelData
                            readonly property color stateColor: modelData.remaining === null ? Shared.Config.stateNeutral
                                : modelData.remaining <= 20 ? Shared.Config.danger
                                : modelData.remaining < 50 ? Shared.Config.stateWarning : Shared.Config.stateGood
                            spacing: Shared.Config.compactSpacing

                            Text {
                                anchors.verticalCenter: parent.verticalCenter
                                text: quotaMeter.modelData.window
                                color: Shared.Config.textSecondary
                                font.family: Shared.Config.fontFamily
                                font.pixelSize: Shared.Config.popupFontCaption
                            }

                            Shared.Gauge {
                                anchors.verticalCenter: parent.verticalCenter
                                width: 3 * Shared.Config.iconSize
                                fraction: (quotaMeter.modelData.remaining ?? 0) / 100
                                accent: quotaMeter.stateColor
                            }

                            Text {
                                anchors.verticalCenter: parent.verticalCenter
                                text: root.quotaText(quotaMeter.modelData)
                                color: quotaMeter.stateColor
                                font.family: Shared.Config.fontFamily
                                font.pixelSize: Shared.Config.popupFontCaption
                            }

                            HoverHandler { id: quotaHover }
                            Shared.StatusTooltip {
                                visible: root.tooltipsEnabled && quotaHover.hovered
                                text: {
                                    const row = quotaMeter.modelData;
                                    const remaining = row.remaining === null ? "Remaining quota unavailable"
                                        : root.quotaText(row) + " remaining";
                                    const reset = row.resetsAt > 0
                                        ? "Resets " + Qt.locale("en_GB").toString(new Date(row.resetsAt * 1000), "ddd, MMM d HH:mm")
                                        : "Reset time unavailable";
                                    return row.window + " · " + remaining + "\n" + reset + "\nReported "
                                        + Qt.locale("en_GB").toString(new Date(row.observedAt), "ddd, MMM d HH:mm");
                                }
                            }
                        }
                    }
                }
            }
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

        Shared.AssistantSignIn {
            Layout.fillWidth: true
            visible: !!root.metadataSignInError
            login: root.service?.login
            provider: root.provider
        }

        Shared.Separator { Layout.fillWidth: true }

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

                        Rectangle {
                            x: parent.width - width
                            width: Math.min(parent.width, userMessage.implicitWidth + 2 * Shared.Config.popupSpacing)
                            height: userMessage.implicitHeight + 2 * Shared.Config.controlSpacing
                            radius: Shared.Config.controlRadius
                            color: Shared.Config.conversationUserSurface

                            TextEdit {
                                id: userMessage
                                x: Shared.Config.popupSpacing
                                y: Shared.Config.controlSpacing
                                width: parent.width - 2 * Shared.Config.popupSpacing
                                text: [exchange.prompt, exchange.file].filter(Boolean).join("\n")
                                readOnly: true
                                selectByMouse: true
                                selectionColor: Shared.Config.accentSurface
                                selectedTextColor: Shared.Config.textPrimary
                                textFormat: TextEdit.PlainText
                                wrapMode: TextEdit.Wrap
                                color: Shared.Config.text
                                font.family: Shared.Config.fontFamily
                                font.pixelSize: Shared.Config.popupFontBody
                            }
                        }
                        Text {
                            width: parent.width
                            text: exchange.provider
                            color: Shared.Config.textMuted
                            font.family: Shared.Config.fontFamily
                            font.pixelSize: Shared.Config.popupFontCaption
                        }
                        TextEdit {
                            width: parent.width
                            readonly property bool currentProposal: exchange.index === root.proposalTurn
                            visible: text.length > 0
                            text: exchange.index === root.activeTurn
                                ? (root.service.preview || root.service.progress)
                                : currentProposal ? "" : exchange.reply
                            readOnly: true
                            selectByMouse: true
                            selectionColor: Shared.Config.accentSurface
                            selectedTextColor: Shared.Config.textPrimary
                            textFormat: TextEdit.PlainText
                            wrapMode: TextEdit.Wrap
                            color: exchange.failed ? Shared.Config.danger : Shared.Config.text
                            font.family: Shared.Config.fontFamily
                            font.pixelSize: Shared.Config.popupFontBody
                        }
                        Shared.AssistantSignIn {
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

        Item {
            id: composer
            Layout.fillWidth: true
            Layout.preferredHeight: Math.max(Shared.Config.actionHeight + 2 * Shared.Config.compactSpacing,
                Math.min(instruction.implicitHeight, Shared.Config.controlHeight * 3))
                + (chips.visible ? chips.height + Shared.Config.compactSpacing : 0)

            Rectangle {
                anchors.fill: parent
                radius: Shared.Config.secondaryTabRadius ?? Shared.Config.controlRadius
                color: Shared.Config.rowAlternate
                border.width: Shared.Config.borderWidth
                border.color: Shared.Config.border
            }

            Flow {
                id: chips
                anchors.top: parent.top
                anchors.left: parent.left
                anchors.right: parent.right
                anchors.margins: Shared.Config.compactSpacing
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
                                font.family: Shared.Config.fontFamily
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
                anchors.fill: parent
                anchors.topMargin: chips.visible ? chips.height + Shared.Config.compactSpacing : 0
                anchors.rightMargin: sendButton.width + Shared.Config.compactSpacing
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
                    verticalAlignment: TextEdit.AlignVCenter
                    leftPadding: Shared.Config.controlSpacing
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

            Shared.PopupActionButton {
                id: sendButton
                anchors.right: parent.right
                anchors.bottom: parent.bottom
                anchors.margins: Shared.Config.compactSpacing
                glyph: root.waiting ? "󰓛" : "↑"
                Accessible.name: root.waiting ? "Stop generation" : "Send message"
                hoverColor: !enabled ? "transparent"
                    : root.waiting ? Shared.Config.border : Shared.Config.accentHover
                quiet: true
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
