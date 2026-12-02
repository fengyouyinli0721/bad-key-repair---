#Requires AutoHotkey v2.0

; ==============================================================================
; ConfigStore.ahk — UTF-8 配置与规则读写模块（零第三方 JSON 依赖，原生支持中文注释）
; ==============================================================================

LoadSettings(settingsFile) {
    defaults := Map(
        "mode", "auto",
        "layer_key", "CapsLock",
        "layer_double_tap_toggle", "1",
        "toggle_hotkey", "^!F12",
        "show_toast", "1"
    )
    if !FileExist(settingsFile)
        return defaults

    content := FileRead(settingsFile, "UTF-8")
    for line in StrSplit(content, "`n", "`r") {
        t := Trim(line)
        if (t = "" || SubStr(t, 1, 1) = "#")
            continue
        eqPos := InStr(t, "=")
        if (eqPos > 1) {
            k := StrLower(Trim(SubStr(t, 1, eqPos - 1)))
            v := Trim(SubStr(t, eqPos + 1))
            defaults[k] := v
        }
    }
    return defaults
}

SaveSettings(settingsFile, settings) {
    f := FileOpen(settingsFile, "w", "UTF-8")
    f.WriteLine("# SmartKeyRemap 全局设置 (UTF-8)")
    f.WriteLine("# mode: auto (插外接键盘自动失效/拔掉自动恢复) | force_on (强制启用) | force_off (强制停用)")
    f.WriteLine("mode = " . settings["mode"])
    f.WriteLine("")
    f.WriteLine("# 组合层修饰键（用于 layer 模式，推荐 CapsLock 或 RAlt）")
    f.WriteLine("layer_key = " . settings["layer_key"])
    f.WriteLine("")
    f.WriteLine("# 双击 CapsLock 是否仍保留切换大写锁定（1=保留双击切换, 0=完全禁用）")
    f.WriteLine("layer_double_tap_toggle = " . settings["layer_double_tap_toggle"])
    f.WriteLine("")
    f.WriteLine("# 全局紧急切换快捷键（不受挂起影响，循环切换：自动 -> 强制开 -> 强制关）")
    f.WriteLine("toggle_hotkey = " . settings["toggle_hotkey"])
    f.WriteLine("")
    f.WriteLine("# 状态切换时右下角气泡提示（1=开启, 0=静默）")
    f.WriteLine("show_toast = " . settings["show_toast"])
    f.Close()
}

LoadRules(rulesFile) {
    rules := []
    if !FileExist(rulesFile)
        return rules

    content := FileRead(rulesFile, "UTF-8")
    for line in StrSplit(content, "`n", "`r") {
        t := Trim(line)
        if (t = "" || SubStr(t, 1, 1) = "#")
            continue
        parts := StrSplit(t, "|", , 5)
        if (parts.Length < 4)
            continue
        enabled := (Trim(parts[1]) = "1")
        mode := StrLower(Trim(parts[2]))
        src := Trim(parts[3])
        dst := Trim(parts[4])
        note := (parts.Length >= 5) ? Trim(parts[5]) : ""
        rules.Push(Map(
            "enabled", enabled,
            "mode", mode,
            "source", src,
            "target", dst,
            "note", note
        ))
    }
    return rules
}

SaveRules(rulesFile, rules) {
    f := FileOpen(rulesFile, "w", "UTF-8")
    f.WriteLine("# SmartKeyRemap 坏键转移规则表 (UTF-8)")
    f.WriteLine("# 格式：启用(1/0) | 模式(single/layer/combo) | 触发键(好键) | 目标键(坏键) | 备注说明")
    f.WriteLine("")
    for r in rules {
        en := r["enabled"] ? "1" : "0"
        safeSrc := StrReplace(r["source"], "|", "\")
        safeDst := StrReplace(r["target"], "|", "\")
        safeNote := StrReplace(r["note"], "|", "｜")
        line := Format("{} | {:6s} | {:10s} | {:10s} | {}", en, r["mode"], safeSrc, safeDst, safeNote)
        f.WriteLine(line)
    }
    f.Close()
}
