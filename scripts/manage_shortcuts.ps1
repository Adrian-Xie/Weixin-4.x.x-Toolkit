<#
.SYNOPSIS
    Weixin-4.x.x-Toolkit - 自动扫描并升级/还原桌面、任务栏与开始菜单中的微信快捷方式。

.DESCRIPTION
    自动发现用户桌面、公共桌面、任务栏固定目录（User Pinned\TaskBar）、用户开始菜单、公共开始菜单中
    所有指向 Weixin.exe 或本工具 weixin_launcher.py 的快捷方式（同时兼容 微信.lnk 与 Weixin.lnk），
    跳过卸载快捷方式（Uninstall.exe）。首次修改前将原 .lnk 完整备份至 backups\shortcuts_backup\
    并原子写入 manifest.json，支持一键无损还原。
#>

param(
    [Parameter(Mandatory = $true)]
    [ValidateSet('Apply', 'Restore', 'Status')]
    [string]$Mode,

    [string]$UserAppData = '',
    [string]$UserDesktop = '',
    [string]$WeixinExe = '',
    [string]$PythonwPath = '',
    [string]$BackupRoot = ''
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$repoRoot = Split-Path -Parent $PSScriptRoot
$launcherPy = Join-Path $PSScriptRoot 'weixin_launcher.py'
$ws = New-Object -ComObject WScript.Shell

if ([string]::IsNullOrWhiteSpace($UserAppData)) {
    $UserAppData = $env:APPDATA
}
if ([string]::IsNullOrWhiteSpace($UserDesktop)) {
    $UserDesktop = $ws.SpecialFolders('Desktop')
}
if ([string]::IsNullOrWhiteSpace($BackupRoot)) {
    $BackupRoot = Join-Path $repoRoot 'backups\shortcuts_backup'
}
if ([string]::IsNullOrWhiteSpace($WeixinExe)) {
    try {
        $regDir = (Get-ItemProperty -LiteralPath 'HKCU:\Software\Tencent\Weixin' -Name 'InstallPath' -ErrorAction Stop).InstallPath
        if (-not [string]::IsNullOrWhiteSpace($regDir)) {
            $cand = Join-Path $regDir.Trim() 'Weixin.exe'
            if (Test-Path -LiteralPath $cand -PathType Leaf) { $WeixinExe = $cand }
        }
    } catch {}
    if ([string]::IsNullOrWhiteSpace($WeixinExe)) {
        foreach ($c in @('C:\Program Files\Tencent\Weixin\Weixin.exe', 'D:\Program Files\Tencent\Weixin\Weixin.exe')) {
            if (Test-Path -LiteralPath $c -PathType Leaf) { $WeixinExe = $c; break }
        }
    }
}

$manifestFile = Join-Path $BackupRoot 'manifest.json'

$publicDesktop = [Environment]::GetFolderPath('CommonDesktopDirectory')
$taskbarPinned = Join-Path $UserAppData 'Microsoft\Internet Explorer\Quick Launch\User Pinned\TaskBar'
$userStartMenu = Join-Path $UserAppData 'Microsoft\Windows\Start Menu\Programs'
$commonStartMenu = 'C:\ProgramData\Microsoft\Windows\Start Menu\Programs'

function Resolve-Pythonw64 {
    if (-not [string]::IsNullOrWhiteSpace($PythonwPath) -and (Test-Path -LiteralPath $PythonwPath -PathType Leaf)) {
        return $PythonwPath
    }
    $pyCmd = Get-Command python -ErrorAction SilentlyContinue
    if (-not $pyCmd) {
        throw "未检测到 Python，请先安装 64 位 Python 3.10+ 并勾选 Add Python to PATH。"
    }
    $resolved = & $pyCmd.Source -c "import sys, pathlib; assert sys.maxsize > 2**32, 'NOT_64BIT'; p = pathlib.Path(sys.executable).with_name('pythonw.exe'); print(p if p.is_file() else sys.executable)" 2>&1
    if ($LASTEXITCODE -ne 0) {
        throw "检测到当前 Python 不是 64 位版本，请改用 64 位 Python。详情：$($resolved -join ' ')"
    }
    return ($resolved | Select-Object -Last 1).Trim()
}

function Find-WeixinShortcuts {
    $scopes = @(
        @{ Scope = 'UserDesktop';     Dir = $UserDesktop;     Recurse = $false },
        @{ Scope = 'PublicDesktop';   Dir = $publicDesktop;   Recurse = $false },
        @{ Scope = 'TaskBar';         Dir = $taskbarPinned;   Recurse = $false },
        @{ Scope = 'UserStartMenu';   Dir = $userStartMenu;   Recurse = $true  },
        @{ Scope = 'CommonStartMenu'; Dir = $commonStartMenu; Recurse = $true  }
    )

    $seen = @{}
    $found = New-Object System.Collections.ArrayList

    foreach ($s in $scopes) {
        if ([string]::IsNullOrWhiteSpace($s.Dir) -or -not (Test-Path -LiteralPath $s.Dir)) { continue }
        $gciParams = @{ LiteralPath = $s.Dir; Filter = '*.lnk'; ErrorAction = 'SilentlyContinue' }
        if ($s.Recurse) { $gciParams['Recurse'] = $true }

        foreach ($lnk in @(Get-ChildItem @gciParams)) {
            if ($seen.ContainsKey($lnk.FullName)) { continue }
            $seen[$lnk.FullName] = $true
            try {
                $sc = $ws.CreateShortcut($lnk.FullName)
                $tp = [string]$sc.TargetPath
                $ar = [string]$sc.Arguments
                if ($tp -match 'Uninstall\.exe$' -or $lnk.Name -match '卸载') { continue }

                $isWeixinTarget = ($tp -match '(?i)\\Weixin\.exe$')
                $isLauncherTarget = ($ar -match '(?i)weixin_launcher\.py')
                if ($isWeixinTarget -or $isLauncherTarget) {
                    [void]$found.Add([pscustomobject]@{
                        Scope      = $s.Scope
                        Path       = $lnk.FullName
                        Name       = $lnk.Name
                        TargetPath = $tp
                        Arguments  = $ar
                        Icon       = [string]$sc.IconLocation
                    })
                }
            } catch {}
        }
    }
    return $found.ToArray()
}

function Invoke-Apply {
    if ([string]::IsNullOrWhiteSpace($WeixinExe) -or -not (Test-Path -LiteralPath $WeixinExe -PathType Leaf)) {
        throw "未找到 Weixin.exe，请确认已安装 PC 微信 4.x。"
    }
    $pyw = Resolve-Pythonw64
    $argsStr = "`"$launcherPy`" --exe `"$WeixinExe`""

    $links = @(Find-WeixinShortcuts)
    $hasDesktop = (@($links | Where-Object { $_.Scope -in @('UserDesktop', 'PublicDesktop') })).Count -gt 0

    if (-not (Test-Path -LiteralPath $manifestFile)) {
        $stageDir = "${BackupRoot}_staging"
        if (Test-Path -LiteralPath $stageDir) {
            Remove-Item -LiteralPath $stageDir -Recurse -Force
        }
        New-Item -ItemType Directory -Path $stageDir -Force | Out-Null
        try {
            $manifestItems = New-Object System.Collections.Generic.List[object]
            $idx = 0
            foreach ($l in $links) {
                $bakName = ("{0:D2}_{1}_{2}.bak" -f $idx, $l.Scope, $l.Name)
                $bakPath = Join-Path $stageDir $bakName
                Copy-Item -LiteralPath $l.Path -Destination $bakPath -Force
                $manifestItems.Add([ordered]@{
                    Scope = $l.Scope
                    OriginalPath = $l.Path
                    BackupFile = $bakName
                    CreatedByTool = $false
                })
                $idx++
            }
            if (-not $hasDesktop) {
                $newDeskLnk = Join-Path $UserDesktop '微信.lnk'
                $manifestItems.Add([ordered]@{
                    Scope = 'UserDesktop'
                    OriginalPath = $newDeskLnk
                    BackupFile = $null
                    CreatedByTool = $true
                })
            }
            $manifest = [ordered]@{
                Complete = $true
                CreatedAt = (Get-Date).ToString('o')
                Items = $manifestItems
            }
            $utf8 = [System.Text.UTF8Encoding]::new($false)
            [System.IO.File]::WriteAllText((Join-Path $stageDir 'manifest.json'), ($manifest | ConvertTo-Json -Depth 5), $utf8)

            if (Test-Path -LiteralPath $BackupRoot) {
                Remove-Item -LiteralPath $BackupRoot -Recurse -Force
            }
            Move-Item -LiteralPath $stageDir -Destination $BackupRoot -Force
            Write-Output "已原子备份原版快捷方式基线：$manifestFile"
        } catch {
            Remove-Item -LiteralPath $stageDir -Recurse -Force -ErrorAction SilentlyContinue
            throw
        }
    }

    $updated = 0
    $failed = New-Object System.Collections.Generic.List[string]

    foreach ($l in $links) {
        try {
            $sc = $ws.CreateShortcut($l.Path)
            $sc.TargetPath = $pyw
            $sc.Arguments = $argsStr
            $sc.WorkingDirectory = $repoRoot
            $sc.IconLocation = "$WeixinExe,0"
            $sc.Description = '微信 4.x 兼容启动器（无后台常驻）'
            $sc.Save()
            Write-Output "[已更新][$($l.Scope)] $($l.Path)"
            $updated++
        } catch {
            $failed.Add("$($l.Path) -> $($_.Exception.Message)")
        }
    }

    if (-not $hasDesktop) {
        $newDeskLnk = Join-Path $UserDesktop '微信.lnk'
        $sc = $ws.CreateShortcut($newDeskLnk)
        $sc.TargetPath = $pyw
        $sc.Arguments = $argsStr
        $sc.WorkingDirectory = $repoRoot
        $sc.IconLocation = "$WeixinExe,0"
        $sc.Description = '微信 4.x 兼容启动器（无后台常驻）'
        $sc.Save()
        Write-Output "[已新建][UserDesktop] $newDeskLnk"
        $updated++
    }

    if ($failed.Count -gt 0) {
        throw "部分快捷方式更新失败（通常需要管理员权限）：`n" + ($failed -join "`n")
    }
    Write-Output "`n共更新/创建 $updated 个微信快捷方式。提示：若任务栏刚改完未生效，重启资源管理器或电脑即可刷新缓存。"
}

function Invoke-Restore {
    if (-not (Test-Path -LiteralPath $manifestFile)) {
        throw "未找到快捷方式备份清单 $manifestFile，无法还原。"
    }
    $manifest = Get-Content -LiteralPath $manifestFile -Raw -Encoding UTF8 | ConvertFrom-Json
    if (-not $manifest -or $manifest.Complete -ne $true) {
        throw "快捷方式备份清单不完整：$manifestFile"
    }

    $failed = New-Object System.Collections.Generic.List[string]
    foreach ($it in $manifest.Items) {
        $orig = [string]$it.OriginalPath
        try {
            if ($it.CreatedByTool) {
                if (Test-Path -LiteralPath $orig) {
                    Remove-Item -LiteralPath $orig -Force
                    Write-Output "[已删除新建快捷方式] $orig"
                }
            } else {
                $bakPath = Join-Path $BackupRoot ([string]$it.BackupFile)
                if (Test-Path -LiteralPath $bakPath) {
                    Copy-Item -LiteralPath $bakPath -Destination $orig -Force
                    Write-Output "[已还原原版快捷方式] $orig"
                } else {
                    $failed.Add("缺少备份文件: $bakPath")
                }
            }
        } catch {
            $failed.Add("$orig -> $($_.Exception.Message)")
        }
    }
    if ($failed.Count -gt 0) {
        throw "部分快捷方式还原失败（请以管理员权限运行）：`n" + ($failed -join "`n")
    }
    Write-Output "`n原版微信快捷方式已全部还原！"
}

function Invoke-Status {
    Write-Output "=== 已检测到的微信快捷方式 ==="
    $links = @(Find-WeixinShortcuts)
    if ($links.Count -eq 0) {
        Write-Output "(未检测到微信快捷方式)"
        return
    }
    foreach ($l in $links) {
        $tag = if ($l.Arguments -match '(?i)weixin_launcher\.py') { '[兼容启动器]' } else { '[原版 Weixin.exe]' }
        Write-Output "* $tag [$($l.Scope)] $($l.Path)"
        Write-Output "    Target: $($l.TargetPath)"
        if ($l.Arguments) { Write-Output "    Args  : $($l.Arguments)" }
    }
}

switch ($Mode) {
    'Apply'   { Invoke-Apply }
    'Restore' { Invoke-Restore }
    'Status'  { Invoke-Status }
}
