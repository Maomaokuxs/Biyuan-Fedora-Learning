import QtQuick
import Quickshell
import Quickshell.Io

// Reddit 风格控制中心（居中弹窗）：左侧竖图标栏 + 右侧两列网格。
// 点时钟打开，点击时钟 / 右上角 ✕ / Esc 关闭。配色固定黑金，与 mock 一致。
Item {
    id: root
    property var theme
    property string screenName: ""
    signal requestClose
    // 面板是否打开（由 shell 传入 UiState.ccOpen）：驱动 NotchLayer 式进出动画。
    // 时钟是环境元素（居中召唤），面板从正中长出、不横向滑移（origin 0）。
    property bool active: false
    onActiveChanged: { if (active) barDetect.detect(); }

    // Reddit 配色（固定）
    property color redditBg: "#0b0b0b"
    property color redditCard: "#191919"
    property color redditGold: "#d8b45a"
    property color redditFg: "#f0f0f0"
    property color redditMuted: "#9a9a9a"
    property color redditBorder: "#2c2c2c"
    property color redditTrack: "#3a3a3a"

    // ---- 时钟 ----
    property date now: new Date()
    function monthName(m) {
        return ["January", "February", "March", "April", "May", "June",
                "July", "August", "September", "October", "November", "December"][m];
    }
    function clockDateStr() {
        return monthName(now.getMonth()) + " " + now.getDate() + ", " + now.getFullYear();
    }
    function clockTimeStr() {
        var h = now.getHours() % 12;
        if (h === 0) h = 12;
        return h + ":" + String(now.getMinutes()).padStart(2, "0");
    }
    function clockAmPm() {
        return now.getHours() < 12 ? "ANTE MERIDIEM" : "POST MERIDIEM";
    }
    Timer {
        interval: 1000; repeat: true; running: true; triggeredOnStart: true
        onTriggered: root.now = new Date()
    }

    // ---- 音量后端（wpctl 轮询） ----
    Item {
        id: volSink
        property real vol: 0
        property bool muted: false
        function refresh() { volPoller.running = true; }
        function setVol(ratio, commit) {
            var v = Math.max(0, Math.min(1, ratio)).toFixed(2);
            if (commit)
                Exec.run(["wpctl", "set-volume", "@DEFAULT_AUDIO_SINK@", v]);
            else
                Exec.run(["bash", "-c", "wpctl set-mute @DEFAULT_AUDIO_SINK@ 0 >/dev/null; wpctl set-volume @DEFAULT_AUDIO_SINK@ " + v]);
            volSink.refresh();
        }
        Component.onCompleted: volSink.refresh()
        Timer {
            interval: 2000; repeat: true; running: true
            onTriggered: { if (!volPoller.running) volPoller.running = true; }
        }
        Process {
            id: volPoller
            command: ["bash", "-c", Exec.commonDir + "/audio.sh"]
            stdout: StdioCollector {
                onStreamFinished: {
                    try {
                        var j = JSON.parse(this.text);
                        volSink.vol = Math.max(0, Math.min(1, Number(j.vol || 0)));
                        volSink.muted = !!j.muted;
                    } catch (e) {}
                }
            }
        }
    }

    // ---- 亮度后端（内接 sysfs / 外接 ddcutil，按屏幕选，轮询 + 松手提交） ----
    Item {
        id: briState
        property string mode: (root.screenName.indexOf("eDP") >= 0 || root.screenName === "") ? "internal" : "external"
        property int pct: 50
        property bool busy: false
        function refresh() { briPoller.running = true; }
        Component.onCompleted: briState.refresh()
        Process {
            id: briPoller
            command: ["bash", "-c", Exec.scriptDir + (briState.mode === "external" ? "/brightness-external.sh" : "/brightness.sh")]
            stdout: StdioCollector {
                onStreamFinished: {
                    try {
                        var j = JSON.parse(this.text);
                        var m = /([0-9]+)%/.exec(j.text || "");
                        if (m) briState.pct = Math.max(0, Math.min(100, parseInt(m[1])));
                    } catch (e) {}
                }
            }
        }
        function commit(v) {
            briState.busy = true;
            briSetter.command = ["bash", "-c", Exec.scriptDir + "/brightness-set.sh " + briState.mode + " " + String(v)];
            briSetter.running = true;
        }
        Process {
            id: briSetter
            onExited: { briState.busy = false; briRefreshTimer.restart(); }
        }
        Timer { id: briRefreshTimer; interval: 900; onTriggered: briState.refresh() }
    }

    // ---- 快捷开关后端（Wi-Fi / 蓝牙 / 勿扰 / 护眼） ----
    Item {
        id: toggles
        property bool wifiOn: false
        property bool btOn: false
        property bool dndOn: false
        property bool eyeOn: false
        function refresh() {
            wifiProc.running = true
            btProc.running = true
            dndProc.running = true
            eyeProc.running = true
        }
        Component.onCompleted: toggles.refresh()
        Process {
            id: wifiProc
            command: ["bash", "-c", "gdbus call --system --dest org.freedesktop.NetworkManager --object-path /org/freedesktop/NetworkManager --method org.freedesktop.DBus.Properties.Get org.freedesktop.NetworkManager WirelessEnabled 2>/dev/null | grep -q true && echo on || echo off"]
            stdout: StdioCollector { onStreamFinished: { toggles.wifiOn = (this.text.trim() === "on") } }
        }
        Process {
            id: btProc
            command: ["bash", "-c", "bluetoothctl show 2>/dev/null | grep -q 'Powered: yes' && echo on || echo off"]
            stdout: StdioCollector { onStreamFinished: { toggles.btOn = (this.text.trim() === "on") } }
        }
        Process {
            id: dndProc
            command: ["bash", "-c", "makoctl mode 2>/dev/null | grep -q do-not-disturb && echo on || echo off"]
            stdout: StdioCollector { onStreamFinished: { toggles.dndOn = (this.text.trim() === "on") } }
        }
        Process {
            id: eyeProc
            command: ["bash", "-c", "pgrep -x gammastep >/dev/null && echo on || echo off"]
            stdout: StdioCollector { onStreamFinished: { toggles.eyeOn = (this.text.trim() === "on") } }
        }
        Process {
            id: wifiToggleProc
            onExited: function(exitCode, exitStatus) { toggles.confirm("wifi") }
        }
        Timer {
            id: confirmTimer
            interval: 800
            property string target: ""
            onTriggered: {
                if (target === "wifi") wifiProc.running = true
                else if (target === "bt") btProc.running = true
                else if (target === "dnd") dndProc.running = true
                else if (target === "eye") eyeProc.running = true
            }
        }
        function confirm(which) { confirmTimer.target = which; confirmTimer.restart() }
        function toggleWifi(turning) {
            toggles.wifiOn = turning
            wifiToggleProc.command = ["gdbus", "call", "--system",
                "--dest", "org.freedesktop.NetworkManager",
                "--object-path", "/org/freedesktop/NetworkManager",
                "--method", "org.freedesktop.DBus.Properties.Set",
                "org.freedesktop.NetworkManager", "WirelessEnabled",
                turning ? "<true>" : "<false>"]
            wifiToggleProc.running = true
        }
        function toggleBt(turning) {
            toggles.btOn = turning
            Exec.sh("bluetoothctl power " + (turning ? "on" : "off") + " >/dev/null 2>&1")
            toggles.confirm("bt")
        }
        function toggleDnd(turning) {
            toggles.dndOn = turning
            Exec.sh("makoctl mode " + (turning ? "-a" : "-r") + " do-not-disturb >/dev/null 2>&1")
            toggles.confirm("dnd")
        }
        function toggleEye(turning) {
            toggles.eyeOn = turning
            Exec.sh("bash " + Exec.commonDir + "/gamma-toggle.sh >/dev/null 2>&1")
            toggles.confirm("eye")
        }
    }

    // ---- 系统状态（底部统计条，每 2 秒轮询 sysstats.sh，留最近 24 个点画曲线） ----
    Item {
        id: statsSource
        property int cpu: 0
        property int mem: 0
        property real memUsed: 0
        property real memTotal: 0
        property int temp: 0
        property var cpuHist: []
        property var memHist: []
        property var tempHist: []
        function pushHist(arr, v) {
            var a = arr.slice(-23);
            a.push(v);
            return a;
        }
        Timer {
            interval: 2000; repeat: true; running: true; triggeredOnStart: true
            onTriggered: { if (!statsProc.running) statsProc.running = true; }
        }
        Process {
            id: statsProc
            command: ["bash", "-c", Exec.scriptDir + "/sysstats.sh"]
            stdout: StdioCollector {
                onStreamFinished: {
                    try {
                        var j = JSON.parse(this.text);
                        statsSource.cpu = Math.max(0, Math.min(100, Number(j.cpu || 0)));
                        statsSource.mem = Math.max(0, Math.min(100, Number(j.mem || 0)));
                        statsSource.memUsed = Number(j.memUsed || 0);
                        statsSource.memTotal = Number(j.memTotal || 0);
                        statsSource.temp = Math.max(0, Math.min(100, Number(j.temp || 0)));
                        statsSource.cpuHist = statsSource.pushHist(statsSource.cpuHist, statsSource.cpu);
                        statsSource.memHist = statsSource.pushHist(statsSource.memHist, statsSource.mem);
                        statsSource.tempHist = statsSource.pushHist(statsSource.tempHist, statsSource.temp);
                        cpuSpark.requestPaint();
                        memSpark.requestPaint();
                        tempSpark.requestPaint();
                    } catch (e) {}
                }
            }
        }
    }
    function drawSpark(canvas, hist, color, fill) {
        var ctx = canvas.getContext("2d");
        ctx.clearRect(0, 0, canvas.width, canvas.height);
        if (hist.length < 2) return;
        var w = canvas.width, h = canvas.height;
        var pts = [];
        for (var i = 0; i < hist.length; i++) {
            var x = i / (hist.length - 1) * (w - 4) + 2;
            var y = h - 4 - (Math.max(0, Math.min(100, hist[i])) / 100) * (h - 8);
            pts.push([x, y]);
        }
        if (fill) {
            ctx.beginPath();
            ctx.moveTo(pts[0][0], h - 2);
            for (var j = 0; j < pts.length; j++) ctx.lineTo(pts[j][0], pts[j][1]);
            ctx.lineTo(pts[pts.length - 1][0], h - 2);
            ctx.closePath();
            ctx.fillStyle = fill;
            ctx.fill();
        }
        ctx.beginPath();
        ctx.moveTo(pts[0][0], pts[0][1]);
        for (var k = 1; k < pts.length; k++) ctx.lineTo(pts[k][0], pts[k][1]);
        ctx.strokeStyle = color;
        ctx.lineWidth = 2;
        ctx.lineJoin = "round";
        ctx.stroke();
    }

    // 拨动开关（Reddit 样式）
    component ToggleSwitch : Rectangle {
        required property bool isOn
        width: 40; height: 22; radius: 11
        color: isOn ? root.redditGold : root.redditTrack
        Behavior on color { ColorAnimation { duration: 150 } }
        Rectangle {
            width: 16; height: 16; radius: 8
            color: "#ffffff"
            anchors.verticalCenter: parent.verticalCenter
            x: parent.isOn ? parent.width - 19 : 3
            Behavior on x { NumberAnimation { duration: 150; easing.type: Easing.OutCubic } }
        }
    }

    // ---- 顶栏切换后端（旧版顶栏页独有）：检测当前栏 + 切换入口 ----
    Item {
        id: barDetect
        property string current: ""
        function detect() { barDetectProc.running = true; }
        function launch(id) {
            if (id === "waybar") {
                Exec.sh("pkill -x quickshell; pkill waybar 2>/dev/null; pkill cava 2>/dev/null; waybar & disown");
            } else {
                Exec.sh("bash " + Quickshell.shellDir + "/styles/qs-switch.sh " + id);
            }
        }
        Component.onCompleted: barDetect.detect()
        Process {
            id: barDetectProc
            command: ["bash", "-c", "pgrep -x waybar >/dev/null && echo WAYBAR || pgrep -af '^quickshell -p' | head -n 1"]
            stdout: StdioCollector {
                onStreamFinished: {
                    var t = String(text).trim();
                    if (t === "WAYBAR") { barDetect.current = "waybar"; return; }
                    var m = /-p (\S+)/.exec(t);
                    if (m) {
                        var d = m[1];
                        if (d === Quickshell.shellDir) barDetect.current = "default";
                        else barDetect.current = d.split("/").pop();
                    }
                }
            }
        }
    }

    // ---- 进出动画层（仿 diegomalagrida NotchLayer） ----
    // 不透明度走贝塞尔（进 210ms OutCubic，出 110ms InQuad）；缩放与下坠走弹簧
    // （spring 4.0 / damping 0.42）；面板从顶部长出（transformOrigin Top），
    // 关闭时先淡出再隐藏（visible 跟 opacity 走），所以退出也有动画。
    Item {
        id: animWrap
        anchors.fill: parent
        visible: opacity > 0.01
        transformOrigin: Item.Top

        opacity: root.active ? 1 : 0
        Behavior on opacity {
            NumberAnimation { duration: root.active ? 210 : 110; easing.type: root.active ? Easing.OutCubic : Easing.InQuad }
        }

        scale: root.active ? 1 : 0.92
        Behavior on scale {
            SpringAnimation { spring: 4.0; damping: 0.42; epsilon: 0.001 }
        }

        property real drop: root.active ? 0 : -16
        Behavior on drop {
            SpringAnimation { spring: 4.0; damping: 0.42; epsilon: 0.25 }
        }
        transform: Translate { y: animWrap.drop }
        // ---- 外壳 ----
        Rectangle {
            anchors.fill: parent
            radius: 22
            color: root.redditBg
            border.color: root.redditBorder
            border.width: 1
            clip: true

            // 关闭按钮（右上角）
            Text {
                anchors { right: parent.right; top: parent.top; rightMargin: 16; topMargin: 12 }
                text: "✕"
                font.pixelSize: 13
                color: root.redditMuted
                MouseArea { anchors.fill: parent; anchors.margins: -8; onClicked: root.requestClose() }
            }

            Row {
                anchors { fill: parent; margins: 20 }
                spacing: 16

                // ============ 左侧竖图标栏 ============
                Column {
                    width: 48
                    height: parent.height
                    spacing: 22
                    // 启动器
                    Text {
                        anchors.horizontalCenter: parent.horizontalCenter
                        text: "\uf009"; font.family: root.theme.fontFamily; font.pixelSize: 20; color: root.redditFg
                        MouseArea { anchors.fill: parent; anchors.margins: -8; onClicked: Exec.sh("rofi -show drun") }
                    }
                    // 工作区总览
                    Text {
                        anchors.horizontalCenter: parent.horizontalCenter
                        text: "\uf2d0"; font.family: root.theme.fontFamily; font.pixelSize: 20; color: root.redditFg
                        MouseArea { anchors.fill: parent; anchors.margins: -8; onClicked: Exec.sh("niri msg action toggle-overview") }
                    }
                    // Wi-Fi
                    Text {
                        anchors.horizontalCenter: parent.horizontalCenter
                        text: "\uf1eb"; font.family: root.theme.fontFamily; font.pixelSize: 20
                        color: toggles.wifiOn ? "#4ade80" : root.redditFg
                        MouseArea { anchors.fill: parent; anchors.margins: -8; onClicked: toggles.toggleWifi(!toggles.wifiOn) }
                    }
                    // 音量（点按静音）
                    Text {
                        anchors.horizontalCenter: parent.horizontalCenter
                        text: volSink.muted ? "\uf6a9" : "\uf028"; font.family: root.theme.fontFamily; font.pixelSize: 20; color: root.redditFg
                        MouseArea { anchors.fill: parent; anchors.margins: -8; onClicked: { Exec.run(["wpctl", "set-mute", "@DEFAULT_AUDIO_SINK@", "toggle"]); volSink.refresh(); } }
                    }
                    // 显示器（亮度面板占位，无动作）
                    Text {
                        anchors.horizontalCenter: parent.horizontalCenter
                        text: "\uf108"; font.family: root.theme.fontFamily; font.pixelSize: 20; color: root.redditFg
                    }
                    // 通知
                    Text {
                        anchors.horizontalCenter: parent.horizontalCenter
                        text: "\uf0f3"; font.family: root.theme.fontFamily; font.pixelSize: 20; color: root.redditFg
                        MouseArea { anchors.fill: parent; anchors.margins: -8; onClicked: UiState.toggleNotif(root.screenName) }
                    }
                    Item { width: 1; height: 1 }
                    // 设置（边栏）
                    Text {
                        anchors.horizontalCenter: parent.horizontalCenter
                        text: "\uf013"; font.family: root.theme.fontFamily; font.pixelSize: 20; color: root.redditFg
                        MouseArea { anchors.fill: parent; anchors.margins: -8; onClicked: UiState.toggleSidebar(root.screenName) }
                    }
                    // 电源
                    Text {
                        anchors.horizontalCenter: parent.horizontalCenter
                        text: "\uf011"; font.family: root.theme.fontFamily; font.pixelSize: 20; color: root.redditFg
                        MouseArea { anchors.fill: parent; anchors.margins: -8; onClicked: Exec.sh("bash ~/.config/rofi/scripts/powermenu.sh") }
                    }
                }

                // ============ 右侧主内容（单列：顶行双列 + 开关双列 + 通知 + 统计） ============
                Column {
                    id: mainCol
                    width: parent.width - 48 - 16
                    height: parent.height
                    spacing: 14

                    // 顶行：时钟大卡（左） + Sound/Brightness（右上下叠）
                    Row {
                        width: parent.width
                        spacing: 14
                        // 时钟大卡
                        Rectangle {
                            width: (parent.width - 14) / 2; height: 188; radius: 16
                            color: root.redditCard
                            Column {
                                anchors.centerIn: parent
                                spacing: 4
                                Text {
                                    anchors.horizontalCenter: parent.horizontalCenter
                                    text: root.clockDateStr()
                                    font.family: root.theme.fontFamily; font.pixelSize: 13; color: root.redditMuted
                                }
                                Text {
                                    anchors.horizontalCenter: parent.horizontalCenter
                                    text: root.clockTimeStr()
                                    font.family: "Noto Serif"; font.pixelSize: 72; font.bold: true
                                    color: root.redditGold
                                }
                                Text {
                                    anchors.horizontalCenter: parent.horizontalCenter
                                    text: root.clockAmPm()
                                    font.family: root.theme.fontFamily; font.pixelSize: 11; color: root.redditFg
                                    font.letterSpacing: 4
                                }
                            }
                        }
                        // 右列：Sound + Brightness 上下叠
                        Column {
                            width: (parent.width - 14) / 2; height: 188
                            spacing: 14
                            // Sound
                            Rectangle {
                                width: parent.width; height: 87; radius: 16
                                color: root.redditCard
                                Column {
                                    anchors { fill: parent; margins: 14 }
                                    spacing: 10
                                    Row {
                                        width: parent.width
                                        spacing: 10
                                        Text {
                                            anchors.verticalCenter: parent.verticalCenter
                                            text: volSink.muted ? "\uf6a9" : (volSink.vol <= 0 ? "\uf026" : volSink.vol < 0.6 ? "\uf027" : "\uf028")
                                            font.pixelSize: 18; font.family: root.theme.fontFamily; color: root.redditFg
                                        }
                                        Text {
                                            anchors.verticalCenter: parent.verticalCenter
                                            text: "Sound"
                                            font.pixelSize: 14; font.family: root.theme.fontFamily; color: root.redditFg
                                        }
                                        Item { width: 1; height: 1 }
                                        Text {
                                            anchors.verticalCenter: parent.verticalCenter
                                            text: volSink.muted ? "静音" : Math.round(volSink.vol * 100) + "%"
                                            font.pixelSize: 13; font.family: root.theme.fontFamily; color: root.redditFg
                                        }
                                    }
                                    SliderBar {
                                        width: parent.width
                                        theme: ({ fg: root.redditGold, muted: root.redditTrack })
                                        value01: volSink.vol
                                        onMoved: ratio => volSink.setVol(ratio, false)
                                        onReleased: ratio => volSink.setVol(ratio, true)
                                    }
                                }
                            }
                            // Brightness
                            Rectangle {
                                width: parent.width; height: 87; radius: 16
                                color: root.redditCard
                                Column {
                                    anchors { fill: parent; margins: 14 }
                                    spacing: 10
                                    Row {
                                        width: parent.width
                                        spacing: 10
                                        Text {
                                            anchors.verticalCenter: parent.verticalCenter
                                            text: briState.pct < 34 ? "󰃞" : (briState.pct < 67 ? "󰃟" : "󰃠")
                                            font.pixelSize: 18; font.family: root.theme.fontFamily; color: root.redditFg
                                        }
                                        Text {
                                            anchors.verticalCenter: parent.verticalCenter
                                            text: "Brightness"
                                            font.pixelSize: 14; font.family: root.theme.fontFamily; color: root.redditFg
                                        }
                                        Item { width: 1; height: 1 }
                                        Text {
                                            anchors.verticalCenter: parent.verticalCenter
                                            text: briState.pct + "%"
                                            font.pixelSize: 13; font.family: root.theme.fontFamily; color: root.redditFg
                                        }
                                    }
                                    SliderBar {
                                        width: parent.width
                                        theme: ({ fg: root.redditGold, muted: root.redditTrack })
                                        value01: briState.pct / 100
                                        enabled: !briState.busy
                                        onMoved: ratio => { briState.pct = Math.round(ratio * 100); }
                                        onReleased: ratio => { briState.pct = Math.round(ratio * 100); briState.commit(briState.pct); }
                                    }
                                }
                            }
                        }
                    }
                    // Network + Bluetooth
                    Row {
                        width: parent.width
                        spacing: 14
                        // Network
                        Rectangle {
                            width: (parent.width - 14) / 2; height: 64; radius: 16
                            color: root.redditCard
                            Row {
                                anchors { fill: parent; leftMargin: 14; rightMargin: 12 }
                                spacing: 10
                                Text {
                                    anchors.verticalCenter: parent.verticalCenter
                                    text: "\uf1eb"; font.family: root.theme.fontFamily; font.pixelSize: 22
                                    color: toggles.wifiOn ? "#4ade80" : root.redditMuted
                                }
                                Column {
                                    anchors.verticalCenter: parent.verticalCenter
                                    spacing: 2
                                    Text { text: "Network"; font.family: root.theme.fontFamily; font.pixelSize: 14; color: root.redditFg }
                                    Text { text: toggles.wifiOn ? "Wireless" : "Off"; font.family: root.theme.fontFamily; font.pixelSize: 11; color: root.redditMuted }
                                }
                                Item { width: 1; height: 1 }
                                ToggleSwitch { anchors.verticalCenter: parent.verticalCenter; isOn: toggles.wifiOn }
                            }
                            MouseArea { anchors.fill: parent; cursorShape: Qt.PointingHandCursor; onClicked: toggles.toggleWifi(!toggles.wifiOn) }
                        }
                        // Bluetooth
                        Rectangle {
                            width: (parent.width - 14) / 2; height: 64; radius: 16
                            color: root.redditCard
                            Row {
                                anchors { fill: parent; leftMargin: 14; rightMargin: 12 }
                                spacing: 10
                                Text {
                                    anchors.verticalCenter: parent.verticalCenter
                                    text: "\uf294"; font.family: root.theme.fontFamily; font.pixelSize: 22
                                    color: toggles.btOn ? "#60a5fa" : root.redditMuted
                                }
                                Column {
                                    anchors.verticalCenter: parent.verticalCenter
                                    spacing: 2
                                    Text { text: "Bluetooth"; font.family: root.theme.fontFamily; font.pixelSize: 14; color: root.redditFg }
                                    Text { text: toggles.btOn ? "On" : "No Devices"; font.family: root.theme.fontFamily; font.pixelSize: 11; color: root.redditMuted }
                                }
                                Item { width: 1; height: 1 }
                                ToggleSwitch { anchors.verticalCenter: parent.verticalCenter; isOn: toggles.btOn }
                            }
                            MouseArea { anchors.fill: parent; cursorShape: Qt.PointingHandCursor; onClicked: toggles.toggleBt(!toggles.btOn) }
                        }
                    }
                    // Nightlight + Solitude
                    Row {
                        width: parent.width
                        spacing: 14
                        // Nightlight
                        Rectangle {
                            width: (parent.width - 14) / 2; height: 64; radius: 16
                            color: root.redditCard
                            Row {
                                anchors { fill: parent; leftMargin: 14; rightMargin: 12 }
                                spacing: 10
                                Text {
                                    anchors.verticalCenter: parent.verticalCenter
                                    text: "\uf186"; font.family: root.theme.fontFamily; font.pixelSize: 22
                                    color: toggles.eyeOn ? "#f472b6" : root.redditMuted
                                }
                                Column {
                                    anchors.verticalCenter: parent.verticalCenter
                                    spacing: 2
                                    Text { text: "Nightlight"; font.family: root.theme.fontFamily; font.pixelSize: 14; color: root.redditFg }
                                    Text { text: toggles.eyeOn ? "Active" : "Inactive"; font.family: root.theme.fontFamily; font.pixelSize: 11; color: root.redditMuted }
                                }
                                Item { width: 1; height: 1 }
                                ToggleSwitch { anchors.verticalCenter: parent.verticalCenter; isOn: toggles.eyeOn }
                            }
                            MouseArea { anchors.fill: parent; cursorShape: Qt.PointingHandCursor; onClicked: toggles.toggleEye(!toggles.eyeOn) }
                        }
                        // Solitude（勿扰）
                        Rectangle {
                            width: (parent.width - 14) / 2; height: 64; radius: 16
                            color: root.redditCard
                            Row {
                                anchors { fill: parent; leftMargin: 14; rightMargin: 12 }
                                spacing: 10
                                Text {
                                    anchors.verticalCenter: parent.verticalCenter
                                    text: "\uf06e"; font.family: root.theme.fontFamily; font.pixelSize: 22
                                    color: toggles.dndOn ? "#f87171" : root.redditMuted
                                }
                                Column {
                                    anchors.verticalCenter: parent.verticalCenter
                                    spacing: 2
                                    Text { text: "Solitude"; font.family: root.theme.fontFamily; font.pixelSize: 14; color: root.redditFg }
                                    Text { text: toggles.dndOn ? "Active" : "Inactive"; font.family: root.theme.fontFamily; font.pixelSize: 11; color: root.redditMuted }
                                }
                                Item { width: 1; height: 1 }
                                ToggleSwitch { anchors.verticalCenter: parent.verticalCenter; isOn: toggles.dndOn }
                            }
                            MouseArea { anchors.fill: parent; cursorShape: Qt.PointingHandCursor; onClicked: toggles.toggleDnd(!toggles.dndOn) }
                        }
                    }
                    // Notifications（通栏）
                    Rectangle {
                        width: parent.width; height: 110; radius: 16
                        color: root.redditCard
                        Column {
                            anchors { fill: parent; margins: 14 }
                            spacing: 10
                            Row {
                                width: parent.width
                                spacing: 8
                                Text { text: "\uf0f3"; font.family: root.theme.fontFamily; font.pixelSize: 16; color: root.redditGold; anchors.verticalCenter: parent.verticalCenter }
                                Text {
                                    text: "Notifications"
                                    font.family: "Noto Serif"; font.pixelSize: 16; font.bold: true; color: root.redditFg
                                    anchors.verticalCenter: parent.verticalCenter
                                }
                                Rectangle {
                                    visible: Notifs.history.length > 0
                                    anchors.verticalCenter: parent.verticalCenter
                                    radius: 9; color: "#e5484d"
                                    width: notifBadge.implicitWidth + 14; height: 18
                                    Text {
                                        id: notifBadge
                                        anchors.centerIn: parent
                                        text: Notifs.history.length + " 条"
                                        font.family: root.theme.fontFamily; font.pixelSize: 11; color: "#ffffff"
                                    }
                                }
                                Item { width: 1; height: 1 }
                                Text {
                                    text: "清空"; font.family: root.theme.fontFamily; font.pixelSize: 12; color: root.redditMuted
                                    anchors.verticalCenter: parent.verticalCenter
                                    MouseArea { anchors.fill: parent; anchors.margins: -6; onClicked: Notifs.clearHistory() }
                                }
                            }
                            Text {
                                visible: Notifs.history.length === 0
                                width: parent.width; text: "暂无通知"
                                font.family: root.theme.fontFamily; font.pixelSize: 13; color: root.redditMuted
                                horizontalAlignment: Text.AlignHCenter
                            }
                            Repeater {
                                model: Notifs.history.slice(0, 1)
                                Rectangle {
                                    required property var modelData
                                    width: parent.width; height: 36; radius: 12
                                    color: "#101010"
                                    Row {
                                        anchors { fill: parent; margins: 8 }
                                        spacing: 10
                                        Text {
                                            anchors.verticalCenter: parent.verticalCenter
                                            text: UiState.cleanText(modelData.summary) || "(无标题)"
                                            font.family: root.theme.fontFamily; font.pixelSize: 13; font.bold: true
                                            color: root.redditFg; elide: Text.ElideRight
                                            width: parent.width - 60
                                        }
                                        Text {
                                            anchors.verticalCenter: parent.verticalCenter
                                            text: root.fmtTime(modelData.time)
                                            font.family: root.theme.fontFamily; font.pixelSize: 12; color: root.redditMuted
                                        }
                                    }
                                }
                            }
                        }
                    }
                    // 系统状态（通栏统计条）
                    Rectangle {
                        width: parent.width; height: 84; radius: 16
                        color: root.redditCard
                        Row {
                            anchors { fill: parent; topMargin: 8; bottomMargin: 8 }
                            Item {
                                width: parent.width / 3; height: parent.height
                                Row {
                                    anchors.centerIn: parent
                                    spacing: 8
                                    Canvas {
                                        id: cpuSpark
                                        width: 86; height: 44
                                        anchors.verticalCenter: parent.verticalCenter
                                        onPaint: root.drawSpark(cpuSpark, statsSource.cpuHist, "#60a5fa", "")
                                    }
                                    Column {
                                        anchors.verticalCenter: parent.verticalCenter
                                        spacing: 1
                                        Text { text: "CPU"; font.family: root.theme.fontFamily; font.pixelSize: 11; color: root.redditMuted }
                                        Text { text: statsSource.cpu + "%"; font.family: root.theme.fontFamily; font.pixelSize: 18; font.bold: true; color: "#60a5fa" }
                                    }
                                }
                                Rectangle { anchors.right: parent.right; anchors.verticalCenter: parent.verticalCenter; width: 1; height: parent.height - 20; color: root.redditBorder }
                            }
                            Item {
                                width: parent.width / 3; height: parent.height
                                Row {
                                    anchors.centerIn: parent
                                    spacing: 8
                                    Canvas {
                                        id: memSpark
                                        width: 86; height: 44
                                        anchors.verticalCenter: parent.verticalCenter
                                        onPaint: root.drawSpark(memSpark, statsSource.memHist, "#f472b6", "rgba(244,114,182,0.18)")
                                    }
                                    Column {
                                        anchors.verticalCenter: parent.verticalCenter
                                        spacing: 1
                                        Text { text: "RAM"; font.family: root.theme.fontFamily; font.pixelSize: 11; color: root.redditMuted }
                                        Text { text: statsSource.mem + "%"; font.family: root.theme.fontFamily; font.pixelSize: 18; font.bold: true; color: "#f472b6" }
                                        Text { text: statsSource.memUsed + " / " + statsSource.memTotal + " GB"; font.family: root.theme.fontFamily; font.pixelSize: 10; color: root.redditMuted }
                                    }
                                }
                                Rectangle { anchors.right: parent.right; anchors.verticalCenter: parent.verticalCenter; width: 1; height: parent.height - 20; color: root.redditBorder }
                            }
                            Item {
                                width: parent.width / 3; height: parent.height
                                Row {
                                    anchors.centerIn: parent
                                    spacing: 8
                                    Canvas {
                                        id: tempSpark
                                        width: 86; height: 44
                                        anchors.verticalCenter: parent.verticalCenter
                                        onPaint: root.drawSpark(tempSpark, statsSource.tempHist, "#fb923c", "rgba(251,146,60,0.18)")
                                    }
                                    Column {
                                        anchors.verticalCenter: parent.verticalCenter
                                        spacing: 1
                                        Text { text: "TEMP"; font.family: root.theme.fontFamily; font.pixelSize: 11; color: root.redditMuted }
                                        Text { text: statsSource.temp + "°C"; font.family: root.theme.fontFamily; font.pixelSize: 18; font.bold: true; color: "#fb923c" }
                                    }
                                }
                            }
                        }
                    }

                    // 主题行（旧版主题页独有）：昼夜切换 + 随机壁纸 + 壁纸库
                    Row {
                        width: parent.width
                        spacing: 14
                        Rectangle {
                            width: (parent.width - 28) / 3; height: 64; radius: 16
                            color: root.redditCard
                            Row {
                                anchors { fill: parent; leftMargin: 14; rightMargin: 12 }
                                spacing: 8
                                Text { anchors.verticalCenter: parent.verticalCenter; text: "昼夜"; font.family: root.theme.fontFamily; font.pixelSize: 14; font.bold: true; color: root.redditFg }
                                Text { anchors.verticalCenter: parent.verticalCenter; text: BarState.themeT !== "" ? BarState.themeT : "…"; font.family: root.theme.fontFamily; font.pixelSize: 11; color: root.redditMuted }
                                Item { width: 1; height: 1 }
                                Text { anchors.verticalCenter: parent.verticalCenter; text: "切换"; font.family: root.theme.fontFamily; font.pixelSize: 12; color: root.redditGold }
                            }
                            MouseArea { anchors.fill: parent; cursorShape: Qt.PointingHandCursor; onClicked: Exec.sh("bash " + Quickshell.env("HOME") + "/.config/niri/scripts/toggle-theme.sh") }
                        }
                        Rectangle {
                            width: (parent.width - 28) / 3; height: 64; radius: 16
                            color: root.redditCard
                            Row {
                                anchors { fill: parent; leftMargin: 14; rightMargin: 12 }
                                spacing: 8
                                Text { anchors.verticalCenter: parent.verticalCenter; text: "壁纸"; font.family: root.theme.fontFamily; font.pixelSize: 14; font.bold: true; color: root.redditFg }
                                Text { anchors.verticalCenter: parent.verticalCenter; text: "随机一张"; font.family: root.theme.fontFamily; font.pixelSize: 11; color: root.redditMuted }
                            }
                            MouseArea { anchors.fill: parent; cursorShape: Qt.PointingHandCursor; onClicked: Exec.sh("bash " + Quickshell.env("HOME") + "/.config/niri/scripts/wallpaper.sh") }
                        }
                        Rectangle {
                            width: (parent.width - 28) / 3; height: 64; radius: 16
                            color: root.redditCard
                            Row {
                                anchors { fill: parent; leftMargin: 14; rightMargin: 12 }
                                spacing: 8
                                Text { anchors.verticalCenter: parent.verticalCenter; text: "图库"; font.family: root.theme.fontFamily; font.pixelSize: 14; font.bold: true; color: root.redditFg }
                                Text { anchors.verticalCenter: parent.verticalCenter; text: "waypaper 挑选"; font.family: root.theme.fontFamily; font.pixelSize: 11; color: root.redditMuted }
                            }
                            MouseArea { anchors.fill: parent; cursorShape: Qt.PointingHandCursor; onClicked: Exec.sh("waypaper & disown") }
                        }
                    }
                    // 顶栏切换行（旧版顶栏页独有）：waybar / default / duo
                    Rectangle {
                        width: parent.width; height: 64; radius: 16
                        color: root.redditCard
                        Row {
                            anchors { fill: parent; leftMargin: 14; rightMargin: 12 }
                            spacing: 8
                            Text { anchors.verticalCenter: parent.verticalCenter; text: "顶栏"; font.family: root.theme.fontFamily; font.pixelSize: 14; font.bold: true; color: root.redditFg }
                            Text { anchors.verticalCenter: parent.verticalCenter; text: barDetect.current === "" ? "当前：…" : "当前：" + barDetect.current; font.family: root.theme.fontFamily; font.pixelSize: 11; color: root.redditMuted }
                            Item { width: 1; height: 1 }
                            Repeater {
                                model: ["waybar", "default", "duo"]
                                Rectangle {
                                    required property string modelData
                                    anchors.verticalCenter: parent.verticalCenter
                                    width: 72; height: 32; radius: 9
                                    color: barDetect.current === modelData ? root.redditGold : "transparent"
                                    border.width: 1
                                    border.color: barDetect.current === modelData ? "transparent" : root.redditBorder
                                    Text { anchors.centerIn: parent; text: parent.modelData; font.family: root.theme.fontFamily; font.pixelSize: 12; color: barDetect.current === parent.modelData ? root.redditBg : root.redditFg }
                                    MouseArea { anchors.fill: parent; cursorShape: Qt.PointingHandCursor; onClicked: barDetect.launch(parent.modelData) }
                                }
                            }
                        }
                    }
                    // 音律行（旧版音律页独有）：律动 / 声谱 / 关闭
                    Row {
                        width: parent.width
                        spacing: 14
                        Rectangle {
                            width: (parent.width - 28) / 3; height: 64; radius: 16
                            color: UiState.vizEffect === "dance" ? root.redditGold : root.redditCard
                            border.width: 1
                            border.color: UiState.vizEffect === "dance" ? "transparent" : root.redditBorder
                            Column {
                                anchors.centerIn: parent
                                spacing: 2
                                Text { anchors.horizontalCenter: parent.horizontalCenter; text: "律动"; font.family: root.theme.fontFamily; font.pixelSize: 13; font.bold: true; color: UiState.vizEffect === "dance" ? root.redditBg : root.redditFg }
                                Text { anchors.horizontalCenter: parent.horizontalCenter; text: "跟响度走"; font.family: root.theme.fontFamily; font.pixelSize: 11; color: UiState.vizEffect === "dance" ? root.redditBg : root.redditMuted }
                            }
                            MouseArea { anchors.fill: parent; cursorShape: Qt.PointingHandCursor; onClicked: { UiState.vizEffect = "dance"; UiState.vizEffectAutoOff = false; Exec.sh("printf 'dance' > " + Quickshell.env("HOME") + "/.cache/by-mgr/qs-vizeffect"); } }
                        }
                        Rectangle {
                            width: (parent.width - 28) / 3; height: 64; radius: 16
                            color: UiState.vizEffect === "spectrum" ? root.redditGold : root.redditCard
                            border.width: 1
                            border.color: UiState.vizEffect === "spectrum" ? "transparent" : root.redditBorder
                            Column {
                                anchors.centerIn: parent
                                spacing: 2
                                Text { anchors.horizontalCenter: parent.horizontalCenter; text: "声谱"; font.family: root.theme.fontFamily; font.pixelSize: 13; font.bold: true; color: UiState.vizEffect === "spectrum" ? root.redditBg : root.redditFg }
                                Text { anchors.horizontalCenter: parent.horizontalCenter; text: "直采 FFT"; font.family: root.theme.fontFamily; font.pixelSize: 11; color: UiState.vizEffect === "spectrum" ? root.redditBg : root.redditMuted }
                            }
                            MouseArea { anchors.fill: parent; cursorShape: Qt.PointingHandCursor; onClicked: { UiState.vizEffect = "spectrum"; UiState.vizEffectAutoOff = false; Exec.sh("printf 'spectrum' > " + Quickshell.env("HOME") + "/.cache/by-mgr/qs-vizeffect"); } }
                        }
                        Rectangle {
                            width: (parent.width - 28) / 3; height: 64; radius: 16
                            color: UiState.vizEffect === "off" ? root.redditGold : root.redditCard
                            border.width: 1
                            border.color: UiState.vizEffect === "off" ? "transparent" : root.redditBorder
                            Column {
                                anchors.centerIn: parent
                                spacing: 2
                                Text { anchors.horizontalCenter: parent.horizontalCenter; text: "关闭"; font.family: root.theme.fontFamily; font.pixelSize: 13; font.bold: true; color: UiState.vizEffect === "off" ? root.redditBg : root.redditFg }
                                Text { anchors.horizontalCenter: parent.horizontalCenter; text: "静默基线"; font.family: root.theme.fontFamily; font.pixelSize: 11; color: UiState.vizEffect === "off" ? root.redditBg : root.redditMuted }
                            }
                            MouseArea { anchors.fill: parent; cursorShape: Qt.PointingHandCursor; onClicked: { UiState.vizEffect = "off"; UiState.vizEffectAutoOff = false; Exec.sh("printf 'off' > " + Quickshell.env("HOME") + "/.cache/by-mgr/qs-vizeffect"); } }
                        }
                    }
                    // 音乐行（旧版音乐页独有，滑杆已在新版有）：音乐模块 + 播放键/歌词显隐
                    Row {
                        width: parent.width
                        spacing: 14
                        Rectangle {
                            width: (parent.width - 14) / 2; height: 64; radius: 16
                            color: BarState.flagM ? root.redditCard : root.redditGold
                            border.width: 1
                            border.color: BarState.flagM ? root.redditBorder : "transparent"
                            Row {
                                anchors { fill: parent; leftMargin: 14; rightMargin: 12 }
                                spacing: 8
                                Text { anchors.verticalCenter: parent.verticalCenter; text: "音乐模块"; font.family: root.theme.fontFamily; font.pixelSize: 14; font.bold: true; color: BarState.flagM ? root.redditFg : root.redditBg }
                                Item { width: 1; height: 1 }
                                Text { anchors.verticalCenter: parent.verticalCenter; text: BarState.flagM ? "已隐藏" : "显示中"; font.family: root.theme.fontFamily; font.pixelSize: 12; color: BarState.flagM ? root.redditMuted : root.redditBg }
                            }
                            MouseArea { anchors.fill: parent; cursorShape: Qt.PointingHandCursor; onClicked: { Exec.sh("bash " + Exec.commonDir + "/toggle-music.sh"); BarState.refresh(); } }
                        }
                        Rectangle {
                            width: (parent.width - 14) / 2; height: 64; radius: 16
                            color: BarState.flagT ? root.redditCard : root.redditGold
                            border.width: 1
                            border.color: BarState.flagT ? root.redditBorder : "transparent"
                            Row {
                                anchors { fill: parent; leftMargin: 14; rightMargin: 12 }
                                spacing: 8
                                Text { anchors.verticalCenter: parent.verticalCenter; text: "播放键/歌词"; font.family: root.theme.fontFamily; font.pixelSize: 14; font.bold: true; color: BarState.flagT ? root.redditFg : root.redditBg }
                                Item { width: 1; height: 1 }
                                Text { anchors.verticalCenter: parent.verticalCenter; text: BarState.flagT ? "已隐藏" : "显示中"; font.family: root.theme.fontFamily; font.pixelSize: 12; color: BarState.flagT ? root.redditMuted : root.redditBg }
                            }
                            MouseArea { anchors.fill: parent; cursorShape: Qt.PointingHandCursor; onClicked: { Exec.sh("bash " + Exec.commonDir + "/toggle-music-tail.sh"); BarState.refresh(); } }
                        }
                    }
                }
            }
        }
    }

    function fmtTime(d) {
        var t = d instanceof Date ? d : new Date(d);
        if (isNaN(t.getTime())) return "";
        return String(t.getHours()).padStart(2, "0") + ":" + String(t.getMinutes()).padStart(2, "0");
    }
}
