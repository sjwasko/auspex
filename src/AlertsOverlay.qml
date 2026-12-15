import QtCore
import QtQuick
import QtQuick.Controls
import QtQuick.Dialogs
import QtQuick.Layouts
import "Style.js" as S
import "Format.js" as F
import "Episode.js" as E

// Every alert episode, this host's or the fleet's, with a diagnosis for the
// one picked: facts at once, then the AI's reading. F opens it, Esc closes.
Rectangle {
    id: root
    property real now: Date.now()
    property bool fleet: false
    property string category: "all"
    property string query: ""
    property var selected: null
    property var stored: []          // episodes from the history file
    property bool autoDiagnose: false // AUSPEX_DIALOG=alerts-diagnose, for screenshots
    readonly property var report: diagnoser.report
    readonly property bool hasReport: report && report.status !== undefined && report.status !== ""
                                      && report.episode !== undefined && selected !== null && report.key === selected.key

    visible: false
    color: theme.window
    z: 100

    function open(episode) {
        stored = history.episodes("", Date.now() / 1000 - 7 * 86400, Date.now() / 1000 + 60)
        visible = true
        if (episode) select(episode)
        else if (!selected && list.count) select(list.model[0])
        list.forceActiveFocus()
    }
    function close() { visible = false }
    function select(e) {
        selected = e
        if (!diagnoser.busy) diagnoser.loadCached(history.report(e.key) || "")
        if (autoDiagnose && diagnoser.available) { autoDiagnose = false; autoTimer.start() }
    }
    function matches(e) {
        if (!fleet && backend.current && e.host !== backend.current.name) return false
        if (category !== "all" && e.category !== category) return false
        if (query && (E.title(e) + " " + e.host + " " + (e.top || "")).toLowerCase().indexOf(query.toLowerCase()) < 0) return false
        return true
    }
    function hostFor(name) {
        for (var i = 0; i < backend.hosts.length; i++) if (backend.hosts[i].name === name) return backend.hosts[i]
        return null
    }
    // What the Diagnoser needs: the episode, the host, its numbers now, and
    // its history from 5 minutes before to 5 minutes after.
    function context(e) {
        var h = hostFor(e.host), hello = h ? h.hello : ({}), s = h && h.sample ? h.sample : ({})
        var from = e.start / 1000 - 300, to = Math.min(Date.now(), (e.active || !e.end ? Date.now() : e.end) + 300000) / 1000
        var gpu = history.gpuFor(e.host), q = gpu >= 0 ? history.query(gpu, from, to, 120) : ({})
        var host = { name: e.host }
        ;["cpu_model", "gpu_name", "gpu", "threads", "kernel", "cpu_governor", "cpu_epp", "throttle_kinds", "unified", "npu"]
            .forEach(function (k) { if (hello[k] !== undefined && hello[k] !== null) host[k] = hello[k] })
        var procs = (s.processes || []).slice(0, 12).map(function (p) {
            return { pid: p.pid, name: p.name, cmd: p.cmd, gpu: p.gpu, gpu_mem: p.gpu_mem, cpu: p.cpu, mem: p.mem }
        })
        return {
            episode: e, host: host,
            live: { cpu: s.cpu, gpu: s.gpu, memory: s.memory, throttling: s.throttling },
            processes: procs,
            window: { from: from, to: to, step: q.step, series: q.series || ({}) },
            summary: gpu >= 0 ? history.summary(gpu, from, to) : ({})
        }
    }

    Connections {
        target: diagnoser
        function onReportReady(key, json) { history.saveReport(key, json) }
    }
    Timer { interval: 1000; running: root.visible; repeat: true; onTriggered: root.now = Date.now() }
    // Screenshots: give the host and the history a few samples first.
    Timer { id: autoTimer; interval: 15000; onTriggered: if (root.selected) diagnoser.diagnose(root.context(root.selected)) }

    FileDialog {
        id: saveDialog
        title: qsTr("Save diagnosis as HTML")
        fileMode: FileDialog.SaveFile
        nameFilters: [qsTr("Web page (*.html)")]
        defaultSuffix: "html"
        currentFolder: StandardPaths.writableLocation(StandardPaths.DownloadLocation)
        onAccepted: {
            var err = diagnoser.saveHtml(selectedFile)
            saveNote.text = err ? err : qsTr("Saved %1").arg(decodeURIComponent(selectedFile.toString().replace(/^file:\/\//, "")))
            saveNote.ok = !err
        }
    }

    ColumnLayout {
        anchors.fill: parent
        spacing: 0

        // ------------------------------------------------------ title bar
        RowLayout {
            Layout.fillWidth: true
            Layout.preferredHeight: 64
            Layout.leftMargin: 20; Layout.rightMargin: 20
            spacing: 8
            PlainText { text: "✦"; color: theme.accentText; font.pixelSize: 20 }
            ColumnLayout {
                spacing: 1
                Layout.fillWidth: true
                PlainText { text: qsTr("Alerts and diagnosis"); color: theme.text; font.pixelSize: 20; font.weight: Font.DemiBold }
                PlainText { text: qsTr("Pick an alert to see what happened, then ask the AI why and what to do"); color: theme.dim; font.pixelSize: 12; elide: Text.ElideRight; Layout.fillWidth: true }
            }
            Chip { clickable: true; checked: !root.fleet; text: backend.current ? backend.current.name : qsTr("Host"); onClicked: root.fleet = false }
            Chip { clickable: true; checked: root.fleet; text: qsTr("Fleet"); onClicked: root.fleet = true }
            Item { width: 8 }
            Repeater {
                model: [{ id: "all", label: qsTr("All") }, { id: "thermal", label: qsTr("Heat") }, { id: "power", label: qsTr("Power") },
                        { id: "memory", label: qsTr("Memory") }, { id: "link", label: qsTr("Connection") }]
                Chip {
                    required property var modelData
                    clickable: true; checked: root.category === modelData.id; text: modelData.label
                    onClicked: root.category = modelData.id
                }
            }
            Item { width: 8 }
            Chip { clickable: true; text: qsTr("Close"); tip: qsTr("Back to the dashboard (Esc)"); onClicked: root.close() }
        }
        Rectangle { Layout.fillWidth: true; height: 1; color: theme.border }

        RowLayout {
            Layout.fillWidth: true
            Layout.fillHeight: true
            spacing: 0

            // ------------------------------------------------- the list
            ColumnLayout {
                Layout.fillWidth: false
                Layout.preferredWidth: 340
                Layout.maximumWidth: 340
                Layout.fillHeight: true
                Layout.margins: 14
                spacing: 10
                TextField {
                    id: search
                    Layout.fillWidth: true
                    placeholderText: qsTr("Search alerts, hosts, processes")
                    onTextChanged: root.query = text
                    Keys.onEscapePressed: { text = ""; list.forceActiveFocus() }
                }
                ListView {
                    id: list
                    Layout.fillWidth: true
                    Layout.fillHeight: true
                    clip: true
                    spacing: 6
                    focus: true
                    // Only while open: hosts' alerts change every few seconds.
                    model: root.visible ? E.merge(backend.episodes, root.stored).filter(root.matches) : []
                    section.property: "active"
                    section.delegate: PlainText {
                        required property string section
                        text: section === "true" ? qsTr("ACTIVE NOW") : qsTr("EARLIER")
                        color: theme.faint; font.pixelSize: 10; font.weight: Font.DemiBold; font.letterSpacing: 1
                        topPadding: 6; bottomPadding: 2
                    }
                    delegate: AlertCard {
                        required property var modelData
                        width: ListView.view.width
                        episode: modelData
                        now: root.now
                        showHost: root.fleet
                        selected: root.selected !== null && root.selected.key === modelData.key
                        onClicked: root.select(modelData)
                    }
                    // Opened before anything happened: show the first alert once there is one.
                    onCountChanged: if (root.visible && root.selected === null && count > 0) root.select(model[0])
                    Keys.onUpPressed: if (currentIndex > 0) { currentIndex--; root.select(model[currentIndex]) }
                    Keys.onDownPressed: if (currentIndex < count - 1) { currentIndex++; root.select(model[currentIndex]) }
                    Keys.onReturnPressed: if (root.selected && diagnoser.available && !diagnoser.busy) diagnoser.diagnose(root.context(root.selected))
                    PlainText {
                        anchors.centerIn: parent
                        visible: list.count === 0
                        text: qsTr("No alerts in the last 7 days")
                        color: theme.faint; font.pixelSize: 13
                    }
                }
            }
            Rectangle { Layout.fillHeight: true; width: 1; color: theme.border }

            // ----------------------------------------------- the detail
            Flickable {
                id: detail
                Layout.fillWidth: true
                Layout.fillHeight: true
                clip: true
                contentHeight: detailColumn.implicitHeight + 40
                boundsBehavior: Flickable.StopAtBounds
                ScrollBar.vertical: ScrollBar {}

                PlainText {
                    anchors.centerIn: parent
                    visible: root.selected === null
                    text: qsTr("Pick an alert on the left")
                    color: theme.faint; font.pixelSize: 14
                }

                ColumnLayout {
                    id: detailColumn
                    visible: root.selected !== null
                    x: 24; y: 20
                    width: detail.width - 48
                    spacing: 14

                    // The episode itself.
                    Rectangle {
                        Layout.fillWidth: true
                        implicitHeight: episodeCol.implicitHeight + 32
                        radius: theme.radius
                        color: theme.panel
                        border.color: S.tint(E.tone(root.selected, theme), 0.5)
                        ColumnLayout {
                            id: episodeCol
                            anchors { left: parent.left; right: parent.right; top: parent.top; margins: 16 }
                            spacing: 6
                            RowLayout {
                                spacing: 8
                                Chip { text: root.selected ? root.selected.host : ""; fontSize: 11; strong: true }
                                Chip {
                                    visible: root.selected !== null
                                    dot: true; fontSize: 11
                                    tone: E.tone(root.selected, theme)
                                    text: root.selected && root.selected.active ? qsTr("Active now") : qsTr("Ended")
                                }
                                Item { Layout.fillWidth: true }
                                Chip {
                                    visible: diagnoser.busy
                                    clickable: true; text: qsTr("Cancel")
                                    onClicked: diagnoser.cancel()
                                }
                                Chip {
                                    id: diagnoseButton
                                    clickable: diagnoser.available && !diagnoser.busy
                                    strong: true; fontSize: 13
                                    implicitHeight: 34
                                    tone: diagnoser.available ? theme.accentText : theme.faint
                                    text: diagnoser.busy ? diagnoser.stage || qsTr("Diagnosing…")
                                          : root.hasReport && root.report.status === "done" ? qsTr("✦ Diagnose again") : qsTr("✦ Diagnose with AI")
                                    tip: diagnoser.available ? qsTr("Ask %1 (Enter)").arg(diagnoser.engineLabel)
                                                             : qsTr("Set up the AI in ~/.config/auspex/ai.conf (see the README)")
                                    onClicked: diagnoser.diagnose(root.context(root.selected))
                                }
                            }
                            PlainText {
                                text: E.title(root.selected)
                                color: theme.text; font.pixelSize: 20; font.weight: Font.DemiBold
                                Layout.fillWidth: true; wrapMode: Text.Wrap
                            }
                            PlainText {
                                text: root.selected ? [F.when(root.selected.start), E.span(root.selected, root.now)].join(" · ") : ""
                                color: theme.dim; font.pixelSize: 12
                            }
                            PlainText {
                                visible: text !== ""
                                text: root.selected ? E.detail(root.selected) : ""
                                color: theme.dim; font.pixelSize: 12
                                Layout.fillWidth: true; wrapMode: Text.Wrap
                            }
                        }
                    }

                    // Progress, and errors said plainly.
                    RowLayout {
                        visible: diagnoser.busy
                        spacing: 10
                        BusyIndicator { running: diagnoser.busy; implicitWidth: 26; implicitHeight: 26 }
                        PlainText { text: diagnoser.stage; color: theme.dim; font.pixelSize: 13 }
                    }
                    PlainText {
                        visible: root.hasReport && diagnoser.error !== "" && !diagnoser.busy
                        text: qsTr("The AI didn't answer: %1").arg(diagnoser.error)
                        color: theme.bad; font.pixelSize: 13
                        Layout.fillWidth: true; wrapMode: Text.Wrap
                    }

                    // The verdict.
                    Rectangle {
                        visible: root.hasReport && root.report.status === "done"
                        Layout.fillWidth: true
                        implicitHeight: verdictCol.implicitHeight + 32
                        radius: theme.radius
                        color: S.tint(root.riskTone, 0.08)
                        border.color: S.tint(root.riskTone, 0.45)
                        ColumnLayout {
                            id: verdictCol
                            anchors { left: parent.left; right: parent.right; top: parent.top; margins: 16 }
                            spacing: 8
                            RowLayout {
                                spacing: 8
                                Layout.fillWidth: true
                                Chip { tone: root.riskTone; strong: true; fontSize: 11; text: qsTr("%1 risk").arg(root.upper(root.report.risk)) }
                                Chip { fontSize: 11; text: qsTr("%1 confidence").arg(root.upper(root.report.confidence)) }
                                Item { Layout.fillWidth: true }
                                PlainText {
                                    text: [root.report.model || root.report.engine, root.report.latencyMs ? F.num(root.report.latencyMs / 1000, 1) + " s" : "",
                                           root.report.createdAt ? F.when(root.report.createdAt) : ""].filter(function (s) { return s }).join(" · ")
                                    color: theme.faint; font.pixelSize: 11
                                }
                            }
                            PlainText { text: root.report.headline || ""; color: theme.text; font.pixelSize: 18; font.weight: Font.DemiBold; Layout.fillWidth: true; wrapMode: Text.Wrap }
                            PlainText { text: root.report.summary || ""; color: theme.text; font.pixelSize: 13; lineHeight: 1.3; Layout.fillWidth: true; wrapMode: Text.Wrap }
                        }
                    }

                    // Facts: measured, not guessed. Shown before the AI answers.
                    ReportHeading { visible: root.hasReport && (root.report.facts || []).length > 0; text: qsTr("WHAT WAS MEASURED") }
                    Flow {
                        visible: root.hasReport
                        Layout.fillWidth: true
                        spacing: 8
                        Repeater {
                            model: root.hasReport ? (root.report.facts || []).concat(root.report.evidence || []) : []
                            Rectangle {
                                required property var modelData
                                width: Math.min(260, Math.max(150, factCol.implicitWidth + 24)); height: factCol.implicitHeight + 18
                                radius: Math.min(8, theme.radius)
                                color: theme.panel; border.color: theme.border
                                Column {
                                    id: factCol
                                    x: 12; y: 9; width: parent.width - 24
                                    spacing: 2
                                    PlainText { width: parent.width; text: modelData.label || ""; color: theme.dim; font.pixelSize: 11; elide: Text.ElideRight }
                                    PlainText {
                                        width: parent.width; text: modelData.value || ""; font.pixelSize: 14; font.weight: Font.DemiBold; wrapMode: Text.Wrap
                                        color: modelData.tone === "bad" ? theme.bad : modelData.tone === "warn" ? theme.warn : modelData.tone === "good" ? theme.good : theme.text
                                    }
                                }
                            }
                        }
                    }

                    ReportHeading { visible: root.done && (root.report.root_causes || []).length > 0; text: qsTr("WHY IT HAPPENED") }
                    Repeater {
                        model: root.done ? root.report.root_causes || [] : []
                        RowLayout {
                            required property var modelData
                            required property int index
                            Layout.fillWidth: true
                            spacing: 12
                            Rectangle {
                                Layout.alignment: Qt.AlignTop
                                width: 26; height: 26; radius: 13
                                color: theme.panelRaised; border.color: theme.border
                                PlainText { anchors.centerIn: parent; text: index + 1; color: theme.dim; font.pixelSize: 12; font.weight: Font.DemiBold }
                            }
                            ColumnLayout {
                                Layout.fillWidth: true
                                spacing: 2
                                PlainText { text: modelData.title || ""; color: theme.text; font.pixelSize: 14; font.weight: Font.DemiBold; Layout.fillWidth: true; wrapMode: Text.Wrap }
                                PlainText { text: modelData.explanation || ""; color: theme.dim; font.pixelSize: 13; lineHeight: 1.25; Layout.fillWidth: true; wrapMode: Text.Wrap }
                            }
                        }
                    }

                    ReportHeading { visible: root.done && (root.report.actions || []).length > 0; text: qsTr("WHAT TO DO") }
                    Repeater {
                        model: root.done ? root.report.actions || [] : []
                        Rectangle {
                            required property var modelData
                            Layout.fillWidth: true
                            implicitHeight: actionCol.implicitHeight + 28
                            radius: theme.radius
                            color: theme.panel; border.color: theme.border
                            ColumnLayout {
                                id: actionCol
                                anchors { left: parent.left; right: parent.right; top: parent.top; margins: 14 }
                                spacing: 6
                                RowLayout {
                                    Layout.fillWidth: true
                                    spacing: 8
                                    Chip {
                                        fontSize: 10; strong: true
                                        tone: modelData.priority === "immediate" ? theme.bad : modelData.priority === "short_term" ? theme.warn : theme.cpu
                                        text: modelData.priority === "immediate" ? qsTr("NOW") : modelData.priority === "short_term" ? qsTr("SOON") : qsTr("LATER")
                                    }
                                    PlainText { text: modelData.title || ""; color: theme.text; font.pixelSize: 14; font.weight: Font.DemiBold; Layout.fillWidth: true; wrapMode: Text.Wrap }
                                    Chip { visible: !!modelData.impact; tone: theme.good; fontSize: 11; text: modelData.impact || ""; Layout.maximumWidth: 320 }
                                }
                                PlainText { visible: !!modelData.rationale; text: modelData.rationale || ""; color: theme.dim; font.pixelSize: 13; lineHeight: 1.25; Layout.fillWidth: true; wrapMode: Text.Wrap }
                                Rectangle {
                                    visible: !!modelData.command
                                    Layout.fillWidth: true
                                    implicitHeight: cmd.implicitHeight + 20
                                    radius: Math.min(6, theme.radius)
                                    color: theme.graphBack; border.color: theme.border
                                    PlainText {
                                        id: cmd
                                        anchors { left: parent.left; right: copyCmd.left; verticalCenter: parent.verticalCenter; leftMargin: 12; rightMargin: 8 }
                                        text: modelData.command || ""
                                        color: theme.text; font.family: "monospace"; font.pixelSize: 12; wrapMode: Text.WrapAnywhere
                                    }
                                    Chip {
                                        id: copyCmd
                                        property bool copied: false
                                        anchors { right: parent.right; verticalCenter: parent.verticalCenter; rightMargin: 8 }
                                        clickable: true; fontSize: 11
                                        text: copied ? qsTr("Copied") : qsTr("Copy")
                                        tip: qsTr("Read it before you run it")
                                        onClicked: { diagnoser.copyText(modelData.command); copied = true }
                                    }
                                }
                                PlainText { visible: !!modelData.tradeoff; text: qsTr("Trade-off: %1").arg(modelData.tradeoff || ""); color: theme.faint; font.pixelSize: 12; Layout.fillWidth: true; wrapMode: Text.Wrap }
                            }
                        }
                    }

                    ReportHeading { visible: root.done && (root.report.verify || []).length > 0; text: qsTr("HOW TO TELL IT WORKED") }
                    Repeater {
                        model: root.done ? root.report.verify || [] : []
                        RowLayout {
                            required property var modelData
                            Layout.fillWidth: true
                            spacing: 8
                            PlainText { text: "✓"; color: theme.good; font.pixelSize: 13; Layout.alignment: Qt.AlignTop }
                            PlainText { text: modelData; color: theme.text; font.pixelSize: 13; Layout.fillWidth: true; wrapMode: Text.Wrap }
                        }
                    }

                    // Keep it.
                    RowLayout {
                        visible: root.hasReport
                        Layout.topMargin: 6
                        spacing: 8
                        Chip {
                            clickable: true; strong: true; text: qsTr("Save as HTML…")
                            onClicked: {
                                saveDialog.selectedFile = saveDialog.currentFolder + "/" + diagnoser.suggestedFileName()
                                saveDialog.open()
                            }
                        }
                        Chip {
                            id: copyMd
                            property bool copied: false
                            clickable: true; text: copied ? qsTr("Copied") : qsTr("Copy as Markdown")
                            onClicked: { diagnoser.copyText(diagnoser.markdown()); copied = true }
                        }
                        PlainText {
                            id: saveNote
                            property bool ok: true
                            color: ok ? theme.good : theme.bad; font.pixelSize: 12
                            Layout.fillWidth: true; elide: Text.ElideMiddle
                        }
                    }
                    PlainText {
                        visible: root.done
                        text: qsTr("Commands are suggestions from an AI: read each one before you run it.")
                        color: theme.faint; font.pixelSize: 11
                    }
                }
            }
        }
    }

    readonly property bool done: hasReport && report.status === "done"
    readonly property color riskTone: report && report.risk === "high" ? theme.bad : report && report.risk === "medium" ? theme.warn : theme.good
    function upper(s) { return (s || "").toString().toUpperCase() }

    onSelectedChanged: { saveNote.text = ""; copyMd.copied = false }
    onVisibleChanged: if (!visible) search.text = ""
}
