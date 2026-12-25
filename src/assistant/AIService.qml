pragma ComponentBehavior: Bound

import QtQuick
import Quickshell
import Quickshell.Io
import "../platform"

QtObject {
    id: root

    readonly property bool busy: worker.running || owner !== null
    property string provider: "claude"
    readonly property string providerLabel: provider === "claude" ? "Claude" : "Codex"
    property bool selectionChanged: false
    property var owner: null
    property bool canceling: false
    property bool inspectingDocument: false
    property string input: ""
    property var reply: null
    property bool invalidReply: false
    property var documentCheckpoint: null
    property string progress: ""
    property string preview: ""

    readonly property ProviderLogin login: ProviderLogin {
        onSuccessesChanged: {
            const name = provider;
            root.metadataAuthErrors = Object.assign({}, root.metadataAuthErrors, {[name]: ""});
            root.catalogCheckedAt = Object.assign({}, root.catalogCheckedAt, {[name]: 0});
            if (root.provider === name)
                root.refreshModels();
        }
    }
    property var metadataAuthErrors: ({})
    readonly property string metadataAuthError: metadataAuthErrors[provider] || ""
    readonly property var requestSettings: ({provider, model: selectedModel || null, effort: selectedEffort || null})
    property var activeSettings: null

    property var quotaByProvider: ({ claude: [], codex: [] })
    property var lastQuotaRequest: ({})
    property string quotaProvider: ""
    property string queuedQuotaProvider: ""

    property var modelsByProvider: ({ claude: [], codex: [] })
    property var preferences: ({})
    property string preferenceError: ""
    property bool invalidPreferences: false
    property string catalogProvider: ""
    property var catalogCheckedAt: ({})
    property var catalogErrors: ({})
    readonly property string selectedModel: preferences[provider]?.model || ""
    readonly property string selectedEffort: preferences[provider]?.efforts?.[selectedModel] || ""
    readonly property var selectedCatalogModel: modelsByProvider[provider].find(row => row.id === selectedModel)
    readonly property var modelOptions: [{ id: "", label: "Default" }].concat(modelsByProvider[provider])
    readonly property var effortOptions: [{ id: "", label: "Default" }].concat(
        (selectedCatalogModel?.efforts ?? []).map(id => ({
            id: id, label: id === "xhigh" ? "Extra high" : id[0].toUpperCase() + id.slice(1)
        })))
    readonly property bool loadingModels: catalogWorker.running && catalogProvider === provider
    readonly property string selectionError: {
        if (preferenceError)
            return preferenceError;
        if (selectedModel && !selectedCatalogModel)
            return loadingModels ? "Checking the saved model…"
                : (catalogErrors[provider] || "Saved model unavailable: " + selectedModel);
        if (selectedEffort && !effortOptions.some(row => row.id === selectedEffort))
            return "Saved reasoning level unavailable: " + selectedEffort;
        return "";
    }

    function refreshModels() {
        if (catalogWorker.running || Date.now() - (catalogCheckedAt[provider] || 0) < 300000)
            return;
        catalogProvider = provider;
        catalogCheckedAt[provider] = Date.now();
        catalogWorker.running = true;
    }

    function savePreferences(value) {
        preferences = value;
        modelFile.setText(JSON.stringify(value, null, 2) + "\n");
    }

    function selectModel(value) {
        if (busy || invalidPreferences || !modelOptions.some(row => row.id === value))
            return;
        const settings = Object.assign({}, preferences[provider], { model: value });
        savePreferences(Object.assign({}, preferences, { [provider]: settings }));
    }

    function selectEffort(value) {
        if (busy || invalidPreferences || !selectedCatalogModel
                || !effortOptions.some(row => row.id === value))
            return;
        const settings = preferences[provider] || {};
        const efforts = Object.assign({}, settings.efforts, { [selectedModel]: value });
        savePreferences(Object.assign({}, preferences, {
            [provider]: Object.assign({}, settings, { efforts: efforts })
        }));
    }

    Component.onCompleted: {
        try {
            const config = JSON.parse(modelFile.text() || "{}");
            if (!config || Array.isArray(config) || typeof config !== "object")
                throw new Error("Invalid assistant settings");
            preferences = config;
            if (config.assistantPreferencesVersion === 1)
                return;
            let old = {};
            try {
                old = JSON.parse(legacyModelFile.text() || "{}") || {};
            } catch (_) {
                // Older model choices are optional during migration.
            }
            const migrated = Object.assign({}, config, { assistantPreferencesVersion: 1 });
            for (const name of ["claude", "codex"]) {
                const settings = config[name] || {};
                const configured = settings.model || (name === "codex" ? config.model : "");
                // An old empty selection delegated to the configured model.
                const model = old[name] || configured || "";
                migrated[name] = Object.assign({}, settings, { model: model });
            }
            delete migrated.model;
            if (Object.keys(config).length || Object.keys(old).length)
                savePreferences(migrated);
            else
                preferences = migrated;
        } catch (_) {
            invalidPreferences = true;
            preferenceError = "Could not read the assistant model preferences.";
        }
    }

    property FileView modelFile: FileView {
        path: Paths.configDir + "/ai/settings.json"
        blockLoading: true
        atomicWrites: true
        blockWrites: true
        printErrors: false
        onSaveFailed: root.preferenceError = "Could not save the assistant model preferences."
        onSaved: root.preferenceError = ""
    }

    // Temporary: remove with the migration in Component.onCompleted once every machine that runs Quickshell holds
    // assistantPreferencesVersion 1 in ai/settings.json (docs/system/installation.md, "Migrations temporaires").
    property FileView legacyModelFile: FileView {
        path: Paths.quickshellState("ai-models.json")
        blockLoading: true
        printErrors: false
    }

    property Process catalogWorker: Process {
        command: root.worker.command
        stdinEnabled: true
        onStarted: write(JSON.stringify({version: 1, provider: root.catalogProvider, models: true}) + "\n")
        stdout: SplitParser {
            onRead: line => {
                try {
                    const value = JSON.parse(line);
                    if (value.errorKind === "authentication") {
                        root.metadataAuthErrors = Object.assign({}, root.metadataAuthErrors,
                            {[root.catalogProvider]: value.error});
                        return;
                    }
                    if (!Array.isArray(value.models)) {
                        if (value.error)
                            root.catalogErrors = Object.assign({}, root.catalogErrors,
                                {[root.catalogProvider]: "Could not load the model catalog. Try again shortly."});
                        return;
                    }
                    root.catalogErrors = Object.assign({}, root.catalogErrors, {[root.catalogProvider]: ""});
                    const seen = new Set();
                    const models = value.models.filter(row => {
                        if (typeof row?.id !== "string" || row.id === "default"
                                || !/^[a-zA-Z0-9._-]{1,100}$/.test(row.id) || seen.has(row.id))
                            return false;
                        seen.add(row.id);
                        return true;
                    }).map(row => ({
                        id: row.id,
                        label: typeof row.label === "string" ? row.label.slice(0, 100) : row.id,
                        efforts: [...new Set((Array.isArray(row.efforts) ? row.efforts : [])
                            .filter(effort => typeof effort === "string" && /^[a-z]{1,16}$/.test(effort)))]
                    }));
                    root.modelsByProvider = Object.assign({}, root.modelsByProvider,
                        { [root.catalogProvider]: models });
                } catch (_) {
                    // Keep the last catalog when the provider is temporarily unavailable.
                }
            }
        }

        onExited: {
            if (root.provider !== root.catalogProvider || !root.catalogCheckedAt[root.provider])
                Qt.callLater(root.refreshModels);
        }
    }

    function recordQuota(name, windows, replace = false) {
        const reported = windows.filter(row => typeof row.window === "string"
            && (row.remaining === null || (typeof row.remaining === "number"
                && row.remaining >= 0 && row.remaining <= 100)))
            .map(row => Object.assign({}, row, { observedAt: Date.now() }));
        if (!reported.length)
            return;
        const previous = quotaByProvider[name];
        const merged = replace ? [] : previous.filter(row =>
            !reported.some(newRow => row.window === newRow.window));
        for (const row of reported) {
            const cached = previous.find(candidate => candidate.window === row.window
                && candidate.resetsAt > 0 && candidate.resetsAt === row.resetsAt);
            merged.push(row.remaining === null && cached?.remaining != null ? cached : row);
        }
        quotaByProvider = Object.assign({}, quotaByProvider, { [name]: merged });
    }

    function refreshQuota(afterExchange = false) {
        const name = provider;
        if (!afterExchange && Date.now() - (lastQuotaRequest[name] || 0) < 300000)
            return;
        if (quotaWorker.running) {
            if (afterExchange || quotaProvider !== name)
                queuedQuotaProvider = name;
            return;
        }
        quotaProvider = name;
        lastQuotaRequest[name] = Date.now();
        quotaWorker.running = true;
    }

    property Process quotaWorker: Process {
        command: root.worker.command
        stdinEnabled: true
        onStarted: write(JSON.stringify({version: 1, provider: root.quotaProvider, quota: true}) + "\n")
        stdout: SplitParser {
            onRead: line => {
                try {
                    const value = JSON.parse(line);
                    if (value.errorKind === "authentication")
                        root.metadataAuthErrors = Object.assign({}, root.metadataAuthErrors,
                            {[root.quotaProvider]: value.error});
                    else if (Array.isArray(value.quota))
                        root.recordQuota(root.quotaProvider, value.quota, true);
                } catch (_) {
                    // Keep the last published values when the CLI does not return a report.
                }
            }
        }
        onExited: {
            const next = root.queuedQuotaProvider;
            root.queuedQuotaProvider = "";
            if (next)
                Qt.callLater(() => {
                    if (root.provider === next)
                        root.refreshQuota(true);
                });
        }
    }

    signal documentCached(var requester, string file, string payload, int size)
    signal completed(var requester, var result, string error, var authSettings)
    signal documentInspected(var requester, var result, string error)

    function inspectDocument(requester, file, selection) {
        if (busy)
            return false;
        inspectingDocument = true;
        input = JSON.stringify({version: 1, previewDocument: true, file, document: selection});
        progress = "Preparing local document preview…";
        owner = requester;
        worker.running = true;
        return true;
    }

    function selectProvider(value) {
        if (busy || (value !== "claude" && value !== "codex") || value === provider)
            return;
        selectionChanged = true;
        provider = value;
        providerFile.setText(value + "\n");
    }

    property FileView providerFile: FileView {
        path: Paths.quickshellState("ai-provider")
        atomicWrites: true
        blockWrites: true
        printErrors: false
        onLoaded: {
            const saved = text().trim();
            if (!root.selectionChanged && (saved === "codex" || saved === "claude"))
                root.provider = saved;
        }
    }

    signal inferenceMeasured(string providerName, var metrics)

    function submit(requester, request, documentCache = "", settings = null) {
        if (busy || owner || (!settings && selectionError))
            return false;
        activeSettings = settings || requestSettings;
        input = JSON.stringify(Object.assign({}, request, activeSettings, {
            resumeDocument: !!documentCache
        })) + (documentCache ? "\n" + documentCache : "");
        progress = activeSettings.provider === "claude" ? "Starting Claude…" : "Starting Codex…";
        owner = requester;
        worker.running = true;
        return true;
    }

    function cancel(requester) {
        if (owner !== requester || canceling)
            return;
        preview = "";
        canceling = true;
        progress = "Canceling…";
        // If the process is still starting, onStarted handles the signal before sending input.
        if (worker.processId > 0)
            worker.signal(15);
    }

    property Process worker: Process {
        command: ["python3", "-B", Quickshell.shellPath("src/assistant/assistant_request.py")]
        stdinEnabled: true

        stdout: SplitParser {
            onRead: line => {
                try {
                    const event = JSON.parse(line);
                    if (event.progress)
                        root.progress = event.progress;
                    else if (event.inferenceMetrics)
                        root.inferenceMeasured(root.activeSettings?.provider || root.provider, event.inferenceMetrics);
                    else if (Array.isArray(event.quota))
                        root.recordQuota(root.activeSettings?.provider || root.provider, event.quota);
                    else if (typeof event.preview === "string") {
                        if (!root.canceling)
                            root.preview = event.preview;
                    } else if (typeof event.previewDelta === "string") {
                        if (!root.canceling)
                            root.preview = (root.preview + event.previewDelta).slice(0, 12000);
                    } else if (typeof event.documentCache === "string")
                        root.documentCheckpoint = event;
                    else if (root.reply || (!Object.prototype.hasOwnProperty.call(event, "result") && typeof event.error !== "string"))
                        root.invalidReply = true;
                    else
                        root.reply = event;
                } catch (_) {
                    root.invalidReply = true;
                }
            }
        }

        onStarted: {
            if (root.canceling) {
                signal(15);
                return;
            }
            write(root.input + "\n");
            root.input = "";
        }

        // A consumer may submit the next phase immediately. Let Process settle first.
        onExited: code => Qt.callLater(() => root.finishRequest(code))
    }

    function finishRequest(code) {
        const requester = root.owner;
        const answer = root.invalidReply ? null : root.reply;
        root.invalidReply = false;
        const settings = root.activeSettings;
        root.activeSettings = null;
        const canceled = root.canceling;
        const checkpoint = root.documentCheckpoint;
        root.documentCheckpoint = null;
        const local = root.inspectingDocument;
        root.inspectingDocument = false;
        root.canceling = false;
        root.owner = null;
        root.reply = null;
        root.progress = "";
        root.preview = "";
        root.input = "";
        if (requester) {
            const result = !canceled && code === 0 ? answer?.result ?? null : null;
            const error = canceled ? "Request canceled."
                : code !== 0 ? "Assistant process failed."
                : answer?.error || (result === null ? "The assistant returned an invalid response." : "");
            if (local)
                root.documentInspected(requester, result, error);
            else {
                if (result && !error && settings)
                    root.metadataAuthErrors = Object.assign({}, root.metadataAuthErrors,
                        {[settings.provider]: ""});
                if (checkpoint)
                    root.documentCached(requester, checkpoint.documentFile, checkpoint.documentCache, checkpoint.documentBytes);
                root.completed(requester, result, error,
                    !canceled && code === 0 && answer?.errorKind === "authentication" ? settings : null);
            }
        }
    }
}
