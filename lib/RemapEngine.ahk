#Requires AutoHotkey v2.0

; ==============================================================================
; RemapEngine.ahk — 动态热键注册引擎（支持 single 单键顶替 / layer 组合层 / combo 快捷键）
; 特点：
;   1. 全动态 Hotkey() 注册，无需重启脚本即可在可视化界面实时增删改规则
;   2. {Blind}{Key DownR}/{Key Up} 原生级连发与 Shift/Ctrl 盲传（例如替换后的字母仍支持 Shift 大写、Ctrl+C）
;   3. 防卡键保护：层修饰键提前松开或切换到外接键盘挂起时，自动释放所有按下中的目标键
; ==============================================================================

global g_RegisteredHotkeys := []   ; 数组项: Map("hk", hotkeyStr, "layer", bool)
global g_HeldLayerMods := Map()    ; keyName -> true (支持多个层主键同时有效，如 RAlt, CapsLock)
global g_LayerHeld := false
global g_LayerUsed := false
global g_LastLayerTapTick := 0
global g_HeldLayerTargets := Map() ; originKey -> targetKey
global g_CapsToggleLatch := false

; 防止抑制 RAlt / LWin 等修饰键时系统自动注入多余的 Ctrl 掩码事件
A_MenuMaskKey := "vkE8"

ParseLayerKeys(rawStr) {
    keys := []
    seen := Map()
    for part in StrSplit(rawStr, ",") {
        k := Trim(part)
        if (k != "" && !seen.Has(StrLower(k))) {
            seen[StrLower(k)] := true
            keys.Push(k)
        }
    }
    return keys
}

; Windows 的旧扫描码映射在 AHK 之前生效：物理右 Alt 可能已经变成 CapsLock。
; 保留配置中的 RAlt，同时按现有系统映射补充实际收到的键；不修改系统注册表。
ResolveLayerKeys(rawStr, scancodeMap := unset) {
    keys := ParseLayerKeys(rawStr)
    if !IsConfiguredLayerKey("RAlt", keys)
        return keys
    if !IsSet(scancodeMap)
        scancodeMap := RegRead("HKLM\SYSTEM\CurrentControlSet\Control\Keyboard Layout", "Scancode Map", "")
    if !RegExMatch(scancodeMap, "i)^[0-9a-f]+$") || StrLen(scancodeMap) < 32 || Mod(StrLen(scancodeMap), 8)
        return keys
    count := 0
    Loop 4
        count += Integer("0x" . SubStr(scancodeMap, 17 + (A_Index - 1) * 2, 2)) << ((A_Index - 1) * 8)
    available := (StrLen(scancodeMap) - 24) // 8
    if count < 2 || count > available
        return keys
    Loop count - 1 {
        entry := StrUpper(SubStr(scancodeMap, 25 + (A_Index - 1) * 8, 8))
        if SubStr(entry, 5, 4) = "38E0" {
            if SubStr(entry, 1, 4) = "3A00" && !IsConfiguredLayerKey("CapsLock", keys)
                keys.Push("CapsLock")
            break
        }
    }
    return keys
}

IsConfiguredLayerKey(keyName, layerKeys) {
    low := StrLower(Trim(keyName))
    for k in layerKeys {
        if (StrLower(k) = low)
            return true
    }
    return false
}

NormalizeSourceTrigger(srcKey) {
    s := Trim(srcKey)
    ; 兼容用户或配置写入 · 或反引号代表数字 1 左边的键 (sc029)
    if (s = "``" || s = "·" || s = "~")
        return "sc029"
    s := StrReplace(s, "·", "sc029")
    if RegExMatch(s, "^([!^+#<>~\$\*]+)``$", &m)
        return m[1] . "sc029"
    return s
}

ClearCapsToast() {
    ToolTip()
}

ToggleCapsLockClean(*) {
    global g_CapsToggleLatch, g_LayerUsed
    if g_CapsToggleLatch
        return
    g_CapsToggleLatch := true
    g_LayerUsed := true
    if GetKeyState("LAlt")
        Send "{Blind}{vkE8}"
    newState := !GetKeyState("CapsLock", "T")
    SetCapsLockState(newState)
    ToolTip(newState ? "🔤 大写锁定：已开启 (CAPS ON)" : "🔡 大写锁定：已关闭 (caps off)")
    SetTimer(ClearCapsToast, -800)
}

ResetCapsToggleLatch(*) {
    global g_CapsToggleLatch
    g_CapsToggleLatch := false
}

