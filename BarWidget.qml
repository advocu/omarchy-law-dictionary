import QtQuick
import qs.Ui

BarWidget {
    id: root
    moduleName: "io.github.advocu.law-dictionary"

    readonly property bool opened: panelLoader.item ? panelLoader.item.opened === true : false
    readonly property bool popoutSwitchClosing: panelLoader.item ? panelLoader.item.popoutSwitchClosing === true : false

    function open() {
        if (panelLoader.item) panelLoader.item.open()
    }

    function close() {
        if (panelLoader.item) panelLoader.item.close()
    }

    function toggle() {
        if (panelLoader.item) panelLoader.item.toggle()
    }

    function closeForPopoutSwitch() {
        if (panelLoader.item) panelLoader.item.closeForPopoutSwitch()
    }

    function injectPanel() {
        if (!panelLoader.item) return
        panelLoader.item.bar = root.bar
        panelLoader.item.anchorItem = button
        panelLoader.item.hostWidget = root
    }

    implicitWidth: button.implicitWidth
    implicitHeight: button.implicitHeight
    onBarChanged: injectPanel()

    Loader {
        id: panelLoader
        active: true
        source: Qt.resolvedUrl("Panel.qml")
        visible: false
        onLoaded: {
            root.injectPanel()
            Qt.callLater(root.injectPanel)
        }
    }

    WidgetButton {
        id: button
        anchors.fill: parent
        bar: root.bar
        text: ""
        labelVisible: false
        hasVisualContent: true
        fixedWidth: Math.max(20, Math.round(button.barSize * 0.84))
        tooltipText: "Law Dictionary"
        onPressed: function(buttonCode) {
            if (buttonCode === Qt.LeftButton) root.toggle()
        }

        // An open book: two pages meeting at a spine, with text lines.
        Canvas {
            id: iconCanvas
            anchors.centerIn: parent
            width: Math.max(14, Math.round(button.barSize * 0.56))
            height: width
            scale: button.pressScale
            antialiasing: true

            readonly property color strokeColor: button.active && button.useActiveColor
                ? button.activeColor : button.foreground

            onStrokeColorChanged: requestPaint()
            onWidthChanged: requestPaint()
            onHeightChanged: requestPaint()

            onPaint: {
                var ctx = getContext("2d")
                ctx.reset()
                ctx.scale(width / 24, height / 24)
                ctx.strokeStyle = strokeColor
                ctx.fillStyle = strokeColor
                ctx.lineCap = "round"
                ctx.lineJoin = "round"
                ctx.lineWidth = 1.8

                // Open book outline
                ctx.beginPath()
                ctx.moveTo(12, 6)
                ctx.quadraticCurveTo(7.5, 3.5, 2.5, 4.5)
                ctx.lineTo(2.5, 19)
                ctx.quadraticCurveTo(7.5, 18, 12, 20.5)
                ctx.quadraticCurveTo(16.5, 18, 21.5, 19)
                ctx.lineTo(21.5, 4.5)
                ctx.quadraticCurveTo(16.5, 3.5, 12, 6)
                ctx.closePath()
                ctx.stroke()

                // Spine
                ctx.beginPath()
                ctx.moveTo(12, 6)
                ctx.lineTo(12, 20.5)
                ctx.stroke()

                // Text lines
                ctx.lineWidth = 1.4
                ctx.beginPath()
                ctx.moveTo(5, 8.5); ctx.lineTo(9.5, 9.5)
                ctx.moveTo(5, 12); ctx.lineTo(9.5, 13)
                ctx.moveTo(14.5, 9.5); ctx.lineTo(19, 8.5)
                ctx.moveTo(14.5, 13); ctx.lineTo(19, 12)
                ctx.stroke()
            }
        }
    }
}
