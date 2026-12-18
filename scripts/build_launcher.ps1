<#
.SYNOPSIS
    使用 Windows 10/11 系统自带的 64 位 .NET Framework 4 编译器（csc.exe）
    将 scripts\WeixinLauncher.cs 本机编译为 runtime\WeixinLauncher.exe。

.DESCRIPTION
    - 零第三方依赖，无需安装 Python 或 .NET SDK；
    - 通过跨进程互斥锁串行构建，避免多窗口并发编译冲突；
    - 先编译到同目录临时文件并通过 --self-test 验收，再原子替换正式 EXE，最后提交源码 SHA256 校验标记；
    - 替换失败时保留上一份可用产物，不会破坏现有快捷方式目标。
#>

param(
    [switch]$Force,
    [switch]$SkipSelfTest,
    [string]$OutputPath = ''
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$repoRoot = Split-Path -Parent $PSScriptRoot
$srcPath  = Join-Path $PSScriptRoot 'WeixinLauncher.cs'

if ([string]::IsNullOrWhiteSpace($OutputPath)) {
    $OutputPath = Join-Path $repoRoot 'runtime\WeixinLauncher.exe'
}
$OutputPath = [System.IO.Path]::GetFullPath($OutputPath)
$outDir     = Split-Path -Parent $OutputPath
$stampPath  = Join-Path $outDir ([System.IO.Path]::GetFileNameWithoutExtension($OutputPath) + '.sha256')

if (-not (Test-Path -LiteralPath $srcPath -PathType Leaf)) {
    throw "未找到启动器源码文件：$srcPath"
}

$csc = Join-Path $env:SystemRoot 'Microsoft.NET\Framework64\v4.0.30319\csc.exe'
if (-not (Test-Path -LiteralPath $csc -PathType Leaf)) {
    throw "未找到 Windows 自带 64 位 .NET Framework 4 编译器：$csc（请确认系统为 64 位 Windows 10/11）。"
}

function Get-FileSha256Hex {
    param([string]$FilePath)
    $sha = [System.Security.Cryptography.SHA256]::Create()
    $fs = [System.IO.File]::OpenRead($FilePath)
    try {
        $bytes = $sha.ComputeHash($fs)
        return ([BitConverter]::ToString($bytes)).Replace('-', '').ToLowerInvariant()
    } finally {
        $fs.Dispose()
        $sha.Dispose()
    }
}

function Invoke-ExeSyncUtf8 {
    param(
        [string]$ExePath,
        [string]$Arguments
    )
    $utf8 = [System.Text.UTF8Encoding]::new($false)
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = $ExePath
    $psi.Arguments = $Arguments
    $psi.UseShellExecute = $false
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $psi.StandardOutputEncoding = $utf8
    $psi.StandardErrorEncoding = $utf8
    $psi.CreateNoWindow = $true

    $proc = New-Object System.Diagnostics.Process
    $proc.StartInfo = $psi
    try {
        [void]$proc.Start()
        $outTask = $proc.StandardOutput.ReadToEndAsync()
        $errTask = $proc.StandardError.ReadToEndAsync()
        $proc.WaitForExit()
        return [pscustomobject]@{
            ExitCode = $proc.ExitCode
            StdOut   = $outTask.GetAwaiter().GetResult()
            StdErr   = $errTask.GetAwaiter().GetResult()
        }
    } finally {
        $proc.Dispose()
    }
}

function Invoke-WithBuildMutex {
    param(
        [string]$TargetExe,
        [scriptblock]$Action
    )
    $norm = $TargetExe.ToLowerInvariant()
    $sha = [System.Security.Cryptography.SHA256]::Create()
    try {
        $hashBytes = $sha.ComputeHash([System.Text.Encoding]::UTF8.GetBytes($norm))
        $hashHex = ([BitConverter]::ToString($hashBytes)).Replace('-', '').Substring(0, 16)
    } finally {
        $sha.Dispose()
    }
    $mutexName = "Local\WeixinToolkitBuild_$hashHex"
    $mutex = New-Object System.Threading.Mutex($false, $mutexName)
    $acquired = $false
    try {
        try {
            $acquired = $mutex.WaitOne(30000)
        } catch [System.Threading.AbandonedMutexException] {
            $acquired = $true
        }
        if (-not $acquired) {
            throw "等待本机编译锁超时（可能有另一个工具窗口正在编译），请稍后重试。"
        }
        & $Action
    } finally {
        if ($acquired) {
            try { $mutex.ReleaseMutex() } catch {}
        }
        $mutex.Dispose()
    }
}

Invoke-WithBuildMutex -TargetExe $OutputPath -Action {
    $srcHash = Get-FileSha256Hex -FilePath $srcPath
    if (-not $Force -and
        (Test-Path -LiteralPath $OutputPath -PathType Leaf) -and
        (Test-Path -LiteralPath $stampPath -PathType Leaf)) {
        $savedHash = (Get-Content -LiteralPath $stampPath -Raw -Encoding UTF8).Trim()
        if ($savedHash -ieq $srcHash) {
            Write-Output "原生启动器已是最新，跳过重编：$OutputPath"
            return
        }
    }

    New-Item -ItemType Directory -Path $outDir -Force | Out-Null
    $tmpExe = Join-Path $outDir ("WeixinLauncher_{0}.tmp.exe" -f [guid]::NewGuid().ToString('N'))

    try {
        $cscArgs = @(
            '/nologo',
            '/utf8output',
            '/codepage:65001',
            '/platform:x64',
            '/target:winexe',
            '/optimize+',
            '/warn:4',
            "/out:$tmpExe",
            $srcPath
        )
        $cscOut = & $csc @cscArgs 2>&1
        if ($LASTEXITCODE -ne 0 -or -not (Test-Path -LiteralPath $tmpExe -PathType Leaf)) {
            throw ("编译原生启动器失败（退出码 {0}）：`n{1}" -f $LASTEXITCODE, ($cscOut -join "`n"))
        }

        if (-not $SkipSelfTest) {
            $testRes = Invoke-ExeSyncUtf8 -ExePath $tmpExe -Arguments '--self-test'
            if ($testRes.ExitCode -ne 0) {
                $detail = @($testRes.StdErr, $testRes.StdOut) | Where-Object { -not [string]::IsNullOrWhiteSpace($_) }
                throw ("新编译的启动器未通过内置自测（退出码 {0}）：`n{1}" -f $testRes.ExitCode, ($detail -join "`n"))
            }
        }

        try {
            if (Test-Path -LiteralPath $OutputPath -PathType Leaf) {
                [System.IO.File]::Replace($tmpExe, $OutputPath, [NullString]::Value)
            } else {
                [System.IO.File]::Move($tmpExe, $OutputPath)
            }
        } catch {
            throw "无法替换正式启动器 $OutputPath（可能正在运行中，已保留上一份可用程序）：$($_.Exception.Message)"
        }

        $utf8NoBom = [System.Text.UTF8Encoding]::new($false)
        $tmpStamp = Join-Path $outDir ("WeixinLauncher_{0}.sha256.tmp" -f [guid]::NewGuid().ToString('N'))
        [System.IO.File]::WriteAllText($tmpStamp, $srcHash, $utf8NoBom)
        Move-Item -LiteralPath $tmpStamp -Destination $stampPath -Force

        $size = (Get-Item -LiteralPath $OutputPath).Length
        Write-Output "原生启动器本机编译并自测通过：$OutputPath ($size bytes)"
    } finally {
        if (Test-Path -LiteralPath $tmpExe) {
            Remove-Item -LiteralPath $tmpExe -Force -ErrorAction SilentlyContinue
        }
    }
}