SafeSendKeyToken(keyName) {
    k := Trim(keyName)
    ; 若用户手输了 {Enter}，自动剥离外层花括号
    if (StrLen(k) > 2 && SubStr(k, 1, 1) = "{" && SubStr(k, -1) = "}")
        k := Trim(SubStr(k, 2, -1))
    if (k = "``" || k = "·")
        return "sc029"
    ; 防止单字符 { 或 } 破坏 Send("{Blind}{... DownR}") 解析
    if (k = "{")
        return "vkDB"
    if (k = "}")
        return "vkDD"
    return k
}

IsLayerContextActive(*) {
    global g_LayerHeld
    return g_LayerHeld
}

ReleaseAllHeldTargets() {
    global g_HeldLayerMods, g_LayerHeld, g_LayerUsed, g_HeldLayerTargets, g_CapsToggleLatch
    g_HeldLayerMods.Clear()
    g_LayerHeld := false
    g_LayerUsed := false
    g_CapsToggleLatch := false
    for originKey, targetKey in g_HeldLayerTargets {
        try {
            SetKeyDelay -1
            Send "{Blind!}{" . targetKey . " Up}"
        }
    }
    g_HeldLayerTargets.Clear()
}

MakeLayerModDownHandler(modKey) {
    fn(*) {
        global g_HeldLayerMods, g_LayerHeld, g_LayerUsed
        low := StrLower(modKey)
        if !g_LayerHeld
            g_LayerUsed := false
        g_HeldLayerMods[low] := true
        g_LayerHeld := true
    }
    return fn
}

MakeLayerModUpHandler(modKey) {
    fn(*) {
        global g_HeldLayerMods, g_LayerHeld, g_LayerUsed, g_LastLayerTapTick, g_Settings
        low := StrLower(modKey)
        if g_HeldLayerMods.Has(low)
            g_HeldLayerMods.Delete(low)
        if (g_HeldLayerMods.Count > 0)
            return

        wasUsed := g_LayerUsed
        ReleaseAllHeldTargets()

        ; 若未触发任何层组合键，且开启了双击层键切换大小写
        if (!wasUsed && g_Settings["layer_double_tap_toggle"] = "1") {
            now := A_TickCount
            if (now - g_LastLayerTapTick <= 350) {
                SetCapsLockState !GetKeyState("CapsLock", "T")
                g_LastLayerTapTick := 0
            } else {
                g_LastLayerTapTick := now
            }
        }
    }
    return fn
}

MakeSingleDownHandler(targetKey) {
    tok := SafeSendKeyToken(targetKey)
    if (StrLower(tok) = "capslock")
        return ToggleCapsLockClean
    return (*) => (SetKeyDelay(-1), Send("{Blind}{" . tok . " DownR}"))
}

MakeSingleUpHandler(targetKey) {
    tok := SafeSendKeyToken(targetKey)
    if (StrLower(tok) = "capslock")
        return ResetCapsToggleLatch
    return (*) => (SetKeyDelay(-1), Send("{Blind}{" . tok . " Up}"))
}

MakeLayerDownHandler(originKey, targetKey) {
    tok := SafeSendKeyToken(targetKey)
    if (StrLower(tok) = "capslock")
        return ToggleCapsLockClean
    fn(*) {
        global g_LayerUsed, g_HeldLayerTargets
        g_LayerUsed := true
        g_HeldLayerTargets[originKey] := tok
        SetKeyDelay -1
        ; 若左Alt处于物理穿透按下状态，发送 vkE8 抑制菜单激活，再使用 {Blind!} 剥离 Alt 状态以输出纯净字符（并保留 Shift/Ctrl）
        if GetKeyState("LAlt")
            Send "{Blind}{vkE8}"
        Send "{Blind!}{" . tok . " DownR}"
    }
    return fn
}

MakeLayerUpHandler(originKey, targetKey) {
    tok := SafeSendKeyToken(targetKey)
    if (StrLower(tok) = "capslock")
        return ResetCapsToggleLatch
    fn(*) {
        global g_HeldLayerTargets
        if g_HeldLayerTargets.Has(originKey)
            g_HeldLayerTargets.Delete(originKey)
        SetKeyDelay -1
        Send "{Blind!}{" . tok . " Up}"
    }
    return fn
}

MakeComboHandler(targetKey, releaseAlt := false) {
    tok := SafeSendKeyToken(targetKey)
    if (StrLower(tok) = "capslock")
        return ToggleCapsLockClean
    if !releaseAlt
        return (*) => (SetKeyDelay(-1), Send("{Blind}{" . tok . "}"))
    fn(*) {
        SetKeyDelay -1
        ; 组合键含 Alt 时：先用菜单掩码键取消 Alt 菜单激活，再用 {Blind!} 释放 Alt（保留 Shift/Ctrl 盲传）
        if GetKeyState("LAlt") || GetKeyState("RAlt")
            Send "{Blind}{vkE8}"
        Send "{Blind!}{" . tok . "}"
    }
    return fn
}

