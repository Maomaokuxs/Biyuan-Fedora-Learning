import QtQuick
import Quickshell
import Quickshell.Io
import QtQuick.Shapes

// Reddit 风格控制中心（居中弹窗）：左侧竖图标栏 + 右侧两列网格。
// 点时钟打开，点击时钟 / 点面板外关闭。高亮跟主题 accent、背景按 theme.bg 分昼夜，其余色写死。
Item {
    id: root
    property var theme
    property string screenName: ""
    // 栏方向（shell 传入 UiState.barDirection）：动画原点、圆角、分割线
    // 的朝向全部跟它走；默认 top，与改前一致。
    property string barDir: "top"
    signal requestClose
    // 面板是否打开（由 shell 传入 UiState.ccOpen）：驱动 NotchLayer 式进出动画。
    // 时钟是环境元素（居中召唤），面板从正中长出、不横向滑移（origin 0）。
    property bool active: false
    // 当前页（左侧图标栏切换）：0 主页 / 1 网络 / 2 声音 / 3 显示 / 4 通知 / 5 设置 / 6 壁纸 / 7 电源
    property int currentPage: 0
    // 网络页内子页：wifi / bt（点顶部 Network / Bluetooth 卡切换下方列表）
    property string netSub: "wifi"
    // 内容是否在屏上（透明度 > 0.01）：供 shell 把窗口 visible 跟它走，
    // 面板完全淡出后窗口才隐藏，否则常驻的透明窗口会挡住那块区域的点击/滚轮。
    property bool shown: animWrap.visible
    onActiveChanged: { if (active) barDetect.detect(); }
    // 密码框打开时才需要键盘焦点（其余时间 None，点栏上其他胶囊不被焦点转移吃掉第一次点击）
    property bool needsKeyboard: wifiList.pwdSsid !== ""
    // 内容高度（供窗口跟内容走）：按首页定死（左右两边取高的一边 + Row 上下边距 20×2），切页不再变高。
    property real contentHeight: Math.max(navCol.implicitHeight, page0.implicitHeight) + 40

    // 配色：高亮跟主题 accent 走；背景按 theme.bg 亮度分昼夜（<0.5 为夜），
    // 字色随背景翻（白底白字看不见）；其余颜色一律写死不动。
    // 亮度用属性绑定算，theme.bg 变（昼夜/换壁纸）时自动重算；theme 为空时按夜里算。
    property bool isNight: {
        if (!root.theme || !root.theme.bg) return true;
        var c = root.theme.bg;
        return (0.299 * c.r + 0.587 * c.g + 0.114 * c.b) < 0.5;
    }
    property color redditBg: root.isNight ? "#0b0b0b" : "#ffffff"
    property color redditCard: root.isNight ? "#191919" : "#f2f2f2"
    property color redditGold: root.theme ? root.theme.accent : "#d8b45a"
    property color redditFg: root.isNight ? "#f0f0f0" : "#161616"
    property color redditMuted: root.isNight ? "#9a9a9a" : "#6f6f6f"
    property color redditBorder: root.isNight ? "#2c2c2c" : "#e2e2e2"
    property color redditTrack: root.isNight ? "#3a3a3a" : "#dcdcdc"
    property color redditInset: root.isNight ? "#101010" : "#ffffff"

    // 外壳四角半径：贴栏边的两角 32、自由边的两角 22（32 跟着栏走）
    readonly property real rTL: (root.barDir === "top" || root.barDir === "left") ? 32 : 22
    readonly property real rTR: (root.barDir === "top" || root.barDir === "right") ? 32 : 22
    readonly property real rBR: (root.barDir === "bottom" || root.barDir === "right") ? 32 : 22
    readonly property real rBL: (root.barDir === "bottom" || root.barDir === "left") ? 32 : 22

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

    // ---- Wi-Fi 列表后端（nmcli 扫描/连接/断开） ----
    // 密码只放内存变量（pwdText），连接命令用 Process argv 数组传参，不拼 shell 字符串，
    // 用完立即清空，不写文件、不打日志。
    Item {
        id: wifiList
        property var nets: []
        property var savedNames: []
        property bool scanning: false
        property bool connecting: false
        property string status: ""
        property string pwdSsid: ""
        property string pwdText: ""
        property string connectingSsid: ""
        function scan() {
            if (!toggles.wifiOn) {
                wifiList.status = "Wi-Fi 已关闭，先打开开关";
                return;
            }
            if (wifiList.scanning || wifiList.connecting) return;
            wifiList.scanning = true;
            wifiList.status = "正在扫描…";
            wifiList.pwdSsid = "";
            wifiList.pwdText = "";
            rescanProc.running = true;
        }
        // Wi-Fi 在本页开关状态变了：开→1 秒后自动扫一次；关→清空列表并提示（只监听 toggles，不改它）
        Connections {
            target: toggles
            function onWifiOnChanged() {
                if (root.currentPage !== 1) return;
                if (toggles.wifiOn) wifiOnTimer.restart();
                else {
                    wifiList.nets = [];
                    wifiList.pwdSsid = "";
                    wifiList.pwdText = "";
                    wifiList.status = "Wi-Fi 已关闭，先打开开关";
                }
            }
        }
        Timer { id: wifiOnTimer; interval: 1000; onTriggered: wifiList.scan() }
        Timer { id: refreshListTimer; interval: 1500; onTriggered: listProc.running = true }
        Component.onCompleted: savedProc.running = true
        Process {
            id: savedProc
            command: ["nmcli", "--escape", "no", "-t", "-f", "NAME", "connection", "show"]
            stdout: StdioCollector {
                onStreamFinished: {
                    var names = [];
                    var lines = String(text).split("\n");
                    for (var i = 0; i < lines.length; i++) {
                        var n = lines[i].trim();
                        if (n !== "") names.push(n);
                    }
                    wifiList.savedNames = names;
                }
            }
        }
        Process {
            id: rescanProc
            command: ["nmcli", "device", "wifi", "rescan"]
            onExited: function(exitCode, exitStatus) { rescanWait.restart(); }
        }
        Timer { id: rescanWait; interval: 3000; onTriggered: listProc.running = true }
        Process {
            id: listProc
            command: ["nmcli", "--escape", "no", "-t", "-f", "SSID,SIGNAL,SECURITY,IN-USE", "device", "wifi", "list", "--rescan", "no"]
            stdout: StdioCollector {
                onStreamFinished: {
                    wifiList.scanning = false;
                    wifiList.parseList(this.text);
                    if (wifiList.status === "正在扫描…")
                        wifiList.status = wifiList.nets.length === 0 ? "未找到网络" : "";
                }
            }
        }
        // 从右往左拆：最后一段 IN-USE（'*' 为已连接）、倒数第二 SECURITY、倒数第三 SIGNAL，
        // 剩下的拼回 SSID（含冒号也不怕；nmcli 已用 --escape no，冒号不转义）。
        // 空 SSID 的行跳过（隐藏网络暂不支持）。同 SSID 去重留信号最强，已连接的优先。
        function parseList(text) {
            var lines = String(text).split("\n");
            var bySsid = {};
            for (var i = 0; i < lines.length; i++) {
                var line = lines[i].replace(/\r$/, "");
                if (line === "") continue;
                var parts = line.split(":");
                if (parts.length < 4) continue;
                var inUse = parts.pop();
                var security = parts.pop();
                var signal = parts.pop();
                var ssid = parts.join(":");
                if (ssid === "") continue;
                var sig = parseInt(signal, 10);
                if (isNaN(sig)) sig = 0;
                var entry = bySsid[ssid];
                if (!entry) {
                    bySsid[ssid] = { ssid: ssid, signal: sig, security: security, connected: (inUse === "*") };
                } else {
                    if (inUse === "*") entry.connected = true;
                    if (sig > entry.signal) { entry.signal = sig; entry.security = security; }
                }
            }
            var arr = [];
            for (var k in bySsid) arr.push(bySsid[k]);
            arr.sort(function(a, b) {
                if (a.connected !== b.connected) return a.connected ? -1 : 1;
                return b.signal - a.signal;
            });
            wifiList.nets = arr;
        }
        function onRowClicked(net) {
            if (wifiList.connecting) return;
            wifiList.pwdSsid = "";
            wifiList.pwdText = "";
            if (net.connected) {
                wifiList.status = "正在断开…";
                disconnectProc.running = true;
            } else if (wifiList.savedNames.indexOf(net.ssid) >= 0) {
                wifiList.startConnect(net.ssid, ["nmcli", "connection", "up", "id", net.ssid]);
            } else if (net.security === "") {
                wifiList.startConnect(net.ssid, ["nmcli", "device", "wifi", "connect", net.ssid]);
            } else {
                wifiList.pwdSsid = net.ssid;
            }
        }
        function startConnect(ssid, argv) {
            wifiList.connecting = true;
            wifiList.connectingSsid = ssid;
            wifiList.status = "正在连接 " + ssid + "…";
            connectProc.command = argv;
            connectProc.running = true;
        }
        function connectWithPassword() {
            if (wifiList.pwdSsid === "" || wifiList.pwdText === "") return;
            var ssid = wifiList.pwdSsid;
            var pwd = wifiList.pwdText;
            wifiList.pwdText = "";
            wifiList.startConnect(ssid, ["nmcli", "device", "wifi", "connect", ssid, "password", pwd]);
        }
        function cancelPassword() {
            wifiList.pwdSsid = "";
            wifiList.pwdText = "";
        }
        Process {
            id: connectProc
            onExited: function(exitCode, exitStatus) {
                wifiList.connecting = false;
                if (exitCode === 0) {
                    wifiList.status = "已连接 " + wifiList.connectingSsid;
                    wifiList.pwdSsid = "";
                    wifiList.pwdText = "";
                    wifiList.connectingSsid = "";
                    savedProc.running = true;
                    refreshListTimer.restart();
                } else {
                    wifiList.status = "连接失败（密码可能不对）";
                }
            }
        }
        Process {
            id: disconnectProc
            command: ["nmcli", "device", "disconnect", "wlp4s0"]
            onExited: function(exitCode, exitStatus) {
                wifiList.status = "";
                refreshListTimer.restart();
            }
        }
    }


    // ---- 蓝牙列表后端（bluetoothctl 扫描/连接/断开/配对） ----
    // 与 wifiList 同结构：扫描、列表、行点击。无密码（配对不写文件、不打日志）。
    Item {
        id: btList
        property var devs: []
        property bool scanning: false
        property bool connecting: false
        property string connectingMac: ""
        property string connectingName: ""
        property string status: ""
        property bool pairFailed: false
        function scan() {
            if (!toggles.btOn) {
                btList.status = "蓝牙已关闭，先打开开关";
                return;
            }
            if (btList.scanning || btList.connecting) return;
            btList.scanning = true;
            btList.status = "正在扫描…";
            btList.pairFailed = false;
            btScanProc.running = true;
        }
        // 蓝牙在本页开关状态变了：开且在蓝牙子页→1 秒后自动扫一次；关→清空列表并提示（只监听 toggles，不改它）
        Connections {
            target: toggles
            function onBtOnChanged() {
                if (root.currentPage !== 1) return;
                if (toggles.btOn) {
                    if (root.netSub === "bt") btOnTimer.restart();
                } else {
                    btList.devs = [];
                    btList.pairFailed = false;
                    btList.status = "蓝牙已关闭，先打开开关";
                }
            }
        }
        Timer { id: btOnTimer; interval: 1000; onTriggered: btList.scan() }
        Timer { id: refreshBtTimer; interval: 1500; onTriggered: btListProc.running = true }
        Process {
            id: btScanProc
            command: ["bash", "-c", "bluetoothctl --timeout 6 scan on >/dev/null 2>&1; echo ---PAIRED---; bluetoothctl devices Paired; echo ---CONNECTED---; bluetoothctl devices Connected; echo ---ALL---; bluetoothctl devices"]
            stdout: StdioCollector {
                onStreamFinished: {
                    btList.scanning = false;
                    btList.parseScan(this.text);
                    if (btList.status === "正在扫描…")
                        btList.status = btList.devs.length === 0 ? "未找到设备" : "";
                }
            }
        }
        // 只重读设备列表（连接/断开后刷新，不重新扫描）
        Process {
            id: btListProc
            command: ["bash", "-c", "echo ---PAIRED---; bluetoothctl devices Paired; echo ---CONNECTED---; bluetoothctl devices Connected; echo ---ALL---; bluetoothctl devices"]
            stdout: StdioCollector { onStreamFinished: btList.parseScan(this.text) }
        }
        // 按 ---PAIRED--- / ---CONNECTED--- / ---ALL--- 三段解析，MAC 去重：
        // 已连接置顶、已配对其次、其余按发现顺序。
        function parseScan(text) {
            var lines = String(text).split("\n");
            var section = "";
            var byMac = {};
            var order = [];
            for (var i = 0; i < lines.length; i++) {
                var line = lines[i].replace(/\\r$/, "").trim();
                if (line === "---PAIRED---") { section = "paired"; continue; }
                if (line === "---CONNECTED---") { section = "connected"; continue; }
                if (line === "---ALL---") { section = "all"; continue; }
                var m = /^Device ([0-9A-F:]{17}) ?(.*)$/.exec(line);
                if (!m) continue;
                var mac = m[1];
                var name = m[2].trim();
                if (name === "") name = mac;
                var e = byMac[mac];
                if (!e) {
                    e = { mac: mac, name: name, paired: false, connected: false, idx: order.length };
                    byMac[mac] = e;
                    order.push(e);
                }
                if (section === "paired") e.paired = true;
                if (section === "connected") { e.connected = true; e.paired = true; }
                if (name !== mac) e.name = name;
            }
            order.sort(function(a, b) {
                var ra = a.connected ? 0 : (a.paired ? 1 : 2);
                var rb = b.connected ? 0 : (b.paired ? 1 : 2);
                if (ra !== rb) return ra - rb;
                return a.idx - b.idx;
            });
            btList.devs = order;
        }
        function onRowClicked(dev) {
            if (btList.connecting) return;
            btList.pairFailed = false;
            if (dev.connected) {
                btList.connecting = true;
                btList.connectingMac = dev.mac;
                btList.connectingName = dev.name;
                btList.status = "正在断开 " + dev.name + "…";
                btDiscProc.command = ["bluetoothctl", "disconnect", dev.mac];
                btDiscProc.running = true;
            } else if (dev.paired) {
                btList.startConnect(dev.mac, dev.name, ["bluetoothctl", "connect", dev.mac]);
            } else {
                btList.connecting = true;
                btList.connectingMac = dev.mac;
                btList.connectingName = dev.name;
                btList.status = "正在配对 " + dev.name + "…";
                btPairProc.command = ["timeout", "20", "bluetoothctl", "pair", dev.mac];
                btPairProc.running = true;
            }
        }
        function startConnect(mac, name, argv) {
            btList.connecting = true;
            btList.connectingMac = mac;
            btList.connectingName = name;
            btList.status = "正在连接 " + name + "…";
            btConnectProc.command = argv;
            btConnectProc.running = true;
        }
        function launchBlueman() {
            Exec.sh("blueman-manager & disown");
        }
        Process {
            id: btPairProc
            onExited: function(exitCode, exitStatus) {
                if (exitCode === 0) {
                    btTrustProc.command = ["bluetoothctl", "trust", btList.connectingMac];
                    btTrustProc.running = true;
                } else {
                    btList.connecting = false;
                    btList.status = "配对失败（可能需要 PIN），可点下方按钮用 Blueman 配对";
                    btList.pairFailed = true;
                }
            }
        }
        Process {
            id: btTrustProc
            onExited: function(exitCode, exitStatus) {
                btList.startConnect(btList.connectingMac, btList.connectingName, ["bluetoothctl", "connect", btList.connectingMac]);
            }
        }
        Process {
            id: btConnectProc
            onExited: function(exitCode, exitStatus) {
                btList.connecting = false;
                if (exitCode === 0) {
                    btList.status = "已连接 " + btList.connectingName;
                    refreshBtTimer.restart();
                } else {
                    btList.status = "连接失败";
                }
            }
        }
        Process {
            id: btDiscProc
            onExited: function(exitCode, exitStatus) {
                btList.connecting = false;
                btList.status = "";
                refreshBtTimer.restart();
            }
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

    // ---- 取色器切换后端：读/写 ~/.config/huehub/config.toml 的
    // engine 项（默认 hellwal），切完对当前壁纸重跑 theme-sync.sh
    // 让新取色器生效。
    Item {
        id: engineSel
        property string current: "hellwal"
        function detect() { engineProc.running = true; }
        function select(id) {
            if (id !== "wallust" && id !== "hellwal") return;
            if (id === engineSel.current) return;
            engineSel.current = id;
            var wall = wallList.current.replace(/'/g, "'\\''");
            engineApplyProc.command = ["bash", "-c", "bash " + Quickshell.shellDir + "/scripts/engine-switch.sh '" + id + "' '" + wall + "'"];
            engineApplyProc.running = true;
        }
        Component.onCompleted: engineSel.detect()
        Process {
            id: engineProc
            command: ["bash", "-c", "awk -F= '/^engine *=/ {gsub(/[\" ]/, \"\", $2); print $2; exit}' ~/.config/huehub/config.toml 2>/dev/null"]
            stdout: StdioCollector {
                onStreamFinished: {
                    var t = String(text).trim();
                    engineSel.current = (t === "wallust" || t === "hellwal") ? t : "hellwal";
                }
            }
        }
        Process {
            id: engineApplyProc
            command: ["bash", "-c", "true"]
        }
    }

    // ---- 壁纸页后端：壁纸列表复用 wallthumbs.sh，动态取色开关接
    // theme-sync.sh 的 palette-mode 契约（~/.config/by-mgr/state/palette-mode：
    // dynamic/default，缺省 dynamic；默认色板
    // ~/.config/by-mgr/state/default-palette.json；选中的变体
    // ~/.cache/by-mgr/selected-palette.json）。四象限均色（palList）直接调
    // huehub quadrant 取四个区的均色，按左上/右上/左下/右下排成 2×2 展示。
    Item {
        id: wallList
        property var files: []
        property var filesBuf: []
        property string current: ""
        function refresh() {
            wallList.filesBuf = [];
            if (!wallListProc.running) wallListProc.running = true;
            if (!wallCurProc.running) wallCurProc.running = true;
        }
        function isCurrent(url) {
            var u = String(url || "");
            return ("file://" + wallList.current === u) || (wallList.current === u.replace(/^file:\/\//, ""));
        }
        function applyWall(fileUrl) {
            var p = String(fileUrl).replace(/^file:\/\//, "");
            if (p === "") return;
            Exec.sh('bash ~/.config/niri/scripts/theme-sync.sh "' + p + '"');
            wallList.current = p;
            palList.refresh();
        }
        Process {
            id: wallListProc
            command: ["bash", "-c", "bash " + Quickshell.shellDir + "/scripts/wallthumbs.sh list"]
            stdout: StdioCollector {
                onStreamFinished: {
                    var buf = [];
                    var lines = String(text).split("\n");
                    for (var i = 0; i < lines.length; i++) {
                        var ln = lines[i].trim();
                        if (ln === "") continue;
                        try {
                            var j = JSON.parse(ln);
                            if (j && j.url) buf.push({ name: j.name || "", url: j.url, thumb: j.thumb || j.url });
                        } catch (e) {}
                    }
                    wallList.files = buf;
                }
            }
        }
        Process {
            id: wallCurProc
            command: ["bash", "-c", "cat ~/.cache/by-mgr/last-wallpaper 2>/dev/null"]
            stdout: StdioCollector {
                onStreamFinished: {
                    wallList.current = String(text).trim();
                    if (root.currentPage === 6) palList.refresh();
                }
            }
        }
    }
    Item {
        id: dynColor
        property bool on: true
        property string mode: "dynamic"
        property string prevMode: "dynamic"
        function refresh() { if (!dynModeProc.running) dynModeProc.running = true; }
        function toggle() {
            var m;
            if (dynColor.on) {
                dynColor.prevMode = dynColor.mode === "default" ? "dynamic" : dynColor.mode;
                m = "default";
                dynColor.on = false;
            } else {
                m = dynColor.prevMode;
                dynColor.on = true;
            }
            var cmd = "printf '%s' '" + m + "' > " + Paths.paletteModeFile;
            if (wallList.current !== "")
                cmd += " && bash ~/.config/niri/scripts/theme-sync.sh '" + wallList.current.replace(/'/g, "'\\''") + "'";
            dynApplyProc.command = ["bash", "-c", cmd];
            dynApplyProc.running = true;
            dynConfirmTimer.restart();
        }
        Timer { id: dynConfirmTimer; interval: 1500; onTriggered: dynColor.refresh(); }
        Process {
            id: dynModeProc
            command: ["bash", "-c", "cat " + Paths.paletteModeFile + " 2>/dev/null"]
            stdout: StdioCollector {
                onStreamFinished: {
                    var t = String(text).trim();
                    dynColor.mode = t === "" ? "dynamic" : t;
                    dynColor.on = dynColor.mode !== "default";
                    if (dynColor.mode !== "default") dynColor.prevMode = dynColor.mode;
                }
            }
        }
        Process {
            id: dynApplyProc
            command: ["bash", "-c", "true"]
        }
    }

    // ---- 四象限色卡：huehub quadrant-palette 取当前壁纸四个区各 16 色
    // （每区当一张独立图取色），按左上/右上/左下/右下排成 2×2 四张卡，
    // 每张卡内两排色带放该象限挑出的主色。点一张卡就把该象限的 16 色板
    // 写进 selected-palette.json 当选定色板，再跑 theme-sync.sh 切过去。
    Item {
        id: palList
        property var quadPalettes: []
        property string selectedQuad: ""
        function modeFlag() { return root.isNight ? "--dark" : "--light"; }
        function modeName() { return root.isNight ? "dark" : "light"; }
        function refresh() {
            if (palProc.running) return;
            if (wallList.current === "") return;
            palProc.command = ["bash", "-c", "\"$HOME\"/.local/bin/huehub quadrant-palette --wallpaper '" + wallList.current.replace(/'/g, "'\\''") + "' " + modeFlag()];
            palProc.running = true;
            if (!palSelProc.running) palSelProc.running = true;
        }
        function applyQuad(quad) {
            if (wallList.current === "") return;
            var wall = wallList.current.replace(/'/g, "'\\''");
            var mode = modeName();
            palApplyProc.command = ["bash", "-c", "WALL='" + wall + "'; ENG=$(awk -F= '/^engine *=/ {gsub(/[\" ]/, \"\", $2); print $2; exit}' ~/.config/huehub/config.toml 2>/dev/null); [ -z \"$ENG\" ] && ENG=hellwal; \"$HOME\"/.local/bin/huehub quadrant-palette --wallpaper \"$WALL\" " + (root.isNight ? "--dark" : "--light") + " | jq '.\"" + quad + "\"' > ~/.cache/by-mgr/selected-palette.json && printf '%s' \"$ENG|" + mode + "\" > " + Paths.selectedVariantFile + " && printf dynamic > " + Paths.paletteModeFile + " && bash ~/.config/niri/scripts/theme-sync.sh \"$WALL\""];
            palApplyProc.running = true;
            palList.selectedQuad = quad;
        }
        Process {
            id: palProc
            command: ["bash", "-c", "true"]
            stdout: StdioCollector {
                onStreamFinished: {
                    try {
                        var j = JSON.parse(String(text));
                        var order = ["top_left", "top_right", "bottom_left", "bottom_right"];
                        var out = [];
                        for (var qi = 0; qi < order.length; qi++) {
                            var q = j[order[qi]];
                            if (!q || !q.colors) return;
                            var dots = [(q.special && q.special.background) || "#000000"];
                            for (var ci = 0; ci <= 14; ci++)
                                dots.push(q.colors["color" + ci] || "#888888");
                            out.push({ quad: order[qi], dots: dots, bg: (q.special && q.special.background) || "" });
                        }
                        if (out.length === 4) palList.quadPalettes = out;
                    } catch (e) {}
                }
            }
        }
        Process {
            id: palSelProc
            command: ["bash", "-c", "cat ~/.cache/by-mgr/selected-palette.json 2>/dev/null"]
            stdout: StdioCollector {
                onStreamFinished: {
                    try {
                        var j = JSON.parse(String(text));
                        var bg = j.background || "";
                        for (var i = 0; i < palList.quadPalettes.length; i++) {
                            if (bg !== "" && palList.quadPalettes[i].bg === bg) {
                                palList.selectedQuad = palList.quadPalettes[i].quad;
                                return;
                            }
                        }
                    } catch (e) {}
                }
            }
        }
        Process {
            id: palApplyProc
            command: ["bash", "-c", "true"]
        }
    }

    // ---- 进出动画层（仿 diegomalagrida NotchLayer） ----
    // 不透明度走贝塞尔（进 210ms OutCubic，出 110ms InQuad）；缩放与下坠走弹簧
    // （spring 4.0 / damping 0.42）；面板从贴栏边长出（transformOrigin 跟 barDir 走），
    // 关闭时先淡出再隐藏（visible 跟 opacity 走），所以退出也有动画。
    Item {
        id: animWrap
        anchors.fill: parent
        visible: opacity > 0.01
        // 生长原点：贴栏边（top→顶边、bottom→底边、left→左边、right→右边）
        transformOrigin: root.barDir === "bottom" ? Item.Bottom : (root.barDir === "left" ? Item.Left : (root.barDir === "right" ? Item.Right : Item.Top))

        opacity: root.active ? 1 : 0
        Behavior on opacity {
            NumberAnimation { duration: root.active ? 210 : 110; easing.type: root.active ? Easing.OutCubic : Easing.InQuad }
        }

        scale: root.active ? 1 : 0.92
        Behavior on scale {
            SpringAnimation { spring: 4.0; damping: 0.42; epsilon: 0.001 }
        }

        // 下坠量（未打开时朝贴栏边偏 16px：top 上、bottom 下、left 左、right 右），打开归零
        property real drop: root.active ? 0 : 16
        Behavior on drop {
            SpringAnimation { spring: 4.0; damping: 0.42; epsilon: 0.25 }
        }
        transform: Translate {
            x: (root.barDir === "left" || root.barDir === "right") ? (root.barDir === "left" ? -animWrap.drop : animWrap.drop) : 0
            y: (root.barDir === "top" || root.barDir === "bottom") ? (root.barDir === "top" ? -animWrap.drop : animWrap.drop) : 0
        }
        // ---- 外壳：贴栏边的两角 32 半圆过渡收进 bar，自由边两角 22 ----
        // Rectangle 四角只能同半径，改用 Shape；路径内收 0.5px 让 1px 描边完整落在窗内。
        Shape {
            id: shellShape
            anchors.fill: parent
            ShapePath {
                strokeColor: root.redditBorder
                strokeWidth: 1
                fillColor: root.redditBg
                startX: root.rTL; startY: 0.5
                PathLine { x: shellShape.width - root.rTR; y: 0.5 }
                PathArc { x: shellShape.width - 0.5; y: root.rTR; radiusX: root.rTR - 0.5; radiusY: root.rTR - 0.5; direction: PathArc.Clockwise }
                PathLine { x: shellShape.width - 0.5; y: shellShape.height - root.rBR }
                PathArc { x: shellShape.width - root.rBR; y: shellShape.height - 0.5; radiusX: root.rBR - 0.5; radiusY: root.rBR - 0.5; direction: PathArc.Clockwise }
                PathLine { x: root.rBL; y: shellShape.height - 0.5 }
                PathArc { x: 0.5; y: shellShape.height - root.rBL; radiusX: root.rBL - 0.5; radiusY: root.rBL - 0.5; direction: PathArc.Clockwise }
                PathLine { x: 0.5; y: root.rTL }
                PathArc { x: root.rTL; y: 0.5; radiusX: root.rTL - 0.5; radiusY: root.rTL - 0.5; direction: PathArc.Clockwise }
            }
            // 与栏交界的 1px 分割细线：跟着贴栏边走（横向沿顶/底边、竖向沿左/右边），
            // 两端按贴栏边的 32 圆角内缩
            // （贴栏边的描边在窗口边缘会被裁掉半个像素，另加这条 1px 线保证看得见）
            Rectangle {
                x: root.barDir === "left" ? 0 : (root.barDir === "right" ? parent.width - 1 : 32)
                y: root.barDir === "top" ? 0 : (root.barDir === "bottom" ? parent.height - 1 : 32)
                width: (root.barDir === "left" || root.barDir === "right") ? 1 : parent.width - 64
                height: (root.barDir === "left" || root.barDir === "right") ? parent.height - 64 : 1
                color: root.redditBorder
            }

            Row {
                anchors { fill: parent; margins: 20 }
                spacing: 16

                // ============ 左侧竖图标栏（分页导航，点图标切页） ============
                Column {
                    id: navCol
                    width: 48
                    height: parent.height
                    spacing: 22
                    Rectangle {
                        width: 40; height: 40; radius: 12
                        anchors.horizontalCenter: parent.horizontalCenter
                        color: root.currentPage === 0 ? root.redditGold : "transparent"
                        Text {
                            anchors.centerIn: parent
                            text: "\u{F0570}"; font.family: root.theme.fontFamily; font.pixelSize: 20
                            color: root.currentPage === 0 ? root.redditBg : root.redditFg
                        }
                        MouseArea { anchors.fill: parent; onClicked: root.currentPage = 0 }
                    }
                    Rectangle {
                        width: 40; height: 40; radius: 12
                        anchors.horizontalCenter: parent.horizontalCenter
                        color: root.currentPage === 1 ? root.redditGold : "transparent"
                        Text {
                            anchors.centerIn: parent
                            text: "\u{F05A9}"; font.family: root.theme.fontFamily; font.pixelSize: 20
                            color: root.currentPage === 1 ? root.redditBg : root.redditFg
                        }
                        MouseArea { anchors.fill: parent; onClicked: root.currentPage = 1 }
                    }
                    Rectangle {
                        width: 40; height: 40; radius: 12
                        anchors.horizontalCenter: parent.horizontalCenter
                        color: root.currentPage === 2 ? root.redditGold : "transparent"
                        Text {
                            anchors.centerIn: parent
                            text: "\u{F057E}"; font.family: root.theme.fontFamily; font.pixelSize: 20
                            color: root.currentPage === 2 ? root.redditBg : volSink.muted ? root.redditMuted : root.redditFg
                        }
                        MouseArea { anchors.fill: parent; onClicked: root.currentPage = 2 }
                    }
                    Rectangle {
                        width: 40; height: 40; radius: 12
                        anchors.horizontalCenter: parent.horizontalCenter
                        color: root.currentPage === 3 ? root.redditGold : "transparent"
                        Text {
                            anchors.centerIn: parent
                            text: "\u{F0379}"; font.family: root.theme.fontFamily; font.pixelSize: 20
                            color: root.currentPage === 3 ? root.redditBg : root.redditFg
                        }
                        MouseArea { anchors.fill: parent; onClicked: root.currentPage = 3 }
                    }
                    Rectangle {
                        width: 40; height: 40; radius: 12
                        anchors.horizontalCenter: parent.horizontalCenter
                        color: root.currentPage === 4 ? root.redditGold : "transparent"
                        Text {
                            anchors.centerIn: parent
                            text: "\u{F009A}"; font.family: root.theme.fontFamily; font.pixelSize: 20
                            color: root.currentPage === 4 ? root.redditBg : root.redditFg
                        }
                        MouseArea { anchors.fill: parent; onClicked: root.currentPage = 4 }
                    }
                    Rectangle {
                        width: 40; height: 40; radius: 12
                        anchors.horizontalCenter: parent.horizontalCenter
                        color: root.currentPage === 5 ? root.redditGold : "transparent"
                        Text {
                            anchors.centerIn: parent
                            text: "\u{F0493}"; font.family: root.theme.fontFamily; font.pixelSize: 20
                            color: root.currentPage === 5 ? root.redditBg : root.redditFg
                        }
                        MouseArea { anchors.fill: parent; onClicked: root.currentPage = 5 }
                    }
                    Rectangle {
                        width: 40; height: 40; radius: 12
                        anchors.horizontalCenter: parent.horizontalCenter
                        color: root.currentPage === 6 ? root.redditGold : "transparent"
                        Text {
                            anchors.centerIn: parent
                            text: "\u{F02E9}"; font.family: root.theme.fontFamily; font.pixelSize: 20
                            color: root.currentPage === 6 ? root.redditBg : root.redditFg
                        }
                        MouseArea { anchors.fill: parent; onClicked: root.currentPage = 6 }
                    }
                    Rectangle {
                        width: 40; height: 40; radius: 12
                        anchors.horizontalCenter: parent.horizontalCenter
                        color: root.currentPage === 7 ? root.redditGold : "transparent"
                        Text {
                            anchors.centerIn: parent
                            text: "\u{F0425}"; font.family: root.theme.fontFamily; font.pixelSize: 20
                            color: root.currentPage === 7 ? root.redditBg : root.redditFg
                        }
                        MouseArea { anchors.fill: parent; onClicked: root.currentPage = 7 }
                    }
                }

                // ============ 右侧主内容（8 页，左侧图标栏切换） ============
                Item {
                    id: pageHost
                    width: parent.width - 48 - 16
                    height: Math.max(navCol.implicitHeight, page0.implicitHeight)
                Column {
                    id: page0
                    anchors { left: parent.left; right: parent.right; top: parent.top }
                    spacing: 14
                    visible: root.currentPage === 0
                    Row {
                        width: parent.width; height: 188
                        spacing: 14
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
                        Column {
                            width: (parent.width - 14) / 2; height: 188
                            spacing: 14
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
                                        text: volSink.muted ? "\u{F075F}" : (volSink.vol <= 0 ? "\u{F0581}" : volSink.vol < 0.6 ? "\u{F057F}" : "\u{F057E}")
                                        font.pixelSize: 22; font.family: root.theme.fontFamily; color: root.redditFg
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
                                showKnob: false
                                trackHeight: 10
                                width: parent.width
                                    theme: ({ fg: root.redditGold, muted: root.redditTrack })
                                    value01: volSink.vol
                                    onMoved: ratio => volSink.setVol(ratio, false)
                                    onReleased: ratio => volSink.setVol(ratio, true)
                                }
                            }
                        }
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
                                        font.pixelSize: 22; font.family: root.theme.fontFamily; color: root.redditFg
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
                                showKnob: false
                                trackHeight: 10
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
                    Row {
                        width: parent.width
                        spacing: 14
                        Rectangle {
                            width: (parent.width - 14) / 2; height: 64; radius: 16
                            color: root.redditCard
                            Row {
                                anchors { fill: parent; leftMargin: 14; rightMargin: 12 }
                                spacing: 10
                                Text {
                                    anchors.verticalCenter: parent.verticalCenter
                                    text: "\u{F05A9}"; font.family: root.theme.fontFamily; font.pixelSize: 22
                                    color: toggles.wifiOn ? root.redditFg : root.redditMuted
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
                        Rectangle {
                            width: (parent.width - 14) / 2; height: 64; radius: 16
                            color: root.redditCard
                            Row {
                                anchors { fill: parent; leftMargin: 14; rightMargin: 12 }
                                spacing: 10
                                Text {
                                    anchors.verticalCenter: parent.verticalCenter
                                    text: "\u{F00AF}"; font.family: root.theme.fontFamily; font.pixelSize: 22
                                    color: toggles.btOn ? root.redditFg : root.redditMuted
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
                    Row {
                        width: parent.width
                        spacing: 14
                        Rectangle {
                            width: (parent.width - 14) / 2; height: 64; radius: 16
                            color: root.redditCard
                            Row {
                                anchors { fill: parent; leftMargin: 14; rightMargin: 12 }
                                spacing: 10
                                Text {
                                    anchors.verticalCenter: parent.verticalCenter
                                    text: "\u{F0594}"; font.family: root.theme.fontFamily; font.pixelSize: 22
                                    color: toggles.eyeOn ? root.redditFg : root.redditMuted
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
                        Rectangle {
                            width: (parent.width - 14) / 2; height: 64; radius: 16
                            color: root.redditCard
                            Row {
                                anchors { fill: parent; leftMargin: 14; rightMargin: 12 }
                                spacing: 10
                                Text {
                                    anchors.verticalCenter: parent.verticalCenter
                                    text: "\u{F0208}"; font.family: root.theme.fontFamily; font.pixelSize: 22
                                    color: toggles.dndOn ? root.redditFg : root.redditMuted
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
                    Rectangle {
                        width: parent.width; height: 110; radius: 16
                        color: root.redditCard
                        Column {
                            anchors { fill: parent; margins: 14 }
                            spacing: 10
                            Row {
                                width: parent.width
                                spacing: 8
                                Text { text: "\u{F009A}"; font.family: root.theme.fontFamily; font.pixelSize: 16; color: root.redditGold; anchors.verticalCenter: parent.verticalCenter }
                                Text {
                                    text: "Notifications"
                                    font.family: "Noto Serif"; font.pixelSize: 16; font.bold: true; color: root.redditFg
                                    anchors.verticalCenter: parent.verticalCenter
                                }
                                Rectangle {
                                    visible: Notifs.history.length > 0
                                    anchors.verticalCenter: parent.verticalCenter
                                    radius: 9; color: "#e5484d"
                                    width: notifBadgeHome.implicitWidth + 14; height: 18
                                    Text {
                                        id: notifBadgeHome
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
                                    color: root.redditInset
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
                }
                Column {
                    id: page1
                    anchors { left: parent.left; right: parent.right; top: parent.top }
                    spacing: 14
                    visible: root.currentPage === 1
                    onVisibleChanged: if (visible) { if (root.netSub === "bt") btList.scan(); else wifiList.scan() }
                    Row {
                        id: netRow
                        width: parent.width
                        spacing: 14
                        Rectangle {
                            width: (parent.width - 14) / 2; height: 64; radius: 16
                            color: root.redditCard
                            border.width: 1
                            border.color: root.netSub === "wifi" ? root.redditGold : root.redditBorder
                            // 先声明层级在下：点卡片主体切到 WiFi 子页
                            MouseArea { anchors.fill: parent; cursorShape: Qt.PointingHandCursor; onClicked: { root.netSub = "wifi"; wifiList.scan() } }
                            Row {
                                anchors { fill: parent; leftMargin: 14; rightMargin: 12 }
                                spacing: 10
                                Text {
                                    anchors.verticalCenter: parent.verticalCenter
                                    text: "\u{F05A9}"; font.family: root.theme.fontFamily; font.pixelSize: 22
                                    color: toggles.wifiOn ? root.redditFg : root.redditMuted
                                }
                                Column {
                                    anchors.verticalCenter: parent.verticalCenter
                                    spacing: 2
                                    Text { text: "Network"; font.family: root.theme.fontFamily; font.pixelSize: 14; color: root.redditFg }
                                    Text { text: toggles.wifiOn ? "Wireless" : "Off"; font.family: root.theme.fontFamily; font.pixelSize: 11; color: root.redditMuted }
                                }
                                Item { width: 1; height: 1 }
                                ToggleSwitch {
                                    anchors.verticalCenter: parent.verticalCenter; isOn: toggles.wifiOn
                                    // 开关自己的 MouseArea 层级在上：只切电源，不触发切页
                                    MouseArea { anchors.fill: parent; cursorShape: Qt.PointingHandCursor; onClicked: toggles.toggleWifi(!toggles.wifiOn) }
                                }
                            }
                        }
                        Rectangle {
                            width: (parent.width - 14) / 2; height: 64; radius: 16
                            color: root.redditCard
                            border.width: 1
                            border.color: root.netSub === "bt" ? root.redditGold : root.redditBorder
                            // 先声明层级在下：点卡片主体切到蓝牙子页（顺带收起 WiFi 密码框）
                            MouseArea { anchors.fill: parent; cursorShape: Qt.PointingHandCursor; onClicked: { wifiList.cancelPassword(); root.netSub = "bt"; btList.scan() } }
                            Row {
                                anchors { fill: parent; leftMargin: 14; rightMargin: 12 }
                                spacing: 10
                                Text {
                                    anchors.verticalCenter: parent.verticalCenter
                                    text: "\u{F00AF}"; font.family: root.theme.fontFamily; font.pixelSize: 22
                                    color: toggles.btOn ? root.redditFg : root.redditMuted
                                }
                                Column {
                                    anchors.verticalCenter: parent.verticalCenter
                                    spacing: 2
                                    Text { text: "Bluetooth"; font.family: root.theme.fontFamily; font.pixelSize: 14; color: root.redditFg }
                                    Text { text: toggles.btOn ? "On" : "No Devices"; font.family: root.theme.fontFamily; font.pixelSize: 11; color: root.redditMuted }
                                }
                                Item { width: 1; height: 1 }
                                ToggleSwitch {
                                    anchors.verticalCenter: parent.verticalCenter; isOn: toggles.btOn
                                    // 开关自己的 MouseArea 层级在上：只切电源，不触发切页
                                    MouseArea { anchors.fill: parent; cursorShape: Qt.PointingHandCursor; onClicked: toggles.toggleBt(!toggles.btOn) }
                                }
                            }
                        }
                    }
                    // ---- 附近网络 ----
                    Row {
                        id: headRow
                        width: parent.width
                        spacing: 8
                        Text {
                            anchors.verticalCenter: parent.verticalCenter
                            text: root.netSub === "bt" ? "附近设备" : "附近网络"
                            font.family: root.theme.fontFamily; font.pixelSize: 14; font.bold: true; color: root.redditFg
                        }
                        Item { width: 1; height: 1 }
                        Rectangle {
                            anchors.verticalCenter: parent.verticalCenter
                            width: 64; height: 28; radius: 9
                            color: "transparent"
                            border.width: 1; border.color: root.redditBorder
                            Text { anchors.centerIn: parent; text: "刷新"; font.family: root.theme.fontFamily; font.pixelSize: 12; color: root.redditFg }
                            MouseArea { anchors.fill: parent; cursorShape: Qt.PointingHandCursor; onClicked: root.netSub === "bt" ? btList.scan() : wifiList.scan() }
                        }
                    }
                    Text {
                        id: statusText
                        visible: (root.netSub === "bt" ? btList.status : wifiList.status) !== ""
                        width: parent.width
                        text: root.netSub === "bt" ? btList.status : wifiList.status
                        font.family: root.theme.fontFamily; font.pixelSize: 12; color: root.redditMuted
                    }
                    Flickable {
                        visible: root.netSub === "wifi" && toggles.wifiOn
                        width: parent.width
                        // 列表占满首页定高剩下的空间：状态行/密码框出现时自动收窄，整页不超高
                        height: Math.max(120, pageHost.height - netRow.height - headRow.height - (statusText.visible ? statusText.height : 0) - (pwdBox.visible ? pwdBox.height : 0) - 14 * (2 + (statusText.visible ? 1 : 0) + (pwdBox.visible ? 1 : 0)))
                        contentWidth: width
                        contentHeight: wifiCol.height
                        clip: true
                        boundsBehavior: Flickable.StopAtBounds
                        Column {
                            id: wifiCol
                            width: parent.width
                            spacing: 8
                            Repeater {
                                model: wifiList.nets
                                Rectangle {
                                    required property var modelData
                                    width: parent.width; height: 48; radius: 12
                                    color: root.redditCard
                                    Text {
                                        anchors.left: parent.left; anchors.leftMargin: 14
                                        anchors.right: wifiRowRight.left; anchors.rightMargin: 10
                                        anchors.verticalCenter: parent.verticalCenter
                                        text: modelData.ssid
                                        font.family: root.theme.fontFamily; font.pixelSize: 14
                                        color: modelData.connected ? root.redditGold : root.redditFg
                                        elide: Text.ElideRight
                                    }
                                    Row {
                                        id: wifiRowRight
                                        anchors.right: parent.right; anchors.rightMargin: 14
                                        anchors.verticalCenter: parent.verticalCenter
                                        spacing: 8
                                        Text { text: modelData.signal + "%"; font.family: root.theme.fontFamily; font.pixelSize: 12; color: root.redditMuted }
                                        Text { visible: modelData.security !== ""; text: "\u{F033E}"; font.family: root.theme.fontFamily; font.pixelSize: 13; color: root.redditMuted }
                                        Text { visible: modelData.connected; text: "已连接"; font.family: root.theme.fontFamily; font.pixelSize: 12; font.bold: true; color: root.redditGold }
                                    }
                                    MouseArea { anchors.fill: parent; cursorShape: Qt.PointingHandCursor; onClicked: wifiList.onRowClicked(modelData) }
                                }
                            }
                        }
                    }
                    Flickable {
                        visible: root.netSub === "bt" && toggles.btOn
                        width: parent.width
                        // 与 WiFi 列表同一块区域、同一高度公式（蓝牙模式下 pwdBox 不出现，公式直接复用）
                        height: Math.max(120, pageHost.height - netRow.height - headRow.height - (statusText.visible ? statusText.height : 0) - (pwdBox.visible ? pwdBox.height : 0) - 14 * (2 + (statusText.visible ? 1 : 0) + (pwdBox.visible ? 1 : 0)))
                        contentWidth: width
                        contentHeight: btCol.height
                        clip: true
                        boundsBehavior: Flickable.StopAtBounds
                        Column {
                            id: btCol
                            width: parent.width
                            spacing: 8
                            // 配对失败时出现的 Blueman 入口（放列表顶部、随列表滚动，不占定高之外的空间）
                            Rectangle {
                                visible: btList.pairFailed
                                width: parent.width; height: 36; radius: 9
                                color: "transparent"
                                border.width: 1; border.color: root.redditGold
                                Text { anchors.centerIn: parent; text: "用 Blueman 配对"; font.family: root.theme.fontFamily; font.pixelSize: 13; color: root.redditGold }
                                MouseArea { anchors.fill: parent; cursorShape: Qt.PointingHandCursor; onClicked: btList.launchBlueman() }
                            }
                            Repeater {
                                model: btList.devs
                                Rectangle {
                                    required property var modelData
                                    width: parent.width; height: 48; radius: 12
                                    color: root.redditCard
                                    Text {
                                        anchors.left: parent.left; anchors.leftMargin: 14
                                        anchors.verticalCenter: parent.verticalCenter
                                        text: "\u{F00AF}"; font.family: root.theme.fontFamily; font.pixelSize: 18
                                        color: modelData.connected ? root.redditFg : root.redditMuted
                                    }
                                    Text {
                                        anchors.left: parent.left; anchors.leftMargin: 44
                                        anchors.right: btRowRight.left; anchors.rightMargin: 10
                                        anchors.verticalCenter: parent.verticalCenter
                                        text: modelData.name
                                        font.family: root.theme.fontFamily; font.pixelSize: 14
                                        color: modelData.connected ? root.redditGold : root.redditFg
                                        elide: Text.ElideRight
                                    }
                                    Row {
                                        id: btRowRight
                                        anchors.right: parent.right; anchors.rightMargin: 14
                                        anchors.verticalCenter: parent.verticalCenter
                                        spacing: 8
                                        Text { visible: btList.connecting && btList.connectingMac === modelData.mac; text: "正在连接…"; font.family: root.theme.fontFamily; font.pixelSize: 12; color: root.redditMuted }
                                        Text { text: modelData.connected ? "已连接" : (modelData.paired ? "已配对" : "未配对"); font.family: root.theme.fontFamily; font.pixelSize: 12; font.bold: modelData.connected; color: modelData.connected ? root.redditGold : root.redditMuted }
                                    }
                                    MouseArea { anchors.fill: parent; cursorShape: Qt.PointingHandCursor; onClicked: btList.onRowClicked(modelData) }
                                }
                            }
                        }
                    }
                    Rectangle {
                        id: pwdBox
                        visible: wifiList.pwdSsid !== ""
                        width: parent.width; height: 84; radius: 16
                        color: root.redditCard
                        onVisibleChanged: { if (visible) { pwdInput.text = ""; pwdInput.forceActiveFocus(); } else pwdInput.text = ""; }
                        Column {
                            anchors.fill: parent
                            anchors.margins: 12
                            spacing: 8
                            Text {
                                text: "连接 " + wifiList.pwdSsid
                                font.family: root.theme.fontFamily; font.pixelSize: 12; color: root.redditMuted
                            }
                            Row {
                                width: parent.width
                                spacing: 8
                                Rectangle {
                                    width: parent.width - 8 - 64 - 8 - 64; height: 36; radius: 9
                                    color: root.redditInset
                                    border.width: 1; border.color: root.redditBorder
                                    Text {
                                        anchors.fill: parent
                                        anchors.leftMargin: 10; anchors.rightMargin: 10
                                        verticalAlignment: Text.AlignVCenter
                                        text: "输入 Wi-Fi 密码"
                                        font.family: root.theme.fontFamily; font.pixelSize: 13; color: root.redditMuted
                                        visible: pwdInput.text === ""
                                    }
                                    TextInput {
                                        id: pwdInput
                                        anchors.fill: parent
                                        anchors.leftMargin: 10; anchors.rightMargin: 10
                                        verticalAlignment: TextInput.AlignVCenter
                                        font.family: root.theme.fontFamily; font.pixelSize: 13; color: root.redditFg
                                        echoMode: TextInput.Password
                                        onTextChanged: wifiList.pwdText = text
                                        onAccepted: wifiList.connectWithPassword()
                                        Keys.onEscapePressed: wifiList.cancelPassword()
                                    }
                                }
                                Rectangle {
                                    width: 64; height: 36; radius: 9
                                    color: root.redditGold
                                    Text { anchors.centerIn: parent; text: "连接"; font.family: root.theme.fontFamily; font.pixelSize: 13; font.bold: true; color: root.redditBg }
                                    MouseArea { anchors.fill: parent; cursorShape: Qt.PointingHandCursor; onClicked: wifiList.connectWithPassword() }
                                }
                                Rectangle {
                                    width: 64; height: 36; radius: 9
                                    color: "transparent"
                                    border.width: 1; border.color: root.redditBorder
                                    Text { anchors.centerIn: parent; text: "取消"; font.family: root.theme.fontFamily; font.pixelSize: 13; color: root.redditFg }
                                    MouseArea { anchors.fill: parent; cursorShape: Qt.PointingHandCursor; onClicked: wifiList.cancelPassword() }
                                }
                            }
                        }
                    }
                }
                Column {
                    id: page2
                    anchors { left: parent.left; right: parent.right; top: parent.top }
                    spacing: 14
                    visible: root.currentPage === 2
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
                                    text: volSink.muted ? "\u{F075F}" : (volSink.vol <= 0 ? "\u{F0581}" : volSink.vol < 0.6 ? "\u{F057F}" : "\u{F057E}")
                                    font.pixelSize: 22; font.family: root.theme.fontFamily; color: root.redditFg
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
                            showKnob: false
                            trackHeight: 10
                            width: parent.width
                                theme: ({ fg: root.redditGold, muted: root.redditTrack })
                                value01: volSink.vol
                                onMoved: ratio => volSink.setVol(ratio, false)
                                onReleased: ratio => volSink.setVol(ratio, true)
                            }
                        }
                    }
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
                Column {
                    id: page3
                    anchors { left: parent.left; right: parent.right; top: parent.top }
                    spacing: 14
                    visible: root.currentPage === 3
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
                                    font.pixelSize: 22; font.family: root.theme.fontFamily; color: root.redditFg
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
                            showKnob: false
                            trackHeight: 10
                            width: parent.width
                                theme: ({ fg: root.redditGold, muted: root.redditTrack })
                                value01: briState.pct / 100
                                enabled: !briState.busy
                                onMoved: ratio => { briState.pct = Math.round(ratio * 100); }
                                onReleased: ratio => { briState.pct = Math.round(ratio * 100); briState.commit(briState.pct); }
                            }
                        }
                    }
                    Rectangle {
                        width: parent.width; height: 64; radius: 16
                        color: root.redditCard
                        Row {
                            anchors { fill: parent; leftMargin: 14; rightMargin: 12 }
                            spacing: 10
                            Text {
                                anchors.verticalCenter: parent.verticalCenter
                                text: "\u{F0594}"; font.family: root.theme.fontFamily; font.pixelSize: 22
                                color: toggles.eyeOn ? root.redditFg : root.redditMuted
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
                }
                Column {
                    id: page4
                    anchors { left: parent.left; right: parent.right; top: parent.top }
                    spacing: 14
                    visible: root.currentPage === 4
                    Rectangle {
                        width: parent.width; height: 110; radius: 16
                        color: root.redditCard
                        Column {
                            anchors { fill: parent; margins: 14 }
                            spacing: 10
                            Row {
                                width: parent.width
                                spacing: 8
                                Text { text: "\u{F009A}"; font.family: root.theme.fontFamily; font.pixelSize: 16; color: root.redditGold; anchors.verticalCenter: parent.verticalCenter }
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
                                    color: root.redditInset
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
                    Rectangle {
                        width: parent.width; height: 64; radius: 16
                        color: root.redditCard
                        Row {
                            anchors { fill: parent; leftMargin: 14; rightMargin: 12 }
                            spacing: 10
                            Text {
                                anchors.verticalCenter: parent.verticalCenter
                                text: "\u{F0208}"; font.family: root.theme.fontFamily; font.pixelSize: 22
                                color: toggles.dndOn ? root.redditFg : root.redditMuted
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
                Column {
                    id: page5
                    anchors { left: parent.left; right: parent.right; top: parent.top }
                    spacing: 14
                    visible: root.currentPage === 5
                    onVisibleChanged: if (visible) engineSel.detect()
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
                    Rectangle {
                        width: parent.width; height: 64; radius: 16
                        color: root.redditCard
                        Row {
                            anchors { fill: parent; leftMargin: 14; rightMargin: 12 }
                            spacing: 8
                            Text { anchors.verticalCenter: parent.verticalCenter; text: "取色器"; font.family: root.theme.fontFamily; font.pixelSize: 14; font.bold: true; color: root.redditFg }
                            Text { anchors.verticalCenter: parent.verticalCenter; text: engineSel.current === "" ? "当前：…" : "当前：" + engineSel.current; font.family: root.theme.fontFamily; font.pixelSize: 11; color: root.redditMuted }
                            Item { width: 1; height: 1 }
                            Repeater {
                                model: ["wallust", "hellwal"]
                                Rectangle {
                                    required property string modelData
                                    anchors.verticalCenter: parent.verticalCenter
                                    width: 72; height: 32; radius: 9
                                    color: engineSel.current === modelData ? root.redditGold : "transparent"
                                    border.width: 1
                                    border.color: engineSel.current === modelData ? "transparent" : root.redditBorder
                                    Text { anchors.centerIn: parent; text: parent.modelData; font.family: root.theme.fontFamily; font.pixelSize: 12; color: engineSel.current === parent.modelData ? root.redditBg : root.redditFg }
                                    MouseArea { anchors.fill: parent; cursorShape: Qt.PointingHandCursor; onClicked: engineSel.select(parent.modelData) }
                                }
                            }
                        }
                    }
                    // 样式设置：胶囊圆角 / bar 背景 / 徽标大小 / 胶囊间距 / 栏字号
                    // 滑条 onMoved 直改属性实时预览，onReleased 调 setter 落盘
                    Rectangle {
                        width: parent.width; radius: 16
                        color: root.redditCard
                        height: styleCol.implicitHeight + 28
                        Column {
                            id: styleCol
                            anchors { fill: parent; margins: 14 }
                            spacing: 12
                            Text { text: "样式"; font.family: root.theme.fontFamily; font.pixelSize: 14; font.bold: true; color: root.redditFg }
                            Row {
                                width: parent.width; spacing: 10
                                Text { anchors.verticalCenter: parent.verticalCenter; width: 88; text: "胶囊圆角"; font.family: root.theme.fontFamily; font.pixelSize: 13; color: root.redditFg }
                                SliderBar {
                                    anchors.verticalCenter: parent.verticalCenter
                                    width: parent.width - 88 - 44 - 20
                                    showKnob: false
                                    trackHeight: 10
                                    theme: ({ fg: root.redditGold, muted: root.redditTrack })
                                    value01: UiState.pillRadius / 20
                                    onMoved: ratio => { UiState.pillRadius = Math.round(ratio * 20); }
                                    onReleased: ratio => { UiState.setPillRadius(Math.round(ratio * 20)); }
                                }
                                Text { anchors.verticalCenter: parent.verticalCenter; width: 44; horizontalAlignment: Text.AlignRight; text: UiState.pillRadius + "px"; font.family: root.theme.fontFamily; font.pixelSize: 13; color: root.redditFg }
                            }
                            Row {
                                width: parent.width; spacing: 10
                                Text { anchors.verticalCenter: parent.verticalCenter; width: 88; text: "背景透明度"; font.family: root.theme.fontFamily; font.pixelSize: 13; color: root.redditFg }
                                SliderBar {
                                    anchors.verticalCenter: parent.verticalCenter
                                    width: parent.width - 88 - 44 - 20
                                    showKnob: false
                                    trackHeight: 10
                                    theme: ({ fg: root.redditGold, muted: root.redditTrack })
                                    value01: (UiState.barBgOpacity - 0.3) / 0.7
                                    onMoved: ratio => { UiState.barBgOpacity = 0.3 + ratio * 0.7; }
                                    onReleased: ratio => { UiState.setBarBgOpacity(0.3 + ratio * 0.7); }
                                }
                                Text { anchors.verticalCenter: parent.verticalCenter; width: 44; horizontalAlignment: Text.AlignRight; text: Math.round(UiState.barBgOpacity * 100) + "%"; font.family: root.theme.fontFamily; font.pixelSize: 13; color: root.redditFg }
                            }
                            Row {
                                width: parent.width; spacing: 10
                                Text { anchors.verticalCenter: parent.verticalCenter; width: 88; text: "徽标大小"; font.family: root.theme.fontFamily; font.pixelSize: 13; color: root.redditFg }
                                SliderBar {
                                    anchors.verticalCenter: parent.verticalCenter
                                    width: parent.width - 88 - 44 - 20
                                    showKnob: false
                                    trackHeight: 10
                                    theme: ({ fg: root.redditGold, muted: root.redditTrack })
                                    value01: (UiState.launcherSize - 16) / 12
                                    onMoved: ratio => { UiState.launcherSize = Math.round(16 + ratio * 12); }
                                    onReleased: ratio => { UiState.setLauncherSize(Math.round(16 + ratio * 12)); }
                                }
                                Text { anchors.verticalCenter: parent.verticalCenter; width: 44; horizontalAlignment: Text.AlignRight; text: UiState.launcherSize + "px"; font.family: root.theme.fontFamily; font.pixelSize: 13; color: root.redditFg }
                            }
                            Row {
                                width: parent.width; spacing: 10
                                Text { anchors.verticalCenter: parent.verticalCenter; width: 88; text: "胶囊间距"; font.family: root.theme.fontFamily; font.pixelSize: 13; color: root.redditFg }
                                SliderBar {
                                    anchors.verticalCenter: parent.verticalCenter
                                    width: parent.width - 88 - 44 - 20
                                    showKnob: false
                                    trackHeight: 10
                                    theme: ({ fg: root.redditGold, muted: root.redditTrack })
                                    value01: UiState.pillGap / 12
                                    onMoved: ratio => { UiState.pillGap = Math.round(ratio * 12); }
                                    onReleased: ratio => { UiState.setPillGap(Math.round(ratio * 12)); }
                                }
                                Text { anchors.verticalCenter: parent.verticalCenter; width: 44; horizontalAlignment: Text.AlignRight; text: UiState.pillGap + "px"; font.family: root.theme.fontFamily; font.pixelSize: 13; color: root.redditFg }
                            }
                            Row {
                                width: parent.width; spacing: 10
                                Text { anchors.verticalCenter: parent.verticalCenter; width: 88; text: "栏字号"; font.family: root.theme.fontFamily; font.pixelSize: 13; color: root.redditFg }
                                SliderBar {
                                    anchors.verticalCenter: parent.verticalCenter
                                    width: parent.width - 88 - 44 - 20
                                    showKnob: false
                                    trackHeight: 10
                                    theme: ({ fg: root.redditGold, muted: root.redditTrack })
                                    value01: (UiState.barFontSize - 10) / 10
                                    onMoved: ratio => { UiState.barFontSize = Math.round(10 + ratio * 10); }
                                    onReleased: ratio => { UiState.setBarFontSize(Math.round(10 + ratio * 10)); }
                                }
                                Text { anchors.verticalCenter: parent.verticalCenter; width: 44; horizontalAlignment: Text.AlignRight; text: UiState.barFontSize + "px"; font.family: root.theme.fontFamily; font.pixelSize: 13; color: root.redditFg }
                            }
                            Row {
                                width: parent.width; spacing: 10
                                Text { anchors.verticalCenter: parent.verticalCenter; text: "bar 背景"; font.family: root.theme.fontFamily; font.pixelSize: 13; color: root.redditFg }
                                Text { anchors.verticalCenter: parent.verticalCenter; text: UiState.barBgShow ? "显示" : "隐藏"; font.family: root.theme.fontFamily; font.pixelSize: 11; color: root.redditMuted }
                                Item { width: 1; height: 1 }
                                ToggleSwitch {
                                    anchors.verticalCenter: parent.verticalCenter; isOn: UiState.barBgShow
                                    MouseArea { anchors.fill: parent; cursorShape: Qt.PointingHandCursor; onClicked: UiState.setBarBgShow(!UiState.barBgShow) }
                                }
                            }
                        }
                    }
                }
                Column {
                    id: page7
                    anchors { left: parent.left; right: parent.right; top: parent.top }
                    height: pageHost.height
                    spacing: 14
                    visible: root.currentPage === 7
                    Row {
                        width: parent.width
                        height: (parent.height - 14) / 2
                        spacing: 14
                        Rectangle {
                            width: (parent.width - 14) / 2; height: parent.height; radius: 16
                            color: root.redditCard
                            Column {
                                anchors.centerIn: parent
                                spacing: 2
                                Text { anchors.horizontalCenter: parent.horizontalCenter; text: "关机"; font.family: root.theme.fontFamily; font.pixelSize: 14; font.bold: true; color: root.redditFg }
                                Text { anchors.horizontalCenter: parent.horizontalCenter; text: "power off"; font.family: root.theme.fontFamily; font.pixelSize: 11; color: root.redditMuted }
                            }
                            MouseArea { anchors.fill: parent; cursorShape: Qt.PointingHandCursor; onClicked: Exec.sh("systemctl poweroff") }
                        }
                        Rectangle {
                            width: (parent.width - 14) / 2; height: parent.height; radius: 16
                            color: root.redditCard
                            Column {
                                anchors.centerIn: parent
                                spacing: 2
                                Text { anchors.horizontalCenter: parent.horizontalCenter; text: "重启"; font.family: root.theme.fontFamily; font.pixelSize: 14; font.bold: true; color: root.redditFg }
                                Text { anchors.horizontalCenter: parent.horizontalCenter; text: "reboot"; font.family: root.theme.fontFamily; font.pixelSize: 11; color: root.redditMuted }
                            }
                            MouseArea { anchors.fill: parent; cursorShape: Qt.PointingHandCursor; onClicked: Exec.sh("systemctl reboot") }
                        }
                    }
                    Row {
                        width: parent.width
                        height: (parent.height - 14) / 2
                        spacing: 14
                        Rectangle {
                            width: (parent.width - 14) / 2; height: parent.height; radius: 16
                            color: root.redditCard
                            Column {
                                anchors.centerIn: parent
                                spacing: 2
                                Text { anchors.horizontalCenter: parent.horizontalCenter; text: "注销"; font.family: root.theme.fontFamily; font.pixelSize: 14; font.bold: true; color: root.redditFg }
                                Text { anchors.horizontalCenter: parent.horizontalCenter; text: "log out"; font.family: root.theme.fontFamily; font.pixelSize: 11; color: root.redditMuted }
                            }
                            MouseArea { anchors.fill: parent; cursorShape: Qt.PointingHandCursor; onClicked: Exec.sh("loginctl terminate-user $USER") }
                        }
                        Rectangle {
                            width: (parent.width - 14) / 2; height: parent.height; radius: 16
                            color: root.redditCard
                            Column {
                                anchors.centerIn: parent
                                spacing: 2
                                Text { anchors.horizontalCenter: parent.horizontalCenter; text: "锁定"; font.family: root.theme.fontFamily; font.pixelSize: 14; font.bold: true; color: root.redditFg }
                                Text { anchors.horizontalCenter: parent.horizontalCenter; text: "lock"; font.family: root.theme.fontFamily; font.pixelSize: 11; color: root.redditMuted }
                            }
                            MouseArea { anchors.fill: parent; cursorShape: Qt.PointingHandCursor; onClicked: Exec.sh("loginctl lock-session") }
                        }
                    }
                }
                Flickable {
                    id: page6
                    anchors { left: parent.left; right: parent.right; top: parent.top }
                    height: pageHost.height
                    visible: root.currentPage === 6
                    onVisibleChanged: if (visible) { wallList.refresh(); dynColor.refresh(); palList.refresh(); }
                    contentWidth: width
                    contentHeight: wallCol.height
                    clip: true
                    boundsBehavior: Flickable.StopAtBounds
                    Column {
                        id: wallCol
                        width: parent.width
                        spacing: 14
                        // ① 壁纸预览卡（按原来边栏 SidebarWallpaperCard 样式：大图 + 底行名 + 四色点，纯展示）
                        Rectangle {
                            width: parent.width; height: 194; radius: 16
                            color: root.redditCard
                            clip: true
                            Image {
                                width: parent.width; height: 150
                                source: wallList.current !== "" ? "file://" + wallList.current : ""
                                fillMode: Image.PreserveAspectCrop
                                asynchronous: true
                            }
                            Row {
                                width: parent.width
                                anchors { bottom: parent.bottom; left: parent.left; right: parent.right; margins: 12 }
                                height: 32; spacing: 8
                                Text {
                                    width: parent.width - 4*22 - 4*8
                                    text: wallList.current !== "" ? wallList.current.split("/").pop() : "暂无壁纸"
                                    font.family: root.theme.fontFamily; font.pixelSize: 12; color: root.redditFg
                                    elide: Text.ElideRight
                                    verticalAlignment: Text.AlignVCenter; height: parent.height
                                }
                                Repeater {
                                    model: [root.theme.bg, root.theme.fg, root.theme.accent, root.theme.muted]
                                    Rectangle {
                                        required property color modelData
                                        width: 22; height: 22; radius: 11
                                        color: modelData
                                        border.width: 1; border.color: "#ffffff33"
                                        anchors.verticalCenter: parent.verticalCenter
                                    }
                                }
                            }
                        }
                        // ② 动态取色开关（接 palette-mode 契约，仅 KDE/GTK）
                        Rectangle {
                            width: parent.width; height: 64; radius: 16
                            color: root.redditCard
                            Row {
                                anchors { fill: parent; leftMargin: 14; rightMargin: 12 }
                                spacing: 10
                                Text {
                                    anchors.verticalCenter: parent.verticalCenter
                                    text: "\u{F00E3}"; font.family: root.theme.fontFamily; font.pixelSize: 22
                                    color: dynColor.on ? root.redditGold : root.redditMuted
                                }
                                Column {
                                    anchors.verticalCenter: parent.verticalCenter
                                    spacing: 2
                                    Text { text: "动态取色"; font.family: root.theme.fontFamily; font.pixelSize: 14; color: root.redditFg }
                                    Text { text: dynColor.on ? "开：跟壁纸取色（仅 KDE/GTK）" : "关：默认配色（仅 KDE/GTK）"; font.family: root.theme.fontFamily; font.pixelSize: 11; color: root.redditMuted }
                                }
                                Item { width: 1; height: 1 }
                                ToggleSwitch { anchors.verticalCenter: parent.verticalCenter; isOn: dynColor.on }
                            }
                            MouseArea { anchors.fill: parent; cursorShape: Qt.PointingHandCursor; onClicked: dynColor.toggle() }
                        }
                        Text {
                            visible: !dynColor.on
                            width: parent.width
                            text: "动态取色已关：KDE/GTK 用默认色板，换壁纸不再改配色；顶栏/kitty/fcitx5 不变。"
                            font.family: root.theme.fontFamily; font.pixelSize: 12; color: root.redditMuted
                            wrapMode: Text.WordWrap
                        }
                        // 四象限色卡：四张卡 2×2 带间隔，每张卡是一个象限，卡内两排色带
                        // 放该象限挑出的主色（底色 + color0-14）。无文字、不可点，纯展示。
                        Flow {
                            width: parent.width
                            spacing: 8
                            Repeater {
                                model: palList.quadPalettes
                                Rectangle {
                                    required property var modelData
                                    width: (parent.width - 8) / 2; height: 116; radius: 16
                                    color: root.redditCard
                                    border.width: palList.selectedQuad !== "" && palList.selectedQuad === modelData.quad ? 2 : 0
                                    border.color: root.redditGold
                                    Column {
                                        anchors { fill: parent; margins: 12 }
                                        spacing: 8
                                        Row {
                                            id: band1
                                            width: parent.width; spacing: 4
                                            Repeater {
                                                model: modelData.dots.slice(0, 8)
                                                Rectangle {
                                                    required property var modelData
                                                    width: (band1.width - band1.spacing * 7) / 8; height: 40; radius: 6; color: modelData
                                                }
                                            }
                                        }
                                        Row {
                                            id: band2
                                            width: parent.width; spacing: 4
                                            Repeater {
                                                model: modelData.dots.slice(8, 16)
                                                Rectangle {
                                                    required property var modelData
                                                    width: (band2.width - band2.spacing * 7) / 8; height: 40; radius: 6; color: modelData
                                                }
                                            }
                                        }
                                    }
                                    MouseArea { anchors.fill: parent; cursorShape: Qt.PointingHandCursor; onClicked: palList.applyQuad(modelData.quad) }
                                }
                            }
                        }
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
