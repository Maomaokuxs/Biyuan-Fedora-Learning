pragma Singleton

import QtQuick
import Quickshell.Io

// 全局图标源：码点全部取自 waybar 原配置/脚本实测值（见 docs 注释），
// 新增图标先过 fc-list ":charset=XXXX" 再登记，禁止手打字形。
// 发行版图标：Nerd Fonts 3.5.1 glyphnames.json 核对 + fc-list
// ":charset=" 实测 JetBrainsMono Nerd Font 均含，码点见下方 osGlyph 表。
QtObject {
    id: root
    // 当前系统：读 /etc/os-release 的 ID= 与 ID_LIKE=
    property string osId: ""
    property string osIdLike: ""
    property FileView osReleaseFile: FileView {
        path: "/etc/os-release"
        onLoaded: {
            var t = text();
            var m = /^ID=(.*)$/m.exec(t);
            if (m)
                root.osId = m[1].replace(/^"|"$/g, "").trim();
            var ml = /^ID_LIKE=(.*)$/m.exec(t);
            if (ml)
                root.osIdLike = ml[1].replace(/^"|"$/g, "").trim();
        }
    }
    // 系统 ID → Nerd Font 发行版图标（纯函数，只读字面量表）。
    function osGlyph(id: string): string {
        var m = {
            "fedora": "\u{F30A}",
            "arch": "\u{F303}", "archlinux": "\u{F303}",
            "ubuntu": "\u{F31B}",
            "debian": "\u{F306}",
            "nixos": "\u{F313}",
            "linuxmint": "\u{F30E}",
            "manjaro": "\u{F312}",
            "opensuse": "\u{F314}", "opensuse-leap": "\u{F314}",
            "opensuse-tumbleweed": "\u{F314}", "opensuse-microos": "\u{F314}",
            "gentoo": "\u{F30D}",
            "centos": "\u{F304}",
            "redhat": "\u{F316}", "rhel": "\u{F316}",
            "elementary": "\u{F309}",
            "kali": "\u{E91E}",
            "mageia": "\u{F310}",
            "almalinux": "\u{F31D}",
            "artix": "\u{F31F}",
            "rocky": "\u{F32B}",
            "raspberrypi": "\u{F315}", "raspbian": "\u{F315}",
            "void": "\u{F32E}",
            "freebsd": "\u{F30C}"
        };
        return m[id] !== undefined ? m[id] : "";
    }
    // 启动器徽标：按系统出对应图标；ID 不认就顺 ID_LIKE 找；
    // 都不认回退通用企鹅。os-release 未读到时先给企鹅兜底。
    readonly property string launcher: {
        var g = root.osGlyph(root.osId);
        if (g !== "")
            return g;
        var likes = root.osIdLike.split(/\s+/);
        for (var i = 0; i < likes.length; i++) {
            g = root.osGlyph(likes[i]);
            if (g !== "")
                return g;
        }
        return "\u{F31A}";
    }
    readonly property string power: "\u23FB"
    readonly property string musicPlaying: "\u{F0386}"
    readonly property string musicPaused: "\u{F03E4}"
    readonly property string prev: "\u{F04AB}"
    readonly property string play: "\u{F040A}"
    readonly property string pause: "\u{F03E4}"
    readonly property string next: "\u{F04AC}"
    readonly property string shuffle: "\u{F049D}"
    readonly property string loopOff: "\u{F0457}"
    readonly property string loopAll: "\u{F0456}"
    readonly property string loopOne: "\u{F0458}"
    readonly property string wallpaper: "\u{F02E9}"
    readonly property string bell: "\u{F009A}"
    readonly property string sliders: "\u{F062E}"
    readonly property string coverFallback: "\u{F075A}"
    readonly property string volMute: "\u{F075F}"
    readonly property string vol0: "\u{F0581}"
    readonly property string volLow: "\u{F057F}"
    readonly property string volHigh: "\u{F057E}"
    readonly property string briLow: "\u{F00DE}"
    readonly property string briMid: "\u{F00DF}"
    readonly property string briHigh: "\u{F00E0}"
    readonly property string cpu: "\u{F035B}"
    readonly property string mem: "\u{F035B}"
    readonly property string net: "\u{F0928}"
    readonly property string btOn: "\u{F00AF}"
    readonly property string btOff: "\u{F00B2}"
    readonly property string bat0: "\u{F008E}"
    readonly property string bat1: "\u{F007B}"
    readonly property string bat2: "\u{F007E}"
    readonly property string bat3: "\u{F0080}"
    readonly property string bat4: "\u{F0079}"
    readonly property string batCharging: "\u{F140B}"
    // 托盘统一字形（2026-11-05 新增，fc-list ":charset=" 已验 JetBrainsMono Nerd Font 均有）：
    readonly property string download: "\u{F01DA}"
    readonly property string clipboard: "\u{F0147}"
    readonly property string keyboard: "\u{F030C}"
    readonly property string video: "\u{F0567}"
}