UnregisterAllRemaps() {
    global g_RegisteredHotkeys
    ReleaseAllHeldTargets()

    for item in g_RegisteredHotkeys {
        try {
            if item["layer"]
                HotIf IsLayerContextActive
            else
                HotIf
            Hotkey item["hk"], "Off"
        }
    }
    HotIf
    g_RegisteredHotkeys := []
}

ApplyRemapRules(rules, settings) {
    global g_RegisteredHotkeys
    UnregisterAllRemaps()

    hasLayerRule := false
    layerKeys := ResolveLayerKeys(settings["layer_key"])
    for r in rules {
        if (r["enabled"] && StrLower(Trim(r["mode"])) = "layer" && !IsConfiguredLayerKey(r["source"], layerKeys)) {
            hasLayerRule := true
            break
        }
    }

    errors := []
    seenTriggers := Map()

    for rule in rules {
        if !rule["enabled"]
            continue

        mode := StrLower(Trim(rule["mode"]))
        src := NormalizeSourceTrigger(rule["source"])
        dst := Trim(rule["target"])
        if (src = "" || dst = "")
            continue

        if (mode = "layer" && IsConfiguredLayerKey(src, layerKeys)) {
            errors.Push("自锁冲突已拦截: 层模式下触发好键不能与层修饰键 " . src . " 相同")
            continue
        }
        trigKey := mode . ":" . StrLower(src)
        if seenTriggers.Has(trigKey) {
            errors.Push("重复触发键已忽略: [" . mode . "] " . src . " -> " . dst)
            continue
        }
        if (mode = "single" && hasLayerRule && IsConfiguredLayerKey(src, layerKeys)) {
            errors.Push("冲突规则已忽略: 单键规则不能占用当前层修饰键 " . src)
            continue
        }
        seenTriggers[trigKey] := true

        try {
            if (mode = "single") {
                HotIf
                hkDown := "$*" . src
                hkUp := "$*" . src . " up"
                Hotkey hkDown, MakeSingleDownHandler(dst), "On S0"
                Hotkey hkUp, MakeSingleUpHandler(dst), "On S0"
                g_RegisteredHotkeys.Push(Map("hk", hkDown, "layer", false))
                g_RegisteredHotkeys.Push(Map("hk", hkUp, "layer", false))
            } else if (mode = "layer") {
                HotIf IsLayerContextActive
                hkDown := "$*" . src
                hkUp := "$*" . src . " up"
                Hotkey hkDown, MakeLayerDownHandler(src, dst), "On S0"
                Hotkey hkUp, MakeLayerUpHandler(src, dst), "On S0"
                g_RegisteredHotkeys.Push(Map("hk", hkDown, "layer", true))
                g_RegisteredHotkeys.Push(Map("hk", hkUp, "layer", true))
            } else if (mode = "combo") {
                HotIf
                hkCombo := (InStr(src, "&") || SubStr(src, 1, 1) = "$") ? src : ("$" . src)
                Hotkey hkCombo, MakeComboHandler(dst, InStr(src, "!") > 0), "On S0"
                g_RegisteredHotkeys.Push(Map("hk", hkCombo, "layer", false))
                if (StrLower(SafeSendKeyToken(dst)) = "capslock") {
                    hkComboUp := hkCombo . " up"
                    Hotkey hkComboUp, ResetCapsToggleLatch, "On S0"
                    g_RegisteredHotkeys.Push(Map("hk", hkComboUp, "layer", false))
                }
            }
        } catch as err {
            errors.Push(src . " -> " . dst . " (" . err.Message . ")")
        }
    }

    if (hasLayerRule && layerKeys.Length > 0) {
        for lk in layerKeys {
            try {
                HotIf
                hkModDown := (StrLower(lk) = "lalt") ? ("$~*" . lk) : ("$*" . lk)
                hkModUp := (StrLower(lk) = "lalt") ? ("$~*" . lk . " up") : ("$*" . lk . " up")
                Hotkey hkModDown, MakeLayerModDownHandler(lk), "On S0"
                Hotkey hkModUp, MakeLayerModUpHandler(lk), "On S0"
                g_RegisteredHotkeys.Push(Map("hk", hkModDown, "layer", false))
                g_RegisteredHotkeys.Push(Map("hk", hkModUp, "layer", false))
            } catch as err {
                errors.Push("层修饰键 " . lk . " 注册失败: " . err.Message)
            }
        }
    }

    HotIf
    return errors
}
