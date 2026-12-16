pragma ComponentBehavior: Bound

import QtQuick
import qs.Commons
import qs.Commons as Commons
import qs.Ui
import "Search.js" as Search

// Search panel for the bundled law dictionary. Fully offline. Nothing loads
// until the first open: the index (data/LawIndex-1.js ... LawIndex-5.js) is imported then, and a
// definition shard (data/defs-*.js) is imported only when a result in that
// shard is opened. Both use Qt.createQmlObject with a JS-module import, so the
// plugin starts no other program and reads no file itself.
//
// Tabs: Home, Famous, A-Z, Quiz. Famous is a short curated list of well-known
// terms (Famous.js, opened the first time the Famous tab is shown).
//
// Keys: type to search; Down or Up moves through a list; Enter opens the
// detail; Left, Backspace or Esc goes back. Esc clears the search, and Esc
// on an empty search closes the panel. Ctrl+Left or Ctrl+Right moves between
// tabs (plain Tab still switches bar panels).
Panel {
    id: root
    moduleName: "io.github.advocu.law-dictionary"
    manageIpc: false

    property var anchorItem: null
    property var hostWidget: null

    readonly property color textColor: root.barForeground
    readonly property color bodyText: Qt.rgba(root.textColor.r, root.textColor.g, root.textColor.b, 0.90)
    readonly property color secondaryText: Qt.rgba(root.textColor.r, root.textColor.g, root.textColor.b, 0.70)
    readonly property color accentColor: Commons.Color.accent
    readonly property color warnColor: Commons.Color.warning
    // Style.font is an untyped object to qmllint; reading it through var keeps lint quiet.
    readonly property var fontTokens: Style.font
    readonly property string fontFamily: root.bar ? root.bar.fontFamily : Style.font.family

    property var store: null
    property bool storeFailed: false
    property var clock: null
    property var todayTerms: []
    property var famousItems: null
    property var shardCache: ({})
    property var shardFailed: ({})
    property int searchLogCount: 0

    readonly property bool ready: !!(root.store && root.store.index)
    readonly property string loadError: root.storeFailed
        ? "The dictionary index (data/LawIndex-1.js to LawIndex-5.js) is missing from this install."
        : (root.store && root.store.error ? root.store.error : "")

    property string query: ""
    property var results: []
    property int selectedIndex: -1
    property var detail: null
    property var detailView: null
    property int detailFromIndex: -1

    property string tab: "home"
    property string azLetter: ""
    property var shuffled: null
    property var quizPool: null
    property var playQ: null
    property int playScore: 0
    property int playAsked: 0
    property int playPicked: -1
    property string copyFlash: ""

    readonly property bool browsing: root.query.trim() === "" && !root.detail
    readonly property var tabNames: ["home", "famous", "az", "quiz"]

    // Cold-bind one-shot: time from the first open to the first frame where
    // the Home list is bound and has items. Later opens log nothing. The end
    // prefers frameSwapped; if that signal never arrives the next event-loop
    // turn logs it. No Timer.
    property bool coldLogged: false
    property var coldStartMs: 0
    property bool awaitingFrame: false

    function markColdStart() {
        if (!root.coldLogged && !root.coldStartMs)
            root.coldStartMs = Date.now()
    }

    function logColdBind() {
        if (root.coldLogged || !root.coldStartMs) return
        root.coldLogged = true
        root.awaitingFrame = false
        console.log("law-dictionary cold_bind_ms=" + Math.round(Date.now() - root.coldStartMs))
    }

    function onListBound() {
        if (root.coldLogged || !root.coldStartMs) return
        if (!root.awaitingFrame && root.Window.window) {
            root.awaitingFrame = true
            Qt.callLater(function() { root.logColdBind() })
            return
        }
        if (!root.awaitingFrame)
            root.logColdBind()
    }

    function onOpenedNow() {
        root.markColdStart()
        root.requestIndex()
        root.refreshTodayTerms()
        if ((homeTermRepeater && homeTermRepeater.count > 0) || (resultsView && resultsView.count > 0))
            root.onListBound()
    }

    onOpenedChanged: {
        if (root.opened) {
            root.onOpenedNow()
        } else {
            root.selectedIndex = -1
            copyTimer.stop()
            root.copyFlash = ""
        }
    }

    Component.onCompleted: {
        if (root.opened)
            root.onOpenedNow()
    }

    Connections {
        target: root.Window.window
        enabled: root.awaitingFrame
        function onFrameSwapped() { root.logColdBind() }
    }

    onClockChanged: root.refreshTodayTerms()

    function open() {
        if (!root.opened)
            root.markColdStart()
        root.requestIndex()
        root.controller.show()
    }

    function close() {
        root.selectedIndex = -1
        copyTimer.stop()
        root.copyFlash = ""
        root.controller.hide()
    }

    function switchPanel(direction) {
        if (root.bar && typeof root.bar.switchPanelFrom === "function")
            return root.bar.switchPanelFrom(root.hostWidget || root, direction)
        return false
    }

    function visibleTabNames() {
        return root.tabNames
    }

    function selectTab(name) {
        if (root.tabNames.indexOf(name) < 0) name = "home"
        root.tab = name
        root.detail = null
        root.detailView = null
        root.selectedIndex = -1
        if (name !== "az") root.azLetter = ""
        if (name === "famous") root.requestFamous()
        if (name === "quiz" && !root.playQ) root.startPlay()
        root.refreshBrowse()
    }

    function cycleTab(dir) {
        var tabs = root.tabNames
        var i = 0
        for (var k = 0; k < tabs.length; k++) if (tabs[k] === root.tab) i = k
        var n = tabs.length
        root.selectTab(tabs[((i + dir) % n + n) % n])
    }

    function runSearch() {
        root.selectedIndex = -1
        if (root.ready && root.query.trim() !== "") {
            var t0 = Date.now()
            root.results = Search.search(root.store.index, root.query)
            if (root.searchLogCount < 10) {
                root.searchLogCount = root.searchLogCount + 1
                console.info("law-dictionary search_ms=" + (Date.now() - t0) + " results=" + root.results.length)
            }
        } else {
            root.refreshBrowse()
        }
        root.refreshTodayTerms()
    }

    function refreshBrowse() {
        if (!root.ready || root.query.trim() !== "") return
        if (root.tab === "famous")
            root.results = Search.asResults(root.famousItems || [])
        else if (root.tab === "az" && root.azLetter)
            root.results = Search.asResults(Search.entriesWithLetter(root.store.index, root.azLetter))
        else
            root.results = []
    }

    function dateNow() {
        return root.clock ? root.clock : new Date()
    }

    function refreshTodayTerms() {
        if (!(root.ready && root.query.trim() === "")) {
            root.todayTerms = []
            return
        }
        root.todayTerms = Search.termsOfTheDay(root.store.index.items, root.dateNow(), root.todayCount)
    }

    // The DATA of an imported JS module, read through an untyped parameter.
    function moduleData(holder) {
        return holder ? holder.data : null
    }

    // Joins the five index parts (p1 ... p5 of the importer) back into one
    // index object: the header fields of part 1, then the rows of parts 1-5
    // in order. Returns null if a part is missing.
    function joinIndex(holder) {
        if (!holder) return null
        var parts = [holder.p1, holder.p2, holder.p3, holder.p4, holder.p5]
        var first = parts[0]
        if (!first) return null
        var out = {}
        for (var k in first) if (k !== "rows") out[k] = first[k]
        var rows = []
        for (var p = 0; p < parts.length; p++) {
            if (!parts[p] || !parts[p].rows) return null
            rows = rows.concat(parts[p].rows)
        }
        out.rows = rows
        return out
    }

    function requestIndex() {
        if (root.store || root.storeFailed) return
        var importer = null
        try {
            importer = Qt.createQmlObject(
                'import QtQuick; import "data/LawIndex-1.js" as L1; import "data/LawIndex-2.js" as L2; import "data/LawIndex-3.js" as L3; import "data/LawIndex-4.js" as L4; import "data/LawIndex-5.js" as L5; QtObject { readonly property var p1: L1.DATA; readonly property var p2: L2.DATA; readonly property var p3: L3.DATA; readonly property var p4: L4.DATA; readonly property var p5: L5.DATA }',
                root,
                Qt.resolvedUrl("Panel.qml").toString()
            )
        } catch (e) {
            root.storeFailed = true
            return
        }
        if (!importer) {
            root.storeFailed = true
            return
        }
        var started = Date.now()
        var data = root.joinIndex(importer)
        if (!Search.validIndexData(data)) {
            storeHolder.error = "The dictionary index is missing or has an unknown format."
            root.store = storeHolder
            return
        }
        var importMs = Date.now() - started
        storeHolder.index = Search.buildIndex(data)
        storeHolder.entryCount = data.rows.length
        storeHolder.loadMs = Date.now() - started
        console.info("law-dictionary: index import_ms=" + importMs + " build_ms=" + (storeHolder.loadMs - importMs)
            + " entries=" + storeHolder.entryCount)
        root.store = storeHolder
        root.runSearch()
        root.refreshTodayTerms()
    }

    // Resolves the curated list in Famous.js against the index, once. Terms
    // that are not headwords in the index are skipped. Opened on first use of
    // the Famous tab, so nothing extra loads at startup.
    function requestFamous() {
        if (root.famousItems || !root.ready) return
        var list = []
        try {
            var importer = Qt.createQmlObject(
                'import QtQuick; import "Famous.js" as FM; QtObject { readonly property var data: FM.TERMS }',
                root,
                Qt.resolvedUrl("Panel.qml").toString()
            )
            list = root.moduleData(importer) || []
        } catch (e) {
            list = []
        }
        root.famousItems = Search.famousItems(root.store.index, list)
    }

    // Opens one definition shard the first time a result in it needs its
    // meaning, then keeps it in memory. Returns the shard data (meanings and
    // source lines), or null if the shard is missing or malformed (remembered,
    // not retried).
    function shardEntries(name) {
        if (root.shardCache[name]) return root.shardCache[name]
        if (root.shardFailed[name]) return null
        var file = Search.shardFile(name)
        if (!file) {
            root.shardFailed[name] = true
            return null
        }
        var started = Date.now()
        var importer = null
        try {
            importer = Qt.createQmlObject(
                Search.shardImportSource(file),
                root,
                Qt.resolvedUrl("Panel.qml").toString()
            )
        } catch (e) {
            root.shardFailed[name] = true
            return null
        }
        var data = root.moduleData(importer)
        if (!Search.validShardData(data, name)) {
            root.shardFailed[name] = true
            return null
        }
        root.shardCache[name] = data
        console.info("law-dictionary: shard_open_ms=" + (Date.now() - started) + " shard=" + name)
        return data
    }

    function select(index) {
        if (index < 0 || root.results.length === 0) {
            root.selectedIndex = -1
            searchField.forceActiveFocus()
            return
        }
        root.selectedIndex = Math.min(index, root.results.length - 1)
        resultsView.forceActiveFocus()
        resultsView.positionViewAtIndex(root.selectedIndex, ListView.Contain)
    }

    function openDetail(item, fromIndex) {
        if (!item) return
        var defs = root.shardEntries(item.shard)
        root.detailView = Search.detailView(item, defs)
        root.detail = item
        root.detailFromIndex = fromIndex
        detailFlick.contentY = 0
        keyCatcher.forceActiveFocus()
    }

    function closeDetail() {
        root.detail = null
        root.detailView = null
        if (root.detailFromIndex >= 0 && root.detailFromIndex < root.results.length) root.select(root.detailFromIndex)
        else searchField.forceActiveFocus()
    }

    function clearOrClose() {
        if (root.detail) {
            root.closeDetail()
        } else if (root.query.length > 0) {
            searchField.text = ""
            searchField.forceActiveFocus()
        } else {
            root.close()
        }
    }

    function typeIntoSearch(text) {
        root.detail = null
        root.detailView = null
        if (text === "\b") searchField.text = searchField.text.substring(0, Math.max(0, searchField.text.length - 1))
        else searchField.text += text
        searchField.forceActiveFocus()
    }

    function scrollDetail(dy) {
        var step = Style.space(48)
        var maxY = Math.max(0, detailFlick.contentHeight - detailFlick.height)
        detailFlick.contentY = Math.max(0, Math.min(maxY, detailFlick.contentY + dy * step))
    }

    function handleCtrlTab(event) {
        if (!(event.modifiers & Qt.ControlModifier)) return false
        if (event.key === Qt.Key_Left || event.key === Qt.Key_Backtab) {
            root.cycleTab(-1); event.accepted = true; return true
        }
        if (event.key === Qt.Key_Right || event.key === Qt.Key_Tab) {
            root.cycleTab(1); event.accepted = true; return true
        }
        return false
    }

    function shuffleTerm() {
        if (!root.ready) return
        root.shuffled = Search.pickRandom(root.store.index.items)
    }

    // The quiz draws from every shard, so the first visit to the Quiz tab
    // opens the shards not opened yet (later visits open nothing new). Each
    // question is a headword; the three choices are the full meanings of that
    // headword and of two others, exactly as the shards hold them.
    function startPlay() {
        if (!root.ready) return
        if (!root.quizPool) {
            var t0 = Date.now()
            var shards = root.store.index.shards
            var pool = []
            var items = root.store.index.items
            for (var s = 0; s < shards.length; s++) {
                var name = shards[s].name
                var data = root.shardEntries(name)
                if (!data) continue
                for (var i = 0; i < items.length; i++) {
                    var it = items[i]
                    if (it.shard !== name) continue
                    var m = data.meanings[it.pos]
                    if (m) pool.push({ id: it.id, term: it.term, shard: name, meaning: m })
                }
            }
            root.quizPool = pool
            console.info("law-dictionary: quiz_pool_ms=" + (Date.now() - t0) + " entries=" + pool.length)
        }
        root.playQ = Search.playQuestion(root.quizPool, null)
        root.playPicked = -1
    }

    function pickPlay(index) {
        if (!root.playQ || root.playPicked >= 0) return
        root.playPicked = index
        root.playAsked = root.playAsked + 1
        if (root.playQ.choices[index] && root.playQ.choices[index].correct)
            root.playScore = root.playScore + 1
    }

    function copyDetail() {
        if (!root.detailView) return
        clipper.text = root.detailView.copyText
        clipper.selectAll()
        clipper.copy()
        root.copyFlash = "Copied"
        copyTimer.restart()
    }

    Item {
        id: storeHolder
        visible: false
        property var index: null
        property int entryCount: 0
        property real loadMs: 0
        property string error: ""
    }

    TextEdit {
        id: clipper
        width: 1
        height: 1
        visible: true
        opacity: 0
        readOnly: true
        textFormat: TextEdit.PlainText
        wrapMode: TextEdit.NoWrap
    }

    // Starts only on Copy and stops itself after one tick.
    Timer {
        id: copyTimer
        interval: 1200
        repeat: false
        onTriggered: root.copyFlash = ""
    }

    component QuietLabel: Text {
        width: parent ? parent.width : 0
        textFormat: Text.PlainText
        wrapMode: Text.WordWrap
        color: root.secondaryText
        font.family: root.fontFamily
        font.pixelSize: root.fontNote
    }

    component BodyText: Text {
        width: parent ? parent.width : 0
        textFormat: Text.PlainText
        wrapMode: Text.WordWrap
        color: root.bodyText
        font.family: root.fontFamily
        font.pixelSize: root.fontMeaning
    }

    readonly property int desiredWidth: Style.space(1120)
    readonly property int desiredInnerHeight: Style.space(880)

    // One spacing scale and one type scale, as in Latin Maxims. A short body
    // slot is "compact": smaller gaps and type so every Home block stays whole.
    readonly property bool compact: bodySlot.height < Style.space(520)
    readonly property int gapLine: Style.space(4)
    readonly property int gapPara: Style.space(8)
    readonly property int gapBlock: root.compact ? Style.space(12) : Style.space(20)
    readonly property int gapBlockMax: Style.space(56)
    readonly property int gapChrome: Style.space(12)

    readonly property int fontHero: root.compact ? root.fontTokens.heading : root.fontTokens.display
    readonly property int fontHeroMeaning: root.compact ? root.fontTokens.title : root.fontTokens.heading
    readonly property int fontDetailLemma: root.compact ? Math.round(root.fontTokens.display * 1.5) : (root.fontTokens.display * 2)
    readonly property int fontLemma: root.fontTokens.heading
    readonly property int fontMeaning: root.fontTokens.title
    readonly property int fontControl: root.fontTokens.title
    readonly property int fontIntro: root.fontTokens.title
    readonly property int fontNote: root.fontTokens.body
    readonly property int fontFine: root.fontTokens.bodySmall
    // 3 to 5 terms of the day, fewer on a shorter slot so they stay readable.
    readonly property int todayCount: {
        var h = bodySlot.height
        if (h >= Style.space(700)) return 5
        if (h >= Style.space(620)) return 4
        return 3
    }

    onTodayCountChanged: if (root.opened) root.refreshTodayTerms()

    function formatCount(n) {
        return String(n).replace(/\B(?=(\d{3})+(?!\d))/g, ",")
    }

    KeyboardPanel {
        id: panel
        anchorItem: root.anchorItem
        owner: root.hostWidget || root
        bar: root.bar
        open: root.opened
        focusTarget: searchField
        contentWidth: panel.fittedContentWidth(root.desiredWidth)
        contentHeight: panel.fittedContentHeight(root.desiredInnerHeight)

        PanelKeyCatcher {
            id: keyCatcher
            anchors.fill: parent
            blocked: searchField.activeFocus || resultsView.activeFocus
            onCloseRequested: root.clearOrClose()
            onTabRequested: function(direction) { root.switchPanel(direction) }
            onMoveRequested: function(dx, dy) {
                if (root.detail) {
                    if (dx < 0) root.closeDetail()
                    else if (dy !== 0) root.scrollDetail(dy)
                }
            }
            onTextKey: function(text, modifiers) {
                if (modifiers & (Qt.ControlModifier | Qt.AltModifier | Qt.MetaModifier)) return
                if (text === "\b" && root.detail) root.closeDetail()
                else if (text.charCodeAt(0) >= 32 || text === "\b") root.typeIntoSearch(text)
            }
        }

        Item {
            id: inner
            anchors.fill: parent
            anchors.margins: Style.space(20)
            clip: true

            Column {
                id: topChrome
                anchors.top: parent.top
                width: parent.width
                spacing: root.gapChrome

                TextField {
                    id: searchField
                    width: parent.width
                    placeholderText: "Search a legal term or English word"
                    foreground: root.textColor
                    font.family: root.fontFamily
                    font.pixelSize: root.fontTokens.title
                    maximumLength: 120
                    onTextChanged: {
                        root.query = text
                        root.detail = null
                        root.detailView = null
                        root.runSearch()
                    }
                    Keys.onPressed: function(event) {
                        if (root.handleCtrlTab(event)) return
                        if (event.key === Qt.Key_Escape) {
                            root.clearOrClose()
                            event.accepted = true
                        } else if (event.key === Qt.Key_Down || event.key === Qt.Key_Up) {
                            if (root.results.length > 0) root.select(event.key === Qt.Key_Down ? 0 : root.results.length - 1)
                            event.accepted = true
                        } else if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter) {
                            if (root.results.length > 0) root.openDetail(root.results[0].entry, 0)
                            else if (root.todayTerms.length > 0 && root.tab === "home") root.openDetail(root.todayTerms[0], -1)
                            event.accepted = true
                        } else if (event.key === Qt.Key_Tab || event.key === Qt.Key_Backtab) {
                            root.switchPanel(event.key === Qt.Key_Backtab ? -1 : 1)
                            event.accepted = true
                        }
                    }
                }

                Row {
                    id: tabRow
                    width: parent.width
                    spacing: root.gapPara
                    visible: root.ready && root.loadError === ""

                    Repeater {
                        model: root.tabNames
                        delegate: Button {
                            id: tabBtn
                            required property var modelData
                            text: tabBtn.modelData === "az" ? "A-Z" : tabBtn.modelData.charAt(0).toUpperCase() + tabBtn.modelData.slice(1)
                            bordered: root.tab === tabBtn.modelData
                            foreground: root.tab === tabBtn.modelData ? root.accentColor : root.textColor
                            fontFamily: root.fontFamily
                            fontSize: root.fontControl
                            onClicked: root.selectTab(tabBtn.modelData)
                        }
                    }
                }

                QuietLabel {
                    visible: !root.detail && (root.loadError !== "" || (!root.ready && root.loadError === "")
                        || ((root.query.trim() !== "" || (root.tab === "az" && root.azLetter !== "") || root.tab === "famous") && root.results.length === 0))
                    text: root.loadError !== "" ? root.loadError
                        : !root.ready ? "Loading\u2026"
                        : root.query.trim() !== "" ? "No terms match \u201c" + root.query.trim() + "\u201d."
                        : root.tab === "famous" ? "No famous terms in this install."
                        : "No terms under this letter."
                    color: root.loadError !== "" ? root.warnColor : root.secondaryText
                    font.pixelSize: root.fontTokens.body
                }
            }

            Item {
                id: bodySlot
                objectName: "bodySlot"
                anchors.top: topChrome.bottom
                anchors.bottom: creditLine.top
                anchors.topMargin: root.gapChrome
                anchors.bottomMargin: root.gapChrome
                width: parent.width
                clip: true

                // ---- Home
                // One flat column. Every gap between blocks (intro, heading,
                // each term, Shuffle, credits) is the same value: gapBlock, or
                // the same larger value for all of them when the slot is taller
                // than the content (capped at gapBlockMax). On a short slot the
                // gap may shrink as far as gapPara so every block stays fully
                // visible at rest, instead of leaving a line sliced at the edge.
                Flickable {
                    id: homeFlick
                    objectName: "homeFlick"
                    anchors.fill: parent
                    visible: root.ready && root.browsing && root.tab === "home"
                    clip: true
                    boundsBehavior: Flickable.StopAtBounds
                    contentWidth: width
                    contentHeight: homeCol.implicitHeight
                    interactive: contentHeight > height

                    readonly property int homeBlockCount: {
                        var n = 0
                        var kids = homeCol.children
                        for (var i = 0; i < kids.length; i++) {
                            var c = kids[i]
                            if (c && c.visible && c.height > 1) n++
                        }
                        return n
                    }
                    readonly property int homeBlockHeight: {
                        var h = 0
                        var kids = homeCol.children
                        for (var i = 0; i < kids.length; i++) {
                            var c = kids[i]
                            if (c && c.visible && c.height > 1) h += c.height
                        }
                        return h
                    }
                    readonly property int homeGap: {
                        var gaps = Math.max(1, homeFlick.homeBlockCount - 1)
                        var fit = Math.floor((homeFlick.height - homeFlick.homeBlockHeight) / gaps)
                        if (fit >= root.gapBlock)
                            return Math.min(root.gapBlockMax, fit)
                        return Math.max(root.gapPara, Math.min(root.gapBlock, fit))
                    }

                    Column {
                        id: homeCol
                        objectName: "homeCol"
                        width: homeFlick.width
                        spacing: homeFlick.homeGap

                        Column {
                            id: homeIntro
                            width: parent.width
                            spacing: root.gapPara

                            QuietLabel {
                                font.pixelSize: root.fontIntro
                                color: root.bodyText
                                text: "Type a legal term, or English words such as \u201cburden of proof\u201d. Open a result to read its meaning. Ctrl+Left or Ctrl+Right moves between the tabs."
                            }

                            QuietLabel {
                                font.pixelSize: root.fontIntro
                                color: root.bodyText
                                text: "Find a term by its spelling or by an English word, read what it means, and browse the Famous tab or A-Z. This is a historical dictionary of legal terms."
                            }
                        }

                        Text {
                            id: homeTodayLabel
                            width: parent.width
                            visible: root.todayTerms.length > 0
                            textFormat: Text.PlainText
                            text: "Terms of the day"
                            color: root.accentColor
                            font.family: root.fontFamily
                            font.pixelSize: root.fontHero
                            font.bold: true
                        }

                        Repeater {
                            id: homeTermRepeater
                            model: root.todayTerms
                            onCountChanged: if (count > 0) root.onListBound()
                            Component.onCompleted: if (count > 0) root.onListBound()
                            delegate: Item {
                                id: termRow
                                required property var modelData
                                width: homeCol.width
                                height: termCol.implicitHeight
                                Column {
                                    id: termCol
                                    width: parent.width
                                    spacing: root.gapLine
                                    Text {
                                        width: parent.width
                                        textFormat: Text.PlainText
                                        wrapMode: Text.WordWrap
                                        maximumLineCount: 2
                                        elide: Text.ElideRight
                                        text: termRow.modelData ? termRow.modelData.term : ""
                                        color: root.textColor
                                        font.family: root.fontFamily
                                        font.pixelSize: root.fontHero
                                        font.bold: true
                                        font.italic: true
                                    }
                                    Text {
                                        width: parent.width
                                        textFormat: Text.PlainText
                                        wrapMode: Text.WordWrap
                                        maximumLineCount: 3
                                        elide: Text.ElideRight
                                        text: termRow.modelData ? termRow.modelData.line : ""
                                        color: root.bodyText
                                        font.family: root.fontFamily
                                        font.pixelSize: root.fontHeroMeaning
                                    }
                                }
                                MouseArea {
                                    anchors.fill: parent
                                    onClicked: if (termRow.modelData) root.openDetail(termRow.modelData, -1)
                                }
                            }
                        }

                        Row {
                            id: homeShuffleRow
                            spacing: root.gapPara
                            Button {
                                text: "Shuffle"
                                bordered: true
                                foreground: root.textColor
                                fontFamily: root.fontFamily
                                fontSize: root.fontControl
                                onClicked: root.shuffleTerm()
                            }
                        }

                        Item {
                            id: homeShuffled
                            width: parent.width
                            visible: !!root.shuffled
                            height: visible ? shuffledCol.implicitHeight : 0
                            Column {
                                id: shuffledCol
                                width: parent.width
                                spacing: root.gapLine
                                Text {
                                    width: parent.width
                                    textFormat: Text.PlainText
                                    wrapMode: Text.WordWrap
                                    text: root.shuffled ? root.shuffled.term : ""
                                    color: root.textColor
                                    font.family: root.fontFamily
                                    font.pixelSize: root.fontHero
                                    font.bold: true
                                    font.italic: true
                                }
                                Text {
                                    width: parent.width
                                    textFormat: Text.PlainText
                                    wrapMode: Text.WordWrap
                                    maximumLineCount: 3
                                    elide: Text.ElideRight
                                    text: root.shuffled ? root.shuffled.line : ""
                                    color: root.bodyText
                                    font.family: root.fontFamily
                                    font.pixelSize: root.fontHeroMeaning
                                }
                            }
                            MouseArea {
                                anchors.fill: parent
                                onClicked: if (root.shuffled) root.openDetail(root.shuffled, -1)
                            }
                        }

                        QuietLabel {
                            id: homeCredits
                            font.pixelSize: root.fontFine
                            text: "The terms are from Bouvier, A Law Dictionary (1856); Black, A Law Dictionary (1910); and Trayner, Latin Phrases and Maxims (1861)."
                        }
                    }
                }

                // ---- A-Z
                Flow {
                    id: azFlow
                    anchors.top: parent.top
                    width: parent.width
                    spacing: root.gapPara
                    visible: root.ready && root.browsing && root.tab === "az"

                    Repeater {
                        model: ["a","b","c","d","e","f","g","h","i","j","k","l","m","n","o","p","q","r","s","t","u","v","w","x","y","z"]
                        delegate: Button {
                            id: letterBtn
                            required property var modelData
                            // One lookup in a set built with the index.
                            property bool has: root.ready && root.store.index.letters[letterBtn.modelData] === true
                            text: letterBtn.modelData.toUpperCase()
                            bordered: root.azLetter === letterBtn.modelData
                            foreground: letterBtn.has ? (root.azLetter === letterBtn.modelData ? root.accentColor : root.textColor) : root.secondaryText
                            fontFamily: root.fontFamily
                            fontSize: root.fontControl
                            onClicked: {
                                if (!letterBtn.has) return
                                root.azLetter = letterBtn.modelData
                                root.refreshBrowse()
                            }
                        }
                    }
                }

                QuietLabel {
                    anchors.top: azFlow.bottom
                    anchors.topMargin: root.gapPara
                    visible: root.ready && root.browsing && root.tab === "az" && root.azLetter === ""
                    text: "Choose a letter."
                }

                // ---- Quiz
                // Cards are natural height (text + modest equal padding).
                // Gaps between blocks stay at gapBlock. When the slot is
                // taller than the group, the whole group is vertically
                // centered; the boxes themselves are not stretched.
                Flickable {
                    id: playFlick
                    objectName: "playFlick"
                    anchors.fill: parent
                    visible: root.ready && root.browsing && root.tab === "quiz"
                    contentWidth: width
                    contentHeight: Math.max(height, playCol.implicitHeight)
                    clip: true
                    boundsBehavior: Flickable.StopAtBounds
                    interactive: contentHeight > height

                    Column {
                        id: playCol
                        objectName: "playCol"
                        width: playFlick.width
                        spacing: root.gapBlock
                        y: {
                            var h = implicitHeight
                            var room = playFlick.height
                            if (room <= h) return 0
                            return Math.floor((room - h) / 2)
                        }

                        QuietLabel {
                            font.pixelSize: root.fontHeroMeaning
                            text: root.playQ
                                ? "What does this mean?" + (root.playAsked > 0 ? "  " + root.playScore + " of " + root.playAsked + " so far." : "")
                                : "Not enough terms to make a question."
                        }

                        Text {
                            width: parent.width
                            visible: !!(root.playQ && root.playQ.entry)
                            textFormat: Text.PlainText
                            wrapMode: Text.WordWrap
                            text: root.playQ && root.playQ.entry ? root.playQ.entry.term : ""
                            font.italic: true
                            color: root.textColor
                            font.family: root.fontFamily
                            font.pixelSize: root.fontHero
                            font.bold: true
                        }

                        Repeater {
                            model: root.playQ ? root.playQ.choices : []
                            delegate: Rectangle {
                                id: choiceBtn
                                required property var modelData
                                required property int index
                                width: playCol.width
                                readonly property int natural: choiceText.implicitHeight + Style.space(28)
                                height: choiceBtn.natural
                                color: "transparent"
                                border.width: 1
                                border.color: choiceText.color
                                radius: Style.cornerRadius
                                Text {
                                    id: choiceText
                                    anchors.left: parent.left
                                    anchors.right: parent.right
                                    anchors.verticalCenter: parent.verticalCenter
                                    anchors.margins: Style.space(12)
                                    textFormat: Text.PlainText
                                    wrapMode: Text.WordWrap
                                    text: choiceBtn.modelData ? String(choiceBtn.modelData.text || "") : ""
                                    color: {
                                        if (root.playPicked < 0) return root.textColor
                                        if (choiceBtn.modelData && choiceBtn.modelData.correct) return root.accentColor
                                        if (choiceBtn.index === root.playPicked) return root.warnColor
                                        return root.secondaryText
                                    }
                                    font.family: root.fontFamily
                                    font.pixelSize: root.fontHeroMeaning
                                }
                                MouseArea {
                                    anchors.fill: parent
                                    onClicked: root.pickPlay(choiceBtn.index)
                                }
                            }
                        }

                        // Always one line tall so Next does not jump when you answer.
                        QuietLabel {
                            visible: !!root.playQ
                            font.pixelSize: root.fontControl
                            text: root.playPicked < 0 || !root.playQ ? " "
                                : (root.playQ.choices[root.playPicked] && root.playQ.choices[root.playPicked].correct) ? "Correct." : "Not quite."
                        }

                        Button {
                            id: quizNextBtn
                            visible: !!root.playQ
                            text: "Next"
                            bordered: true
                            foreground: root.textColor
                            fontFamily: root.fontFamily
                            fontSize: root.fontControl
                            onClicked: root.startPlay()
                        }
                    }
                }

                
                // ---- Results (search, Famous, A-Z)
                ListView {
                    id: resultsView
                    objectName: "resultsView"
                    onCountChanged: if (count > 0) root.onListBound()
                    readonly property int rowPad: Style.space(8)
                    width: parent.width
                    anchors.top: azFlow.visible ? azFlow.bottom : parent.top
                    anchors.topMargin: azFlow.visible ? root.gapBlock : 0
                    anchors.bottom: parent.bottom
                    visible: !root.detail && root.results.length > 0 && (root.query.trim() !== "" || root.tab === "famous" || root.azLetter !== "")
                    clip: true
                    cacheBuffer: Style.space(800)
                    boundsBehavior: Flickable.StopAtBounds
                    interactive: contentHeight > height
                    spacing: Math.max(0, root.gapBlock - 2 * resultsView.rowPad)
                    model: root.results
                    keyNavigationEnabled: false
                    highlightFollowsCurrentItem: false

                    Keys.onPressed: function(event) {
                        if (root.handleCtrlTab(event)) return
                        if (event.key === Qt.Key_Escape) {
                            root.clearOrClose()
                            event.accepted = true
                        } else if (event.key === Qt.Key_Down) {
                            if (root.selectedIndex < root.results.length - 1) root.select(root.selectedIndex + 1)
                            event.accepted = true
                        } else if (event.key === Qt.Key_Up) {
                            if (root.selectedIndex <= 0) root.select(-1)
                            else root.select(root.selectedIndex - 1)
                            event.accepted = true
                        } else if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter) {
                            if (root.selectedIndex >= 0) root.openDetail(root.results[root.selectedIndex].entry, root.selectedIndex)
                            event.accepted = true
                        } else if (event.key === Qt.Key_Left || event.key === Qt.Key_Backspace) {
                            event.accepted = true
                        } else if (event.text && event.text.length === 1 && event.text.charCodeAt(0) >= 32) {
                            root.typeIntoSearch(event.text)
                            event.accepted = true
                        }
                    }

                    delegate: Item {
                        id: row
                        required property var modelData
                        required property int index
                        width: resultsView.width
                        height: rowCol.implicitHeight + 2 * resultsView.rowPad
                        property bool selected: resultsView.activeFocus && root.selectedIndex === row.index

                        Rectangle {
                            anchors.fill: parent
                            color: row.selected ? Style.selectionFillFor(root.textColor, root.accentColor) : "transparent"
                            radius: Style.cornerRadius
                        }

                        Column {
                            id: rowCol
                            x: Style.space(10)
                            y: resultsView.rowPad
                            width: parent.width - Style.space(20)
                            spacing: root.gapLine

                            Text {
                                width: parent.width
                                textFormat: Text.PlainText
                                wrapMode: Text.WordWrap
                                text: row.modelData.entry.term
                                color: row.selected ? root.accentColor : root.textColor
                                font.family: root.fontFamily
                                font.pixelSize: root.fontLemma
                                font.bold: true
                            }

                            Text {
                                width: parent.width
                                textFormat: Text.PlainText
                                wrapMode: Text.NoWrap
                                elide: Text.ElideRight
                                text: row.modelData.line || ""
                                color: root.bodyText
                                font.family: root.fontFamily
                                font.pixelSize: root.fontMeaning
                            }
                        }

                        MouseArea {
                            anchors.fill: parent
                            cursorShape: Qt.PointingHandCursor
                            onClicked: root.openDetail(row.modelData.entry, row.index)
                        }
                    }
                }

                // ---- Detail: Back and Copy pinned at the top, the entry scrolls.
                Item {
                    id: detailPage
                    objectName: "detailPage"
                    anchors.fill: parent
                    visible: !!root.detail

                    Row {
                        id: detailChrome
                        objectName: "detailChrome"
                        width: parent.width
                        spacing: Style.space(8)

                        Button {
                            id: backButton
                            text: "Back"
                            bordered: true
                            foreground: root.textColor
                            fontFamily: root.fontFamily
                            fontSize: root.fontControl
                            onClicked: root.closeDetail()
                        }

                        Button {
                            text: root.copyFlash !== "" ? root.copyFlash : "Copy"
                            bordered: true
                            foreground: root.textColor
                            fontFamily: root.fontFamily
                            fontSize: root.fontControl
                            onClicked: root.copyDetail()
                        }
                    }

                    Flickable {
                        id: detailFlick
                        anchors.top: detailChrome.bottom
                        anchors.topMargin: root.gapBlock
                        anchors.left: parent.left
                        anchors.right: parent.right
                        anchors.bottom: parent.bottom
                        contentWidth: width
                        contentHeight: detailColumn.implicitHeight
                        clip: true
                        boundsBehavior: Flickable.StopAtBounds
                        interactive: contentHeight > height

                        Column {
                            id: detailColumn
                            objectName: "detailColumn"
                            width: detailFlick.width
                            spacing: root.gapPara
                            readonly property var view: root.detailView || ({})

                            Text {
                                width: parent.width
                                textFormat: Text.PlainText
                                wrapMode: Text.WordWrap
                                text: detailColumn.view.term || ""
                                color: root.textColor
                                font.family: root.fontFamily
                                font.pixelSize: root.fontDetailLemma
                                font.bold: true
                            }

                            QuietLabel {
                                objectName: "detailLanguage"
                                text: detailColumn.view.language || ""
                            }

                            BodyText {
                                text: detailColumn.view.definition || ""
                                font.pixelSize: root.fontTokens.display
                            }

                            QuietLabel {
                                objectName: "detailSource"
                                visible: !!detailColumn.view.source
                                text: detailColumn.view.source || ""
                            }

                            QuietLabel {
                                visible: !!detailColumn.view.missing
                                color: root.warnColor
                                text: "The full meaning is not in this install. Showing the short line from the index."
                            }

                        }
                    }
                }
            }

            Text {
                id: creditLine
                objectName: "creditLine"
                anchors.bottom: parent.bottom
                width: parent.width
                textFormat: Text.PlainText
                wrapMode: Text.WordWrap
                text: (root.ready ? root.formatCount(root.store.entryCount) + " terms, offline. " : "")
                    + "A historical and linguistic reference, not legal advice."
                color: root.secondaryText
                font.family: root.fontFamily
                font.pixelSize: root.fontFine
                font.italic: true
            }
        }
    }
}
