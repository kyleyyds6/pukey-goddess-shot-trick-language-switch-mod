<#
.SYNOPSIS
    将 PukeyLanguageSwitch UE4SS Mod 部署到本地《PUKEY GODDESS SHOT TRICK》游戏目录。

.DESCRIPTION
    1. 自动定位游戏 Win64 目录，校验游戏可执行文件、dwmapi.dll、ue4ss 目录及 mods.txt 状态。
    2. 将仓库中的 mods/PukeyLanguageSwitch/ 部署至：
       <GameRoot>\PUKEY_GODDESS_SHOT_TRICK\Binaries\Win64\ue4ss\Mods\PukeyLanguageSwitch\
    3. 自动保留目标目录中已有的 config.ini（除非显式指定 -ForceOverwriteConfig）。
    4. 支持标准 PowerShell -WhatIf / -Confirm 干跑预览，以及 -DeployInspectTool / -Uninstall 辅助操作。

.EXAMPLE
    .\scripts\deploy.ps1 -WhatIf
    .\scripts\deploy.ps1 -GameRoot "D:\SteamLibrary\steamapps\common\PUKEY_GODDESS_SHOT_TRICK"
    .\scripts\deploy.ps1 -DeployInspectTool
#>
[CmdletBinding(SupportsShouldProcess = $true)]
param(
    [Parameter(Position = 0)]
    [string]$GameRoot = "",

    [string]$ModName = "PukeyLanguageSwitch",

    [switch]$ForceOverwriteConfig,

    [switch]$SkipPrecheck,

    [switch]$DeployInspectTool,

    [switch]$InspectOnly,

    [switch]$RemoveInspectTool,

    [switch]$Uninstall
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

$RepoRoot = (Resolve-Path (Join-Path $PSScriptRoot "..")).Path
$SourceModDir = Join-Path $RepoRoot (Join-Path "mods" $ModName)
$InspectScriptSource = Join-Path $RepoRoot "tools\inspect_runtime.lua"
$GameExeName = "PUKEY_GODDESS_SHOT_TRICK-Win64-Shipping.exe"

function Resolve-GameWin64Dir {
    param([string]$InputRoot)

    $candidates = @()
    if (-not [string]::IsNullOrWhiteSpace($InputRoot)) {
        $candidates += $InputRoot
    } else {
        $candidates += @(
            "D:\SteamLibrary\steamapps\common\PUKEY_GODDESS_SHOT_TRICK",
            "C:\Program Files (x86)\Steam\steamapps\common\PUKEY_GODDESS_SHOT_TRICK",
            "E:\SteamLibrary\steamapps\common\PUKEY_GODDESS_SHOT_TRICK"
        )
    }

    foreach ($root in $candidates) {
        if (-not (Test-Path -LiteralPath $root)) {
            continue
        }
        $resolved = (Resolve-Path -LiteralPath $root).Path

        $subPaths = @(
            (Join-Path $resolved "PUKEY_GODDESS_SHOT_TRICK\Binaries\Win64"),
            (Join-Path $resolved "Binaries\Win64"),
            $resolved
        )

        foreach ($p in $subPaths) {
            if (Test-Path -LiteralPath (Join-Path $p $GameExeName)) {
                return $p
            }
        }
    }

    return $null
}

function Get-ModsTxtEntryState {
    param(
        [string]$ModsTxtPath,
        [string]$TargetModName
    )

    if (-not (Test-Path -LiteralPath $ModsTxtPath)) {
        return @{
            Exists = $false
            Status = "missing_file"
            RawLine = $null
        }
    }

    $lines = Get-Content -LiteralPath $ModsTxtPath -ErrorAction SilentlyContinue
    $pattern = "^\s*" + [regex]::Escape($TargetModName) + "\s*:\s*([01])\s*$"
    foreach ($line in $lines) {
        if ($line -match $pattern) {
            return @{
                Exists = $true
                Status = if ($Matches[1] -eq "1") { "enabled" } else { "disabled" }
                RawLine = $line
            }
        }
    }

    return @{
        Exists = $true
        Status = "not_listed"
        RawLine = $null
    }
}

Write-Host "=== PukeyLanguageSwitch 本地部署脚本 ===" -ForegroundColor Cyan

if ([string]::IsNullOrWhiteSpace($ModName) -or $ModName -match '[\\/:*?"<>|]') {
    throw "无效的 ModName 参数: '$ModName'"
}

if (-not $Uninstall -and -not (Test-Path -LiteralPath $SourceModDir)) {
    throw "未找到 Mod 源目录: $SourceModDir"
}

$Win64Dir = Resolve-GameWin64Dir -InputRoot $GameRoot
if (-not $Win64Dir) {
    $hint = if ([string]::IsNullOrWhiteSpace($GameRoot)) {
        "未能自动发现游戏目录，请通过 -GameRoot 指定《PUKEY GODDESS SHOT TRICK》安装路径。"
    } else {
        "指定路径 '$GameRoot' 下未找到 $GameExeName，请确认路径指向游戏根目录或 Binaries\Win64。"
    }
    throw $hint
}

$DwmapiPath = Join-Path $Win64Dir "dwmapi.dll"
$LegacyXinputPath = Join-Path $Win64Dir "xinput1_3.dll"
$Ue4ssDir = Join-Path $Win64Dir "ue4ss"
$Ue4ssDllPath = Join-Path $Ue4ssDir "UE4SS.dll"
$Ue4ssModsDir = Join-Path $Ue4ssDir "Mods"
$ModsTxtPath = Join-Path $Ue4ssModsDir "mods.txt"
$TargetModDir = Join-Path $Ue4ssModsDir $ModName
$TargetConfigPath = Join-Path $TargetModDir "config.ini"

$hasDwmapi = Test-Path -LiteralPath $DwmapiPath
$hasLegacyXinput = Test-Path -LiteralPath $LegacyXinputPath
$hasUe4ssDir = Test-Path -LiteralPath $Ue4ssDir
$hasUe4ssDll = Test-Path -LiteralPath $Ue4ssDllPath
$hasTargetConfig = Test-Path -LiteralPath $TargetConfigPath
$modsTxtState = Get-ModsTxtEntryState -ModsTxtPath $ModsTxtPath -TargetModName $ModName

Write-Host "游戏 Win64 目录 : $Win64Dir"
Write-Host "源 Mod 目录     : $SourceModDir"
Write-Host "目标部署目录    : $TargetModDir"
Write-Host ""
Write-Host "--- 运行环境状态检查 ---" -ForegroundColor Yellow
Write-Host ("  [{0}] dwmapi.dll ({1})" -f ($(if ($hasDwmapi) { "OK" } else { "MISSING" }), $DwmapiPath))
Write-Host ("  [{0}] ue4ss 目录 ({1})" -f ($(if ($hasUe4ssDir) { "OK" } else { "MISSING" }), $Ue4ssDir))
Write-Host ("  [{0}] UE4SS.dll ({1})" -f ($(if ($hasUe4ssDll) { "OK" } else { "MISSING" }), $Ue4ssDllPath))

if ($hasLegacyXinput) {
    Write-Warning "检测到旧版代理 DLL: $LegacyXinputPath。UE 5.8 + UE4SS 实验版应使用 dwmapi.dll，建议移除旧版 xinput1_3.dll 以防崩溃。"
}

switch ($modsTxtState.Status) {
    "missing_file" {
        Write-Host "  [MISSING] mods.txt ($ModsTxtPath)"
    }
    "enabled" {
        Write-Host "  [OK] mods.txt 中已启用 $ModName ($($modsTxtState.RawLine.Trim()))"
    }
    "disabled" {
        Write-Host "  [WARN] mods.txt 中显式禁用了 $ModName ($($modsTxtState.RawLine.Trim()))，部署时将改为启用状态" -ForegroundColor Yellow
    }
    "not_listed" {
        Write-Host "  [INFO] mods.txt 未显式列出 $ModName，将通过 Mod 目录下的 enabled.txt 自动启用"
    }
}

if ($hasTargetConfig) {
    if ($ForceOverwriteConfig) {
        Write-Host "  [WARN] 目标端已存在 config.ini，因指定 -ForceOverwriteConfig 将允许覆盖" -ForegroundColor Yellow
    } else {
        Write-Host "  [OK] 目标端已存在 config.ini，将自动保留玩家配置不被覆盖" -ForegroundColor Green
    }
} else {
    Write-Host "  [INFO] 目标端尚无 config.ini，首次启动游戏时将自动生成默认配置"
}

if ($Uninstall) {
    Write-Host ""
    Write-Host "--- 执行卸载回滚 ---" -ForegroundColor Yellow
    if (Test-Path -LiteralPath $TargetModDir) {
        if ($PSCmdlet.ShouldProcess($TargetModDir, "移除已部署的 Mod 目录")) {
            Remove-Item -LiteralPath $TargetModDir -Recurse -Force
            Write-Host "已移除: $TargetModDir" -ForegroundColor Green
        }
    } else {
        Write-Host "目标 Mod 目录不存在，无需卸载: $TargetModDir"
    }
    if ($modsTxtState.Exists -and $modsTxtState.Status -eq "enabled") {
        if ($PSCmdlet.ShouldProcess($ModsTxtPath, "将 mods.txt 中 $ModName 设为 0")) {
            $content = Get-Content -LiteralPath $ModsTxtPath -Raw
            $pattern = "(?m)^(\s*" + [regex]::Escape($ModName) + "\s*:\s*)1(\s*)$"
            $updated = [regex]::Replace($content, $pattern, '${1}0${2}')
            Set-Content -LiteralPath $ModsTxtPath -Value $updated -NoNewline -Encoding UTF8
            Write-Host "已将 mods.txt 中的 $ModName 设为 0" -ForegroundColor Green
        }
    }
    exit 0
}

$ue4ssReady = $hasDwmapi -and $hasUe4ssDir
if (-not $ue4ssReady) {
    Write-Warning "尚未在 '$Win64Dir' 检测到完整的 UE4SS（缺少 dwmapi.dll 或 ue4ss 目录）。"
    Write-Host "请先下载兼容 UE 5.8 的 UE4SS（推荐官方 Release v4.0.0 或 experimental-latest），并将 dwmapi.dll 与 ue4ss/ 解压到: $Win64Dir" -ForegroundColor Yellow
    if (-not $SkipPrecheck -and -not $WhatIfPreference) {
        throw "前置检查未通过：未安装 UE4SS。安装 UE4SS 后重试，或传入 -SkipPrecheck 仅预拷贝文件。"
    }
}

if (-not $InspectOnly) {
    Write-Host ""
    Write-Host "--- 部署 Mod 文件 ---" -ForegroundColor Yellow

    if (-not (Test-Path -LiteralPath $TargetModDir)) {
        if ($PSCmdlet.ShouldProcess($TargetModDir, "创建目标 Mod 目录")) {
            New-Item -ItemType Directory -Path $TargetModDir -Force | Out-Null
        }
    }

    $sourceFiles = Get-ChildItem -LiteralPath $SourceModDir -Recurse -File
    foreach ($file in $sourceFiles) {
        $relativePath = $file.FullName.Substring($SourceModDir.Length).TrimStart('\', '/')
        $destPath = Join-Path $TargetModDir $relativePath
        $destParent = Split-Path -Path $destPath -Parent

        if (($relativePath -ieq "config.ini") -and $hasTargetConfig -and (-not $ForceOverwriteConfig)) {
            Write-Host "  [KEEP] 保留目标端已有 config.ini: $destPath" -ForegroundColor Green
            continue
        }

        if (-not (Test-Path -LiteralPath $destParent)) {
            if ($PSCmdlet.ShouldProcess($destParent, "创建子目录")) {
                New-Item -ItemType Directory -Path $destParent -Force | Out-Null
            }
        }

        if ($PSCmdlet.ShouldProcess($destPath, "复制文件 $relativePath")) {
            Copy-Item -LiteralPath $file.FullName -Destination $destPath -Force
            Write-Host "  [COPY] $relativePath"
        }
    }

    if ($modsTxtState.Exists -and $modsTxtState.Status -eq "disabled") {
        if ($PSCmdlet.ShouldProcess($ModsTxtPath, "在 mods.txt 中启用 $ModName (0 -> 1)")) {
            $content = Get-Content -LiteralPath $ModsTxtPath -Raw
            $pattern = "(?m)^(\s*" + [regex]::Escape($ModName) + "\s*:\s*)0(\s*)$"
            $updated = [regex]::Replace($content, $pattern, '${1}1${2}')
            Set-Content -LiteralPath $ModsTxtPath -Value $updated -NoNewline -Encoding UTF8
            Write-Host "  [ENABLE] 已在 mods.txt 中启用 $ModName" -ForegroundColor Green
        }
    }
}

$InspectorModDir = Join-Path $Ue4ssModsDir "PukeyRuntimeInspector"
if ($RemoveInspectTool) {
    if (Test-Path -LiteralPath $InspectorModDir) {
        if ($PSCmdlet.ShouldProcess($InspectorModDir, "移除临时运行时探查 Mod")) {
            Remove-Item -LiteralPath $InspectorModDir -Recurse -Force
            Write-Host "  [CLEAN] 已移除临时探查 Mod: $InspectorModDir" -ForegroundColor Green
        }
    }
} elseif ($DeployInspectTool -or $InspectOnly) {
    if (-not (Test-Path -LiteralPath $InspectScriptSource)) {
        throw "未找到运行时探查脚本: $InspectScriptSource"
    }
    $inspectorScriptsDir = Join-Path $InspectorModDir "Scripts"
    if ($PSCmdlet.ShouldProcess($InspectorModDir, "部署只读运行时探查脚本 PukeyRuntimeInspector")) {
        New-Item -ItemType Directory -Path $inspectorScriptsDir -Force | Out-Null
        Set-Content -LiteralPath (Join-Path $InspectorModDir "enabled.txt") -Value "" -NoNewline -Encoding UTF8
        Copy-Item -LiteralPath $InspectScriptSource -Destination (Join-Path $inspectorScriptsDir "main.lua") -Force
        Write-Host "  [INSPECT] 已部署临时探查 Mod: $InspectorModDir" -ForegroundColor Cyan
    }
}

Write-Host ""
Write-Host "部署流程完成。" -ForegroundColor Green
