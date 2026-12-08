//@ pragma UseQApplication
import QtQuick
import QtQuick.Shapes
import Quickshell
import Quickshell.Io
import Quickshell.Wayland
import "./bar" as BarMod
import "./dock" as DockMod
import "./components" as Comp

// 入口：双屏顶栏 + 底部居中浮动 dock
// 运行：quickshell -p <本目录>（如 ~/.config/quickshell）
// 脚本路径全部经 Exec.scriptDir（= Quickshell.configDir）拼接，不写死个人路径。
ShellRoot {
    // IPC：Mod+Shift+W 直达壁纸选择器（niri 绑定调 quickshell ipc call wallpaper openWallpaper）。
    // 本 quickshell 版本 QML 解析器不支持函数参数类型注解，IPC 带参会报 QVariant 无法跨 IPC，
    // 故用无参函数 + 内部 Process 查 `niri msg focused-output`（quickshell 由 niri 拉起，自带 NIRI_SOCKET）。
    // 查不到/不在屏列表里时回落主屏。
    IpcHandler {
        target: "wallpaper"
        function openWallpaper(): void {
            focusQuery.running = true;
        }
    }
    Process {
        id: focusQuery
        command: ["bash", "-c", "niri msg focused-output 2>/dev/null | grep -m1 -oP '\\(\\K[^)]+' | head -1"]
        stdout: StdioCollector {
            onStreamFinished: {
                var s = this.text.trim();
                var ok = false;
                for (var i = 0; i < Quickshell.screens.length; i++) {
                    if (Quickshell.screens[i].name === s) { ok = true; break; }
                }
                if (!ok) {
                    for (var j = 0; j < Quickshell.screens.length; j++) {
                        if (Quickshell.screens[j].isMainScreen) { s = Quickshell.screens[j].name; break; }
                    }
                }
                if (s === "")
                    s = Quickshell.screens[0].name;
                Comp.UiState.toggleWallpaperPicker(s);
            }
        }
    }

    // IPC：天气面板开关（niri 可绑定 quickshell ipc call weather toggleWeatherPanel）。
    // 与 wallpaper 同款无参 + 查聚焦屏模式（本版 IPC 不支持带参函数）。
    IpcHandler {
        target: "weather"
        function toggleWeatherPanel(): void {
            weatherFocusQuery.running = true;
        }
    }
    Process {
        id: weatherFocusQuery
        command: ["bash", "-c", "niri msg focused-output 2>/dev/null | grep -m1 -oP '\\(\\K[^)]+' | head -1"]
        stdout: StdioCollector {
            onStreamFinished: {
                var s = this.text.trim();
                var ok = false;
                for (var i = 0; i < Quickshell.screens.length; i++) {
                    if (Quickshell.screens[i].name === s) { ok = true; break; }
                }
                if (!ok) {
                    for (var j = 0; j < Quickshell.screens.length; j++) {
                        if (Quickshell.screens[j].isMainScreen) { s = Quickshell.screens[j].name; break; }
                    }
                }
                if (s === "")
                    s = Quickshell.screens[0].name;
                Comp.UiState.toggleWeather(s);
            }
        }
    }

    // IPC：顶栏方向查询/设置（niri 可绑定 quickshell ipc call bar toBottom 等）。
    // 本版 IPC 不支持带参函数，故方向用四个无参 setter；getter 返回当前方向串。
    IpcHandler {
        target: "bar"
        function direction(): string {
            return Comp.UiState.barDirection;
        }
        function toTop(): void { Comp.UiState.setBarDirection("top"); }
        function toBottom(): void { Comp.UiState.setBarDirection("bottom"); }
        function toLeft(): void { Comp.UiState.setBarDirection("left"); }
        function toRight(): void { Comp.UiState.setBarDirection("right"); }
    }

    // 护眼模式持久化恢复：启动时读 ~/.cache/by-mgr/gammastep-on，为 1 则恢复开启。
    // 脚本内部 sleep 5 后台执行，不卡启动关键路径；已开则不重复起。
    Process {
        command: ["bash", Comp.Exec.commonDir + "/gammastep-restore.sh"]
        running: true
    }

    // 注意：Variants delegate 是隔离作用域，外层 id 直接引用会 undefined，
    // 故每个 PanelWindow 内各自实例化 Theme。
    Variants {
        model: Quickshell.screens

        PanelWindow {
            id: barWin
            required property var modelData
            screen: modelData

            Theme { id: barTheme }

            // 全宽顶栏：窗口本身贴合显示器（margins 0），内边距放在 Bar 内部，
            // 之前 left/right 各 4 的窗口 margins 会让整条 bar 比显示器窄 8px。
            // 方向：top/bottom 贴上下边（bottom 时栏带在窗下部、抽屉与面板向
            // 屏内上方展开）；left/right 由第二段接管（贴左右边、竖条）。
            property string barDir: Comp.UiState.barDirection
            property bool barBottom: barDir === "bottom"
            // 竖条：left/right 贴左右边、栏宽 56×uiScale、抽屉条宽同、抽屉贴住栏无缝；
            // 抽屉窗口宽 62×uiScale（= 118-56，含 6px 透明余量），栏窗宽恒 56×uiScale
            property bool barVertical: barDir === "left" || barDir === "right"
            property bool barLeft: barDir === "left"
            // 栏带在窗内的位置：窗口尺寸固定后恒为 0（栏带贴窗原点），
            // 跟实际尺寸走的旧逻辑不再需要——请求值恒等于实际值。
            // （2026-12-06 抽屉独立窗口：栏窗口不再改尺寸。）
            property int barBandY: barBottom ? barWin.height - 46 : 0
            property int barBandX: barLeft ? 0 : barWin.width - Comp.UiState.barBgW
            anchors { top: barDir !== "bottom"; bottom: barDir !== "top"; left: barDir !== "right"; right: barDir !== "left" }
            margins { top: 0; left: 0; right: 0; bottom: 0 }
            exclusionMode: ExclusionMode.Auto
            exclusiveZone: barVertical ? Comp.UiState.barBgW : 46
            // 窗口尺寸固定为栏本身（竖 56×uiScale 宽、横 46 高），永不变化：
            // 抽屉已搬进独立窗口 drawerWin（见下方），开关时只动抽屉窗口里的
            // 条带，栏窗口一次尺寸都不变——合成器不再因窗口改尺寸而闪一帧。
            // 独占区仍是 46 / barBgW，最大化窗口的可用区全程不变。
            // 无 mask，靠窗口本身尺寸限定输入区；本构建 Region 的
            // Rect 子类型不可用，故不用 mask 方案。
            color: "transparent"
            property bool stowOpenHere: Comp.UiState.stowOpen && Comp.UiState.stowScreen === modelData.name
            // 拉伸轴无视 implicit 值：横向宽由左右锚定撑满，竖向高由上下锚定撑满；
            // 四方向都成立（竖向 implicitWidth=栏宽、横向 implicitHeight=46）。
            implicitWidth: Comp.UiState.barBgW
            implicitHeight: 46

            // 背景拖手势（抽屉持久开关 + 搬家）：位于全部内容之下，
            // 胶囊/工作区/音乐等内容都在其上、先拿到自己的事件，不受影响；
            // 纯点击不触发任何事。向屏内分量：左栏 dx、右栏 -dx、顶栏 dy、
            // 底栏 -dy。长按抓取：背景按下后起 400ms 计时，按住不动（位移
            // 不到 24px）计时到 → 进入"已抓住"（栏底色变亮 + 整体缩放
            // 1.03，与搬家同款提示），只有已抓住的拖动才能进搬家；
            // 未抓住的往里拉：拉过 24px 立刻持久打开抽屉，松手落在
            // 24–110px 区间内也开；未抓住的拉就算冲过 110px 也不进搬家、
            // 抽屉保持打开。一旦拖动超过 24px 就取消长按计时，不中途变
            // 搬家。已抓住的拖动拉过 110px → 进搬家模式（已开的抽屉立刻
            // 关上）；松手停靠最近边（同边不换方向）。向屏外拉过 24px →
            // 关闭（一次按压只触发一次开关）。搬家模式：栏浮起 + 目标边停靠
            // 预览，指针最近边实时更新。注意：拉过 110px 时指针已出栏窗
            // （栏窗恒 46 高/56 宽，指针拉过 110px 时早已出栏窗），靠 MouseArea 的按压抓取
            // 继续收事件，松手才放。
            MouseArea {
                id: bgMouse
                anchors.fill: parent
                z: 0
                property real pressY: 0
                property real pressX: 0
                property bool fired: false
                property bool moveStarted: false
                // 本次按压是否已长按抓住（只有已抓住的拖动才能进搬家）
                property bool grabbed: false
                // 空白处滚轮调竖条图标字号：14–24，每格 1px；竖屏才生效
                // （横屏图标走 textSize，滚了也看不见）。高分辨率滚轮单次量小，
                // 累积满 120（标准一格）才动一格；胶囊上的滚轮各有各的用，不经过这里。
                property real wheelAcc: 0
                onWheel: wheel => {
                    if (!barWin.barVertical)
                        return;
                    bgMouse.wheelAcc += wheel.angleDelta.y;
                    var steps = 0;
                    if (bgMouse.wheelAcc >= 120)
                        steps = Math.floor(bgMouse.wheelAcc / 120);
                    else if (bgMouse.wheelAcc <= -120)
                        steps = Math.ceil(bgMouse.wheelAcc / 120);
                    if (steps !== 0) {
                        bgMouse.wheelAcc -= steps * 120;
                        Comp.UiState.setIconSize(Comp.UiState.iconSize + steps);
                    }
                }
                // 本次按压向屏内拉到的分量（松手时判断用）
                property real curInward: 0
                // 本次按压至今的指针位移（长按计时到时须不到 24px）
                property real curDisp: 0
                // 长按抓取计时：按下后 400ms 到且位移不到 24px → 已抓住；
                // 一旦拖动超过 24px 就取消，不中途变搬家。
                Timer {
                    id: grabTimer
                    interval: 400
                    repeat: false
                    onTriggered: {
                        if (!bgMouse.fired && !bgMouse.moveStarted
                            && bgMouse.curDisp < 24) {
                            bgMouse.grabbed = true;
                        }
                    }
                }
                function bgPress(x: real, y: real) {
                    pressX = x; pressY = y;
                    fired = false; moveStarted = false; grabbed = false;
                    curInward = 0; curDisp = 0;
                    grabTimer.stop();
                    grabTimer.start();
                }
                function bgMove(x: real, y: real) {
                    var dy = y - pressY;
                    var dx = x - pressX;
                    // 向屏内分量：左栏 dx、右栏 -dx、顶栏 dy、底栏 -dy
                    var inward = barWin.barLeft ? dx : barWin.barVertical ? -dx : barWin.barBottom ? -dy : dy;
                    curInward = inward;
                    curDisp = Math.hypot(dx, dy);
                    // 一旦拖动超过 24px，取消长按计时（已是开抽屉的手势，
                    // 不中途变搬家；已抓住的不受影响，计时已触发过）
                    if (curDisp > 24)
                        grabTimer.stop();
                    if (moveStarted) {
                        // 搬家进行中：只更新最近边（屏坐标 = 窗坐标 + 窗原点；
                        // 顶/左原点 0，底为屏高-窗高、右为屏宽-窗宽）
                        var ox = barWin.barDir === "right" ? (modelData.width || 0) - Comp.UiState.barBgW : 0;
                        var oy = barWin.barBottom ? (modelData.height || 0) - 46 : 0;
                        var sx = x + ox;
                        var sy = y + oy;
                        var sw = modelData.width || 0;
                        var sh = modelData.height || 0;
                        var dT = sy, dB = sh - sy, dL = sx, dR = sw - sx;
                        var edge = "top", best = dT;
                        if (dB < best) { edge = "bottom"; best = dB; }
                        if (dL < best) { edge = "left"; best = dL; }
                        if (dR < best) { edge = "right"; best = dR; }
                        Comp.UiState.moveEdge = edge;
                        return;
                    }
                    if (!fired) {
                        if (inward > 24 && !barWin.stowOpenHere && !grabbed) {
                            // 未抓住的往里拉：拉过 24px 立刻持久开抽屉
                            fired = true;
                            Comp.UiState.stowScreen = modelData.name;
                            Comp.UiState.stowPersistent = true;
                            Comp.UiState.stowOpen = true;
                            Comp.UiState.cancelStowClose();
                        } else if (inward < -24 && barWin.stowOpenHere) {
                            fired = true;
                            Comp.UiState.stowOpen = false;
                            Comp.UiState.stowPersistent = false;
                            Comp.UiState.cancelStowClose();
                        }
                    }
                    if (inward > 110 && grabbed) {
                        // 已抓住的拖动才进搬家：已开的抽屉立刻关上
                        if (barWin.stowOpenHere) {
                            Comp.UiState.stowOpen = false;
                            Comp.UiState.stowPersistent = false;
                            Comp.UiState.cancelStowClose();
                        }
                        moveStarted = true;
                        Comp.UiState.moveScreen = modelData.name;
                        Comp.UiState.moveEdge = barWin.barDir;
                        Comp.UiState.moveActive = true;
                    }
                }
                function bgRelease() {
                    grabTimer.stop();
                    var wasGrabbed = grabbed;
                    grabbed = false;
                    if (moveStarted) {
                        moveStarted = false;
                        Comp.UiState.moveActive = false;
                        if (Comp.UiState.moveEdge !== barWin.barDir)
                            Comp.UiState.setBarDirection(Comp.UiState.moveEdge);
                        return;
                    }
                    // 松手在 24–110px 区间内、抽屉还没开、且未抓住：松手即开
                    // （小幅度快拉仍能开抽屉；已抓住的短拖是取消的搬家，不开抽屉）
                    if (!fired && !wasGrabbed && curInward > 24 && curInward <= 110 && !barWin.stowOpenHere) {
                        fired = true;
                        Comp.UiState.stowScreen = modelData.name;
                        Comp.UiState.stowPersistent = true;
                        Comp.UiState.stowOpen = true;
                        Comp.UiState.cancelStowClose();
                    }
                }
                onPressed: bgPress(mouse.x, mouse.y)
                onPositionChanged: bgMove(mouse.x, mouse.y)
                onReleased: bgRelease()
            }

            // 栏底色（原窗口 color 的角色）：只盖栏带 46，z=3 在抽屉与阴影之上，
            // 抽屉滑动过程中栏区内的部分始终被它盖住（堆叠压盖关系）。
            // bottom 时栏带在窗下部（y=barBandY），其余与 top 同构。
            // 圆角：栏底色四角全 0（直角），横向与竖栏一致。
            // （2026-12-06 决定：顶栏下 18、底栏上 18 的自由边圆角一并去掉。）
            Shape {
                id: barBgShape
                x: barWin.barVertical ? barWin.barBandX : 0
                y: barWin.barVertical ? 0 : barWin.barBandY
                width: barWin.barVertical ? Comp.UiState.barBgW : parent.width
                height: barWin.barVertical ? parent.height : 46
                z: 3
                // 样式设置：bar 背景开关（关 = 悬浮透明条）与透明度
                visible: Comp.UiState.barBgShow
                opacity: Comp.UiState.barBgOpacity
                // 四角全 0（直角）
                property real rTL: 0
                property real rTR: 0
                property real rBR: 0
                property real rBL: 0
                ShapePath {
                    strokeWidth: 0
                    // 搬家浮起提示：本屏搬家或已长按抓住时底色微亮（与 scale 1.03 同款触发）
                    fillColor: ((Comp.UiState.moveActive && Comp.UiState.moveScreen === modelData.name) || bgMouse.grabbed) ? Qt.lighter(barTheme.bg, 1.08) : barTheme.bg
                    startX: barBgShape.rTL; startY: 0
                    PathLine { x: barBgShape.width - barBgShape.rTR; y: 0 }
                    PathArc { x: barBgShape.width; y: barBgShape.rTR; radiusX: barBgShape.rTR; radiusY: barBgShape.rTR; direction: PathArc.Clockwise }
                    PathLine { x: barBgShape.width; y: barBgShape.height - barBgShape.rBR }
                    PathArc { x: barBgShape.width - barBgShape.rBR; y: barBgShape.height; radiusX: barBgShape.rBR; radiusY: barBgShape.rBR; direction: PathArc.Clockwise }
                    PathLine { x: barBgShape.rBL; y: barBgShape.height }
                    PathArc { x: 0; y: barBgShape.height - barBgShape.rBL; radiusX: barBgShape.rBL; radiusY: barBgShape.rBL; direction: PathArc.Clockwise }
                    PathLine { x: 0; y: barBgShape.rTL }
                    PathArc { x: barBgShape.rTL; y: 0; radiusX: barBgShape.rTL; radiusY: barBgShape.rTL; direction: PathArc.Clockwise }
                }
            }

            BarMod.Bar {
                id: barInst
                x: barWin.barVertical ? barWin.barBandX : 4
                y: barWin.barVertical ? 0 : barWin.barBandY + 7
                width: barWin.barVertical ? Comp.UiState.barBgW : parent.width - 8
                height: barWin.barVertical ? parent.height : 32
                // 搬家浮起提示：本屏搬家或已长按抓住时栏整体轻微缩放浮起（供用户评判手感）
                scale: ((Comp.UiState.moveActive && Comp.UiState.moveScreen === modelData.name) || bgMouse.grabbed) ? 1.03 : 1
                Behavior on scale { NumberAnimation { duration: 150 } }
                z: 4
                theme: barTheme
                hostWindow: barWin
                screenName: modelData.name
            }

        }
    }

    // 收纳抽屉独立窗口（2026-12-06 闪烁修法）：栏窗口尺寸固定为栏本身、
    // 永不变化，抽屉是另一个 PanelWindow；开关时只动抽屉窗口里的条带，
    // 合成器不再因窗口改尺寸而闪一帧。跨 Variants 看不到 barInst，
    // 数据走 UiState.barByScreen（Bar 启动时按屏登记自己）。
    // 关着时 visible: false 不映射、不占输入区；条带关位滑出自己窗口边缘，
    // 不是藏在栏后——以后背景关掉也不会透出来。
    Variants {
        model: Quickshell.screens
        PanelWindow {
            id: drawerWin
            required property var modelData
            screen: modelData

            Theme { id: drawerTheme }

            property string barDir: Comp.UiState.barDirection
            property bool barBottom: barDir === "bottom"
            property bool barVertical: barDir === "left" || barDir === "right"
            property bool barLeft: barDir === "left"
            property bool stowOpenHere: Comp.UiState.stowOpen && Comp.UiState.stowScreen === modelData.name
            property bool drawerVisible: false
            property var barRef: Comp.UiState.barByScreen[modelData.name]
            // 暗色判定：跟控制中心同款算法（theme.bg 亮度 <0.5 为夜），
            // 只用来开关交界处的白色柔光。
            property bool isNight: {
                var c = drawerTheme.bg;
                if (!c) return true;
                return (0.299 * c.r + 0.587 * c.g + 0.114 * c.b) < 0.5;
            }

            anchors { top: barDir !== "bottom"; bottom: barDir !== "top"; left: barDir !== "right"; right: barDir !== "left" }
            margins { top: barDir === "top" ? 46 : 0; bottom: barDir === "bottom" ? 46 : 0; left: barDir === "left" ? Comp.UiState.barBgW : 0; right: barDir === "right" ? Comp.UiState.barBgW : 0 }
            implicitWidth: Comp.UiState.barWinWOpen - Comp.UiState.barBgW
            implicitHeight: 42
            color: "transparent"
            exclusionMode: ExclusionMode.Ignore
            exclusiveZone: -1
            visible: drawerWin.drawerVisible

            onStowOpenHereChanged: {
                if (stowOpenHere) drawerVisible = true;
                else hideTimer.restart();
            }
            Component.onCompleted: { if (stowOpenHere) drawerVisible = true; }
            Timer {
                id: hideTimer
                interval: 280
                onTriggered: { if (!drawerWin.stowOpenHere) drawerWin.drawerVisible = false; }
            }

            // 抽屉背景拖手势（只关不进）：独立窗口后条带空白处不再有栏窗
            // bgMouse 覆盖，旧版按条带空白处向屏外拖 >24px 关抽屉的手势断了
            // （2026-12-06 回归）。这里补一个只关的 MouseArea：按下记点，
            // 向屏外拉过 24px 立刻关（与栏窗 bgMouse 的关分支同款判定），
            // 一次按压只触发一次；不开手势（窗关着时不映射、收不到事件）、
            // 不搬家。胶囊上的按压由各胶囊自己的 MouseArea 先拿，不受影响。
            MouseArea {
                id: stowBgMouse
                anchors.fill: parent
                z: 0
                property real pressX: 0
                property real pressY: 0
                property bool fired: false
                function stowPress(x: real, y: real) {
                    pressX = x; pressY = y;
                    fired = false;
                }
                function stowMove(x: real, y: real) {
                    if (fired)
                        return;
                    var dy = y - pressY;
                    var dx = x - pressX;
                    var inward = drawerWin.barLeft ? dx : drawerWin.barVertical ? -dx : drawerWin.barBottom ? -dy : dy;
                    if (inward < -24 && drawerWin.stowOpenHere) {
                        fired = true;
                        Comp.UiState.stowOpen = false;
                        Comp.UiState.stowPersistent = false;
                        Comp.UiState.cancelStowClose();
                    }
                }
                onPressed: stowPress(mouse.x, mouse.y)
                onPositionChanged: stowMove(mouse.x, mouse.y)
            }

            // 抽屉窗口内的阴影：固定在条带朝栏的那边、高（宽）20，黑色三档
            // 0.28→0.08→0 向条带方向淡到全透明；只在抽屉可见期间显示。
            // z=2 在条带之上，阴影落在条带贴栏的那边。
            // bottom 时阴影在条带上方（y=22）、渐变方向上下颠倒。
            Rectangle {
                x: drawerWin.barVertical ? (drawerWin.barLeft ? 0 : drawerWin.width - 12 * Comp.UiState.uiScale) : 0
                y: drawerWin.barVertical ? 0 : (drawerWin.barBottom ? 22 : 0)
                width: drawerWin.barVertical ? 12 * Comp.UiState.uiScale : parent.width
                height: drawerWin.barVertical ? parent.height : 20
                z: 2
                visible: drawerWin.drawerVisible
                // 收回时阴影跟滑动一起淡出：之前它在条带滑回（180ms）后还悬在空处
                // 100ms，到 hideTimer（280ms）才随 drawerVisible 一下消失，四侧都有
                // 个“啪”的跳变；现随 stowOpenHere 在 180ms 内淡到 0，280ms 藏起时已透明。
                // 打开时同理随条带 250ms 淡入。
                opacity: drawerWin.stowOpenHere ? 1 : 0
                Behavior on opacity {
                    NumberAnimation {
                        duration: drawerWin.stowOpenHere ? 250 : 180
                        easing.type: drawerWin.stowOpenHere ? Easing.OutCubic : Easing.InCubic
                    }
                }
                gradient: Gradient {
                    orientation: drawerWin.barVertical ? Gradient.Horizontal : Gradient.Vertical
                    GradientStop { position: 0.0; color: drawerWin.barVertical ? (drawerWin.barLeft ? Qt.rgba(0, 0, 0, 0.28) : Qt.rgba(0, 0, 0, 0)) : (drawerWin.barBottom ? Qt.rgba(0, 0, 0, 0) : Qt.rgba(0, 0, 0, 0.28)) }
                    GradientStop { position: 0.5; color: Qt.rgba(0, 0, 0, 0.08) }
                    GradientStop { position: 1.0; color: drawerWin.barVertical ? (drawerWin.barLeft ? Qt.rgba(0, 0, 0, 0) : Qt.rgba(0, 0, 0, 0.28)) : (drawerWin.barBottom ? Qt.rgba(0, 0, 0, 0.28) : Qt.rgba(0, 0, 0, 0)) }
                }
            }

            // 抽屉与栏交界处的暗色白色柔光：与黑色阴影同几何（贴栏边 20px 带），
            // 白色渐变从贴栏边向条带方向淡到全透明；只在暗色下显示——
            // 暗色下黑阴影基本看不见，栏与抽屉条带又是同一个底色，
            // 交界处只剩一条 1px 分割线、两块看起来连成一片。
            // 白光峰值 0.18：控制中心那三圈内收柔光（0.10）实测看不出来，
            // 这里贴在交界处、要亮一档才分得出两层；浅色不动。
            Rectangle {
                x: drawerWin.barVertical ? (drawerWin.barLeft ? 0 : drawerWin.width - 12 * Comp.UiState.uiScale) : 0
                y: drawerWin.barVertical ? 0 : (drawerWin.barBottom ? 22 : 0)
                width: drawerWin.barVertical ? 12 * Comp.UiState.uiScale : parent.width
                height: drawerWin.barVertical ? parent.height : 20
                z: 2
                visible: drawerWin.drawerVisible
                // 跟黑色阴影同款淡入淡出：开关时随条带 250/180ms 走，
                // 昼夜切换时也跟着淡（opacity 里含 isNight）。
                opacity: (drawerWin.stowOpenHere && drawerWin.isNight) ? 1 : 0
                Behavior on opacity {
                    NumberAnimation {
                        duration: drawerWin.stowOpenHere ? 250 : 180
                        easing.type: drawerWin.stowOpenHere ? Easing.OutCubic : Easing.InCubic
                    }
                }
                gradient: Gradient {
                    orientation: drawerWin.barVertical ? Gradient.Horizontal : Gradient.Vertical
                    GradientStop { position: 0.0; color: drawerWin.barVertical ? (drawerWin.barLeft ? Qt.rgba(1, 1, 1, 0.18) : Qt.rgba(1, 1, 1, 0)) : (drawerWin.barBottom ? Qt.rgba(1, 1, 1, 0) : Qt.rgba(1, 1, 1, 0.18)) }
                    GradientStop { position: 0.5; color: Qt.rgba(1, 1, 1, 0.05) }
                    GradientStop { position: 1.0; color: drawerWin.barVertical ? (drawerWin.barLeft ? Qt.rgba(1, 1, 1, 0) : Qt.rgba(1, 1, 1, 0.18)) : (drawerWin.barBottom ? Qt.rgba(1, 1, 1, 0.18) : Qt.rgba(1, 1, 1, 0)) }
                }
            }

            // 收纳抽屉（独立窗口）：条带在 drawerWin 内滑动。打开时贴住栏
            // （顶栏 y=0、底栏 y=0、左栏 x=0、右栏 x=6），关闭时滑出自己
            // 窗口边缘（顶栏 y=-42、底栏 y=52、左栏 x=-56、右栏 x=62），
            // 不是藏在栏后——以后背景关掉也不会透出来。y/x 动画在动画启动时
            // 按 stowOpenHere 取时长与曲线（打开 250ms OutCubic、关闭 180ms
            // InCubic，退出更快原路收回）。开关只认背景纵拖手势（见栏窗手势层），
            // 点背景不再关闭。左收纳槽（ToolsGroup 的 delegate/模型）与右收纳槽
            // （Bar 的）同排陈列，其后是整块收纳的 holder（启动器/工作区/音乐簇/
            // 托盘，固定顺序，Bar 的 blockOrder）。
            Item {
                id: stowStrip
                // 抽屉条带在自己窗口内滑动：打开位贴住栏（左栏 0、右栏 6、
                // 横向 0），关位滑出自己窗口边缘（左栏 -56、右栏 62、顶栏 -42、
                // 底栏 52）。窗口本身只在 drawerVisible 时映射，关着时不占输入区；
                // 条带关位出窗后由窗口裁掉，窗口外无残留。
                x: drawerWin.barVertical ? (drawerWin.stowOpenHere ? (drawerWin.barLeft ? 0 : Comp.UiState.barWinWOpen - 2 * Comp.UiState.barBgW) : (drawerWin.barLeft ? -Comp.UiState.barBgW : Comp.UiState.barWinWOpen - Comp.UiState.barBgW)) : 0
                y: drawerWin.barVertical ? 0 : (drawerWin.stowOpenHere ? 0 : (drawerWin.barBottom ? 52 : -42))
                Behavior on x {
                    NumberAnimation {
                        duration: drawerWin.stowOpenHere ? 250 : 180
                        easing.type: drawerWin.stowOpenHere ? Easing.OutCubic : Easing.InCubic
                    }
                }
                Behavior on y {
                    NumberAnimation {
                        duration: drawerWin.stowOpenHere ? 250 : 180
                        easing.type: drawerWin.stowOpenHere ? Easing.OutCubic : Easing.InCubic
                    }
                }
                width: drawerWin.barVertical ? Comp.UiState.barBgW : parent.width
                height: drawerWin.barVertical ? parent.height : 42
                clip: true
                visible: drawerWin.drawerVisible
                z: 1

                // 抽屉条带圆角与顶栏统一：贴栏边 0（直角）、自由边 18，四方向都跟栏走；
                // 横向 Shape、竖条 Shape，交界处 1px 分割线（横向全宽、竖向在贴栏边）
                Shape {
                    id: stowShapeV
                    anchors.fill: parent
                    visible: drawerWin.barVertical
                    // 贴栏边 0、自由边 18：左栏贴左边、右栏贴右边
                    property real rTL: drawerWin.barLeft ? 0 : 18
                    property real rTR: drawerWin.barLeft ? 18 : 0
                    property real rBR: drawerWin.barLeft ? 18 : 0
                    property real rBL: drawerWin.barLeft ? 0 : 18
                    ShapePath {
                        strokeWidth: 0
                        fillColor: drawerTheme.bg
                        startX: stowShapeV.rTL; startY: 0
                        PathLine { x: stowShapeV.width - stowShapeV.rTR; y: 0 }
                        PathArc { x: stowShapeV.width; y: stowShapeV.rTR; radiusX: stowShapeV.rTR; radiusY: stowShapeV.rTR; direction: PathArc.Clockwise }
                        PathLine { x: stowShapeV.width; y: stowShapeV.height - stowShapeV.rBR }
                        PathArc { x: stowShapeV.width - stowShapeV.rBR; y: stowShapeV.height; radiusX: stowShapeV.rBR; radiusY: stowShapeV.rBR; direction: PathArc.Clockwise }
                        PathLine { x: stowShapeV.rBL; y: stowShapeV.height }
                        PathArc { x: 0; y: stowShapeV.height - stowShapeV.rBL; radiusX: stowShapeV.rBL; radiusY: stowShapeV.rBL; direction: PathArc.Clockwise }
                        PathLine { x: 0; y: stowShapeV.rTL }
                        PathArc { x: stowShapeV.rTL; y: 0; radiusX: stowShapeV.rTL; radiusY: stowShapeV.rTL; direction: PathArc.Clockwise }
                    }
                }
                Shape {
                    id: stowShape
                    anchors.fill: parent
                    visible: !drawerWin.barVertical
                    // 贴栏边 0、自由边 18：顶栏贴上边、底栏贴下边
                    property real rTL: drawerWin.barBottom ? 18 : 0
                    property real rTR: drawerWin.barBottom ? 18 : 0
                    property real rBR: drawerWin.barBottom ? 0 : 18
                    property real rBL: drawerWin.barBottom ? 0 : 18
                    ShapePath {
                        strokeWidth: 0
                        fillColor: drawerTheme.bg
                        startX: stowShape.rTL; startY: 0
                        PathLine { x: stowShape.width - stowShape.rTR; y: 0 }
                        PathArc { x: stowShape.width; y: stowShape.rTR; radiusX: stowShape.rTR; radiusY: stowShape.rTR; direction: PathArc.Clockwise }
                        PathLine { x: stowShape.width; y: stowShape.height - stowShape.rBR }
                        PathArc { x: stowShape.width - stowShape.rBR; y: stowShape.height; radiusX: stowShape.rBR; radiusY: stowShape.rBR; direction: PathArc.Clockwise }
                        PathLine { x: stowShape.rBL; y: stowShape.height }
                        PathArc { x: 0; y: stowShape.height - stowShape.rBL; radiusX: stowShape.rBL; radiusY: stowShape.rBL; direction: PathArc.Clockwise }
                        PathLine { x: 0; y: stowShape.rTL }
                        PathArc { x: stowShape.rTL; y: 0; radiusX: stowShape.rTL; radiusY: stowShape.rTL; direction: PathArc.Clockwise }
                    }
                }
                // bar 与抽屉之间的分割细线：只在横向显示，位于与栏交界的那边
                // 顶栏时在顶边、底栏时在底边；贴栏边是直角、线走全宽
                Rectangle {
                    x: 0
                    width: parent.width
                    height: 1
                    y: drawerWin.barBottom ? parent.height - 1 : 0
                    color: Qt.alpha(drawerTheme.fg, 0.3)
                    visible: !drawerWin.barVertical
                }
                // 竖向分割细线：只在竖条显示，位于与栏交界的那边
                // 左栏时在左边、右栏时在右边，全高
                Rectangle {
                    x: drawerWin.barLeft ? 0 : parent.width - 1
                    width: 1
                    height: parent.height
                    color: Qt.alpha(drawerTheme.fg, 0.3)
                    visible: drawerWin.barVertical
                }
                Row {
                    id: stowRow
                    // 整排水平居中：排宽小于条宽时居中；排宽超出条宽时
                    // 回落 x:4 左对齐，避免两边同时裁切。implicitWidth
                    // 随槽宽动画连续变化，居中位置跟着平滑走。
                    x: stowRow.implicitWidth < stowStrip.width ? (stowStrip.width - stowRow.implicitWidth) / 2 : 4
                    y: 4
                    spacing: 2
                    height: 32
                    visible: !drawerWin.barVertical
                    Repeater {
                        model: (!drawerWin.barVertical && barRef && barRef.toolsGroupRef && barRef.toolsGroupRef.zoneReady) ? barRef.toolsGroupRef.stowLayout : []
                        delegate: barRef && barRef.toolsGroupRef ? barRef.toolsGroupRef.stowDelegateRef : null
                    }
                    Repeater {
                        model: !drawerWin.barVertical && barRef && barRef.zoneReady ? barRef.stowLayout : []
                        delegate: barRef ? barRef.stowDelegateRef : null
                    }
                    Repeater {
                        model: drawerWin.barVertical ? [] : (barRef ? barRef.blockOrder : [])
                        delegate: barRef ? barRef.blockHolderDelegateRef : null
                    }
                }
                // 竖条抽屉上下分区：与栏本体对偶——左区收纳（工具组）+ 左侧整块
                // （启动器/工作区/音乐）贴顶，右区收纳 + 托盘整块贴底，中间弹性空隙；
                // 横向 Row 不动
                Item {
                    id: stowCol
                    anchors.fill: parent
                    visible: drawerWin.barVertical
                    Column {
                        anchors { top: parent.top; horizontalCenter: parent.horizontalCenter }
                        spacing: 2
                        Repeater {
                            model: (drawerWin.barVertical && barRef && barRef.toolsGroupRef && barRef.toolsGroupRef.zoneReady) ? barRef.toolsGroupRef.stowLayout : []
                            delegate: barRef && barRef.toolsGroupRef ? barRef.toolsGroupRef.stowDelegateRef : null
                        }
                        Repeater {
                            model: drawerWin.barVertical && barRef ? barRef.blockOrder.slice(0, 3) : []
                            delegate: barRef ? barRef.blockHolderDelegateRef : null
                        }
                    }
                    Column {
                        anchors { bottom: parent.bottom; bottomMargin: 10; horizontalCenter: parent.horizontalCenter }
                        spacing: 2
                        Repeater {
                            model: drawerWin.barVertical && barRef && barRef.zoneReady ? barRef.stowLayout : []
                            delegate: barRef ? barRef.stowDelegateRef : null
                        }
                        Repeater {
                            model: drawerWin.barVertical && barRef ? barRef.blockOrder.slice(3) : []
                            delegate: barRef ? barRef.blockHolderDelegateRef : null
                        }
                    }
                }
            }
        }
    }

    // 胶囊拖拽幽灵覆盖窗（Overlay 层全宽透明窗）：只在本屏拖拽进行时可见，
    // 幽灵画在栏窗口之上，不被栏的裁剪/布局约束。mask 空 Region = 输入全穿透，
    // 拖拽事件仍由栏内 pill 的 MouseArea 独占。坐标与栏窗口同原点
    // （同屏、同顶边、同左锚定、margins 0）；高度 160 容许指针拖出栏下沿。
    // bottom 时窗底锚定、窗高仍 160：栏窗恒 46 高（抽屉已独立成窗，
    // 栏窗尺寸不再变），纵坐标换算固定 +（160-winHHere）。
    Variants {
        model: Quickshell.screens
        PanelWindow {
            id: ghostWin
            required property var modelData
            screen: modelData
            visible: Comp.UiState.dragActive && Comp.UiState.dragScreen === modelData.name

            property bool isBottom: Comp.UiState.barDirection === "bottom"
            property bool isVertical: Comp.UiState.barDirection === "left" || Comp.UiState.barDirection === "right"
            property bool isRight: Comp.UiState.barDirection === "right"
            property int winHHere: 46
            property int winWHere: ghostWin.isVertical ? Comp.UiState.barBgW : 46
            anchors { top: Comp.UiState.barDirection !== "bottom"; bottom: Comp.UiState.barDirection !== "top"; left: Comp.UiState.barDirection !== "right"; right: Comp.UiState.barDirection !== "left" }
            margins { top: 0; left: 0; right: 0; bottom: 0 }
            implicitWidth: 160
            implicitHeight: 160
            color: "transparent"
            exclusionMode: ExclusionMode.Ignore
            exclusiveZone: -1
            WlrLayershell.layer: WlrLayer.Overlay
            WlrLayershell.keyboardFocus: WlrKeyboardFocus.None
            mask: Region { }

            Rectangle {
                width: Comp.UiState.dragW
                height: Comp.UiState.dragH
                radius: 10
                opacity: 0.92
                color: Comp.UiState.dragBg
                x: (ghostWin.isRight ? Comp.UiState.dragX + (160 - ghostWin.winWHere) : Comp.UiState.dragX) - width / 2
                y: (ghostWin.isBottom ? Comp.UiState.dragY + (160 - ghostWin.winHHere) : Comp.UiState.dragY) - height / 2
                Text {
                    anchors.centerIn: parent
                    text: Comp.UiState.dragText
                    color: Comp.UiState.dragFg
                    font.family: "JetBrainsMono Nerd Font"
                    font.pixelSize: 14
                }
            }
        }
    }

    // 搬家停靠预览（Overlay 全屏透明窗）：只在搬家进行中显示于被拖屏，
    // 四边各一矩形（顶/底全宽 46 高、左/右全高 56 宽），仅指针最近边
    // 半透明显示；mask 空 Region = 输入全穿透，不干扰栏内手势抓取。
    // 停靠与方向切换走同一 UiState.barDirection（松手时 setBarDirection）。
    Variants {
        model: Quickshell.screens
        PanelWindow {
            required property var modelData
            screen: modelData
            visible: Comp.UiState.moveActive && modelData.name === Comp.UiState.moveScreen

            Theme { id: moveTheme }

            anchors { top: true; left: true; right: true; bottom: true }
            margins { top: 0; left: 0; right: 0; bottom: 0 }
            color: "transparent"
            exclusionMode: ExclusionMode.Ignore
            WlrLayershell.layer: WlrLayer.Overlay
            WlrLayershell.keyboardFocus: WlrKeyboardFocus.None
            mask: Region { }

            Rectangle {
                anchors { top: parent.top; left: parent.left; right: parent.right }
                height: 46
                visible: Comp.UiState.moveEdge === "top"
                color: Qt.alpha(moveTheme.accent, 0.18)
                border.color: moveTheme.accent
                border.width: 2
            }
            Rectangle {
                anchors { bottom: parent.bottom; left: parent.left; right: parent.right }
                height: 46
                visible: Comp.UiState.moveEdge === "bottom"
                color: Qt.alpha(moveTheme.accent, 0.18)
                border.color: moveTheme.accent
                border.width: 2
            }
            Rectangle {
                anchors { top: parent.top; bottom: parent.bottom; left: parent.left }
                width: Comp.UiState.barBgW
                visible: Comp.UiState.moveEdge === "left"
                color: Qt.alpha(moveTheme.accent, 0.18)
                border.color: moveTheme.accent
                border.width: 2
            }
            Rectangle {
                anchors { top: parent.top; bottom: parent.bottom; right: parent.right }
                width: Comp.UiState.barBgW
                visible: Comp.UiState.moveEdge === "right"
                color: Qt.alpha(moveTheme.accent, 0.18)
                border.color: moveTheme.accent
                border.width: 2
            }
        }
    }

    // 通知 toast 栈（右上，主屏）：右缘对齐，不依赖铃铛锚点；
    // server 过期自动收，点击手动 dismiss
    Variants {
        model: Quickshell.screens
        PanelWindow {
            required property var modelData
            screen: modelData
            visible: modelData.isMainScreen !== false && Comp.Notifs.server.trackedNotifications.values.length > 0

            Theme { id: toastTheme }

            anchors { top: Comp.UiState.barDirection !== "bottom"; bottom: Comp.UiState.barDirection === "bottom"; right: true }
            margins { top: Comp.UiState.barDirection === "bottom" ? 0 : 52; bottom: Comp.UiState.barDirection === "bottom" ? 52 : 0; right: 12 }
            implicitWidth: 380
            implicitHeight: toastStack.implicitHeight
            color: "transparent"
            exclusionMode: ExclusionMode.Ignore
            WlrLayershell.layer: WlrLayer.Overlay
            WlrLayershell.keyboardFocus: WlrKeyboardFocus.None

            Comp.Toasts {
                id: toastStack
                anchors.top: parent.top
                anchors.right: parent.right
                width: 380
                theme: toastTheme
            }
        }
    }

    // 通知中心 overlay
    Variants {
        model: Quickshell.screens
        PanelWindow {
            required property var modelData
            screen: modelData
            visible: Comp.UiState.notifOpen && modelData.name === Comp.UiState.notifScreen

            Theme { id: notifTheme }

            anchors { top: Comp.UiState.barDirection !== "bottom"; bottom: Comp.UiState.barDirection === "bottom"; left: true }
            margins { top: Comp.UiState.barDirection === "bottom" ? 0 : 52; bottom: Comp.UiState.barDirection === "bottom" ? 52 : 0; left: Math.max(0, (Comp.UiState.notifSnap[modelData.name] || 0) - 210) }
            implicitWidth: 420
            implicitHeight: 480
            color: "transparent"
            exclusionMode: ExclusionMode.Ignore
            WlrLayershell.layer: WlrLayer.Overlay
            WlrLayershell.keyboardFocus: WlrKeyboardFocus.None

            Comp.NotifCenter {
                anchors.fill: parent
                theme: notifTheme
                onRequestClose: Comp.UiState.notifOpen = false
            }
        }
    }

    // 控制中心 overlay（Reddit 风格，notch 式悬挂）：点时钟打开。
    // 仿 diegomalagrida TopShell：窗口常驻（内容自己淡入淡出，退出也有动画），
    // 面板贴栏边、沿栏长轴居中（横向水平居中、竖栏垂直居中），不再居中浮在屏幕中央。
    // 880×606，贴栏边离栏 46px（横向）/ 62px（竖栏，栏宽 56 + 缝 6）。
    // 窗口改全屏（照抄天气窗，留出栏那条边）+ 背景点外关闭；
    // 卡片 880×606 包一层内层 Item，几何与改前窗口逐字一致；✕ 已删。
    Variants {
        model: Quickshell.screens
        PanelWindow {
            required property var modelData
            screen: modelData
            visible: ccPanel.active || ccPanel.shown

            Theme { id: ccTheme }

            // 方向：top/bottom 贴上下边、水平居中；left/right 贴左右边、垂直居中。
            property string barDir: Comp.UiState.barDirection
            property bool barVertical: barDir === "left" || barDir === "right"
            property real winW: Math.min(880, (modelData.width || 880) * 0.92)
            anchors { top: true; left: true; right: true; bottom: true }
            margins { top: barDir === "bottom" ? 0 : (barVertical ? 0 : 46); left: barDir === "left" ? Comp.UiState.barBgW + Comp.UiState.barGapW : 0; right: barDir === "right" ? Comp.UiState.barBgW + Comp.UiState.barGapW : 0; bottom: barDir === "bottom" ? 46 : 0 }
            color: "transparent"
            exclusionMode: ExclusionMode.Ignore
            WlrLayershell.layer: WlrLayer.Overlay
            WlrLayershell.keyboardFocus: ccPanel.needsKeyboard ? WlrKeyboardFocus.OnDemand : WlrKeyboardFocus.None

            // 背景：点面板外关闭（声明在卡片之前，卡片在上）
            MouseArea {
                anchors.fill: parent
                onClicked: Comp.UiState.ccOpen = false
            }

            // 卡片：几何与改前窗口一致（贴栏边 46/62、长轴居中）。
            // 注：普通 Item 的 anchors 只能接锚线、不能接 bool（PanelWindow 才能），故用 x/y 直算。
            Item {
                id: ccCard
                width: winW
                height: 606
                x: barVertical ? (barDir === "right" ? parent.width - winW : 0) : (parent.width - winW) / 2
                y: barVertical ? (parent.height - 606) / 2 : (barDir === "bottom" ? parent.height - 606 : 0)

                // 挡住卡片空白处的点击下落（否则点卡片空白处也会关面板）
                MouseArea { anchors.fill: parent }

                Comp.RedditControlCenter {
                    id: ccPanel
                    anchors.fill: parent
                    theme: ccTheme
                    screenName: modelData.name
                    barDir: Comp.UiState.barDirection
                    active: Comp.UiState.ccOpen && modelData.name === Comp.UiState.ccScreen
                    onRequestClose: Comp.UiState.ccOpen = false
                }
            }
            // 胶囊点进控制中心指定页（UiState.openCCPage 经 ccTargetPage 发请求）：
            // 只响应本屏的请求（双屏各有一个实例），切完页把请求清回 -1，
            // 这样下次点同一页也能重新触发（用户在页内切走后点胶囊能切回来）。
            Connections {
                target: Comp.UiState
                function onCcTargetPageChanged() {
                    if (Comp.UiState.ccTargetPage >= 0 && modelData.name === Comp.UiState.ccScreen) {
                        ccPanel.currentPage = Comp.UiState.ccTargetPage;
                        Comp.UiState.ccTargetPage = -1;
                    }
                }
            }
        }
    }

    // 天气面板 overlay（全屏窗承载：背景点外关闭 + Esc，与边栏同款；
    // 卡片锚在天气胶囊下方，动画在 PopupReveal，内容在 WeatherPanel）。
    // 定位的唯一方向参数是 popupDir（当前 bar 在顶部 → "down"）：
    // 夹取只沿 bar 长轴推导，生长原点始终跟胶囊投影、与面板位置解耦。
    Variants {
        model: Quickshell.screens
        PanelWindow {
            required property var modelData
            screen: modelData
            // visible = 打开中 || 还在播退出动画（PopupReveal.presented），退出播完才真隐藏
            visible: (Comp.UiState.weatherOpen || weatherReveal.presented) && modelData.name === Comp.UiState.weatherScreen

            Theme { id: weatherTheme }

            property string popupDir: Comp.UiState.panelDir
            // 锚点与几何走 UiState 登记（直接下标读 anchorMap，见 UiState 注释）
            property real anchorX: ((Comp.UiState.anchorMap[Comp.UiState.popupGeom.weather.anchor] || {})[modelData.name] || 0)
            property real anchorY: ((Comp.UiState.anchorMapY[Comp.UiState.popupGeom.weather.anchor] || {})[modelData.name] || 0)
            property real panelW: Comp.UiState.popupGeom.weather.w
            // 夹取：优先居中对齐胶囊，出界往回平移到离所在屏边缘 8px
            property real panelX: Math.max(8, Math.min(anchorX - panelW / 2, (modelData.width || 99999) - panelW - 8))
            // 竖条：沿长轴（y）夹取，面板贴栏向屏内水平展开（窗原点已在栏+缝外）
            property real panelY: Math.max(8, Math.min(anchorY - weatherReveal.height / 2, (modelData.height || 99999) - weatherReveal.height - 8))
            property bool openHere: Comp.UiState.weatherOpen && modelData.name === Comp.UiState.weatherScreen
            onOpenHereChanged: { if (openHere) weatherPanel.reload(); }

            anchors { top: true; left: true; right: true; bottom: true }
            // top 时窗顶留 46（不遮顶栏）；bottom 时窗底留 46（不遮底栏），
            // 面板贴栏向屏内展开（top 在栏下 6px、bottom 在栏上 6px）
            margins { top: Comp.UiState.barDirection === "bottom" ? 0 : (Comp.UiState.barDirection === "left" || Comp.UiState.barDirection === "right" ? 0 : 46); left: Comp.UiState.barDirection === "left" ? Comp.UiState.barBgW + Comp.UiState.barGapW : 0; right: Comp.UiState.barDirection === "right" ? Comp.UiState.barBgW + Comp.UiState.barGapW : 0; bottom: Comp.UiState.barDirection === "bottom" ? 46 : 0 }
            color: "transparent"
            exclusionMode: ExclusionMode.Ignore
            WlrLayershell.layer: WlrLayer.Overlay
            // 独占键盘以接 Esc（边栏同款），关面板即归还
            WlrLayershell.keyboardFocus: WlrKeyboardFocus.Exclusive

            // 背景：点面板外关闭（声明在卡片之前，卡片在上）
            MouseArea {
                anchors.fill: parent
                onClicked: Comp.UiState.weatherOpen = false
            }

            Item {
                id: weatherWrap
                x: Comp.UiState.barDirection === "left" ? 0 : Comp.UiState.barDirection === "right" ? (modelData.width || 99999) - (Comp.UiState.barBgW + Comp.UiState.barGapW) - panelW : panelX
                y: (Comp.UiState.barDirection === "left" || Comp.UiState.barDirection === "right") ? panelY : (Comp.UiState.barDirection === "bottom" ? (modelData.height || 600) - 46 - 6 - weatherReveal.height : 6)
                width: panelW
                height: weatherReveal.height
                focus: true
                Keys.onEscapePressed: Comp.UiState.weatherOpen = false

                Comp.PopupReveal {
                    id: weatherReveal
                    width: panelW
                    height: weatherPanel.implicitHeight
                    shown: Comp.UiState.weatherOpen && modelData.name === Comp.UiState.weatherScreen
                    direction: popupDir
                    originX: anchorX - panelX
                    originY: anchorY - panelY

                    Comp.WeatherPanel {
                        id: weatherPanel
                        theme: weatherTheme
                        width: panelW
                    }
                }
            }
        }
    }

    // 极简壁纸选择器 overlay（独立居中窗口，不进边栏，不叠层，不全屏）：
    // 900×600 居中窗口（组件内 Theme.bg 背景，圆角 16），不铺壁纸全屏（防头晕）。
    Variants {
        model: Quickshell.screens
        PanelWindow {
            required property var modelData
            screen: modelData
            // visible = 打开中 || picker 还在播退出动画（presented）：退出播完才真正隐藏
            visible: (Comp.UiState.wallpaperPickerOpen || pickerItem.presented) && modelData.name === Comp.UiState.wallpaperPickerScreen

            Theme { id: zzzTheme }

            property real winW: Math.min(900, (modelData.width || 900) * 0.9)
            property real winH: Math.min(600, (modelData.height || 600) * 0.9)
            anchors { top: true; left: true }
            margins { top: ((modelData.height || 600) - winH) / 2; left: ((modelData.width || 900) - winW) / 2 }
            implicitWidth: winW
            implicitHeight: winH
            color: "transparent"
            exclusionMode: ExclusionMode.Ignore
            WlrLayershell.layer: WlrLayer.Overlay
            // 壁纸窗要吃方向键/回车/Esc/滚轮，独占键盘（关窗即归还，壁纸卡同款）
            WlrLayershell.keyboardFocus: WlrKeyboardFocus.Exclusive

            Comp.WallpaperPicker {
                id: pickerItem
                anchors.fill: parent
                theme: zzzTheme
                onRequestClose: Comp.UiState.wallpaperPickerOpen = false
            }
        }
    }

    // dock 仅主屏底部居中悬浮 + 自动隐藏：
    // exclusionMode.Ignore → 纯 overlay，不占 exclusiveZone，不挤占窗口；
    // 隐藏时整窗下沉只留 6px 窥视条，HoverHandler 悬停即滑出，离开 800ms 后滑回。
    Variants {
        model: Quickshell.screens
        PanelWindow {
            required property var modelData
            screen: modelData
            visible: modelData.isMainScreen !== false

            Theme { id: dockTheme }

            id: dockWin
            property bool dockHidden: true
            property bool paletteTimeout: false
            // 最近一次 dock 交互时间戳：点击会导致窗口重排、hover 抖动，
            // 保护期内即使 hover 闪断也不收，保证可连续点两下。
            property double lastDockInteract: 0

            anchors { bottom: true }
            exclusionMode: ExclusionMode.Ignore
            margins {
                bottom: dockWin.dockHidden ? -(dockWin.implicitHeight - 6) : 10
                Behavior on bottom { NumberAnimation { duration: 250; easing.type: Easing.OutCubic } }
            }
            // + gapExtra：拖拽时多留一个槽位宽，空隙位移不裁图标；平时为 0
            implicitWidth: dockRow.implicitWidth + 32 + dockRow.gapExtra
            // 76 = 按钮 48 + 底部边距 8 + 顶部 20（拖拽提起 10 + 放大溢出约 5，免裁剪）
            implicitHeight: 76
            color: "transparent"

            Timer {
                id: hideTimer
                interval: 800
                onTriggered: {
                    if (Date.now() - dockWin.lastDockInteract < 2000) hideTimer.restart();
                    else dockWin.dockHidden = true;
                }
            }

            // 内容层：启动淡入（与顶栏同门控），PanelWindow 本身无 opacity 属性
            Item {
                anchors.fill: parent
                opacity: (Comp.UiState.animReady && (Comp.PaletteState.blob !== "" || dockWin.paletteTimeout)) ? 1 : 0
                Behavior on opacity { NumberAnimation { duration: 350; easing.type: Easing.OutCubic } }

            // 背景跟主题 BG（夜间近黑），不透明度保留悬停反馈。
            Rectangle {
                anchors { left: parent.left; right: parent.right; bottom: parent.bottom }
                height: 64
                radius: 20
                color: dockTheme.dockBg
                opacity: dockWin.dockHidden ? 0.4 : 0.75
            }
            // 隐藏态提示 pill：窗体隐藏时露出来的是顶部 6px（底部锚定 + 负 margin
            // 把窗体往下推），所以 pill 必须锚顶部；双色（浅芯 + 深边）在深浅壁纸下都可见。
            Rectangle {
                anchors.horizontalCenter: parent.horizontalCenter
                anchors.top: parent.top
                anchors.topMargin: 1
                width: 140
                height: 5
                radius: 2.5
                color: dockTheme.clockFg
                border.width: 1
                border.color: dockTheme.clockBg
                opacity: dockWin.dockHidden ? 0.95 : 0
                Behavior on opacity { NumberAnimation { duration: 200 } }
            }
            // 全窗 hover 检测（含标题浮层区）：放透明 Item 上，和背景视觉分离，
            // 鼠标移到标题上时 dock 不会收回。
            Item {
                anchors.fill: parent
                HoverHandler {
                    onHoveredChanged: {
                        if (hovered) {
                            hideTimer.stop();
                            dockWin.lastDockInteract = Date.now();
                            dockWin.dockHidden = false;
                        } else {
                            hideTimer.restart();
                        }
                    }
                }
            }
            DockMod.Dock {
                id: dockRow
                anchors.horizontalCenter: parent.horizontalCenter
                anchors.bottom: parent.bottom
                anchors.bottomMargin: 8
                theme: dockTheme
                onInteracted: {
                    dockWin.lastDockInteract = Date.now();
                    hideTimer.stop();
                    dockWin.dockHidden = false;
                }
            }
            } // 内容层

            Timer {
                interval: 5000
                running: true
                onTriggered: dockWin.paletteTimeout = true
            }
        }
    }
}
