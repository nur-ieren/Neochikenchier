<#
.SYNOPSIS
    PC自動シャットダウン・寝落ち防止システム Phase 4-1（設定ファイル対応）
    アイドル検出 / モニターOFF / 警告音 / シャットダウン（既定はテストモード）/ キャンセル

.DESCRIPTION
    タイムライン（既定・最後の入力からの経過）:
        15分  モニターOFF
        70分  警告開始（警告音を繰り返し再生）
        75分  シャットダウン条件に到達
              - テストモード（既定）: ログに [TEST] を出すだけで何も実行しない
              - 本番モード: shutdown.exe /s /t 30 （/f なし。30秒の猶予中も解除可能）

    シャットダウンを本当に実行するには、次の「両方」が必要です（二重ロック）:
        1) 起動引数 -EnableShutdown
        2) スクリプトと同じフォルダに空ファイル  shutdown.enabled
        さらに 警告時間（ShutdownSeconds - WarnSeconds）が 300 秒以上であること。

    キャンセル:
        * 警告中・カウントダウン中に キーボード/マウス入力 → 解除してカウントをリセット
        * CancelIdle.ps1 を実行（名前付きイベントを通知）→ 入力なしでもリセット（Phase 3 の連携口）

    対象: Windows 11 / Windows PowerShell 5.1

.EXAMPLE
    # 短い時間でテスト（テストモード。実際にはシャットダウンしない）
    powershell -ExecutionPolicy Bypass -File .\IdleMonitor.ps1 -MonitorOffSeconds 20 -WarnSeconds 40 -ShutdownSeconds 70 -DryRun

.EXAMPLE
    # 本番値（テストモード）
    powershell -ExecutionPolicy Bypass -File .\IdleMonitor.ps1
#>
[CmdletBinding()]
param(
    [ValidateRange(10, 86400)]  [int]$MonitorOffSeconds = 900,      # 15分
    [ValidateRange(20, 172800)] [int]$WarnSeconds = 4200,           # 70分
    [ValidateRange(40, 172800)] [int]$ShutdownSeconds = 4500,       # 75分
    [ValidateRange(10, 300)]    [int]$FinalCountdownSeconds = 30,   # shutdown.exe /t の猶予
    [ValidateRange(5, 300)]     [int]$SoundIntervalSeconds = 20,
    [ValidateRange(1, 10)]      [int]$PollSeconds = 1,
    [ValidateRange(0, 300)]     [int]$StartupGraceSeconds = 10,
    [ValidateRange(10, 3600)]   [int]$HeartbeatSeconds = 60,
    [string]$WarningSoundPath = '',
    [string]$LogPath = '',
    [string]$ConfigPath = '',   # 既定: スクリプトと同じフォルダの config.json
    [ValidateRange(1, 65535)]   [int]$XsoPort = 42070,
    [ValidateRange(10, 600)]    [int]$XsoNotifyIntervalSeconds = 60,
    [ValidateRange(0.0, 1.0)]   [double]$SoundVolume = 0.67,       # 通常の警告音量（0〜1）
    [ValidateRange(0.0, 1.0)]   [double]$FinalSoundVolume = 1.0,   # 最終カウントダウン中の音量（0〜1）
    [switch]$LegacySound,      # 音量調整なしの旧方式（SoundPlayer）で鳴らす
    [switch]$NoXso,            # XSOverlay への通知を送らない
    [switch]$EnableShutdown,   # 本番シャットダウンを許可（shutdown.enabled も必要）
    [switch]$DryRun            # モニターOFFも実際には行わない（ログのみ）
)

Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'

# ---------------------------------------------------------------
# 引数チェック・パス解決
# ---------------------------------------------------------------
$scriptDir = $PSScriptRoot
if ([string]::IsNullOrWhiteSpace($scriptDir) -and $MyInvocation.MyCommand.Path) {
    $scriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
}
if ([string]::IsNullOrWhiteSpace($scriptDir)) { $scriptDir = (Get-Location).Path }
if ([string]::IsNullOrWhiteSpace($LogPath)) { $LogPath = Join-Path $scriptDir 'logs\idle-monitor.log' }
if ([string]::IsNullOrWhiteSpace($WarningSoundPath)) { $WarningSoundPath = Join-Path $env:WINDIR 'Media\Alarm01.wav' }
$StateFilePath = Join-Path $scriptDir 'state.json'

# 起動前のエラーもログに残す（自動起動では画面が見えないため）
function Write-EarlyError {
    param([string]$Message)
    Write-Host $Message
    try {
        $dir = Split-Path -Parent $LogPath
        if ($dir -and -not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
        Add-Content -LiteralPath $LogPath -Value ('{0} [ERROR] {1}' -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $Message) -Encoding UTF8
    }
    catch { }
}

# ---------------------------------------------------------------
# 設定ファイル（優先順位: コマンドライン引数 > config.json > 既定値）
# ---------------------------------------------------------------
if ([string]::IsNullOrWhiteSpace($ConfigPath)) { $ConfigPath = Join-Path $scriptDir 'config.json' }
$configLoaded = $false
if (Test-Path -LiteralPath $ConfigPath) {
    try {
        $cfg = Get-Content -LiteralPath $ConfigPath -Raw -Encoding UTF8 | ConvertFrom-Json
        $cfgNames = @($cfg.PSObject.Properties | ForEach-Object { $_.Name })
        $getCfg = { param($n) if ($cfgNames -contains $n) { return $cfg.$n } else { return $null } }

        $v = & $getCfg 'monitorOffMinutes'
        if ($null -ne $v -and -not $PSBoundParameters.ContainsKey('MonitorOffSeconds')) {
            $MonitorOffSeconds = [int][Math]::Round([double]$v * 60)
        }
        $v = & $getCfg 'shutdownAfterMonitorOffMinutes'
        if ($null -ne $v -and -not $PSBoundParameters.ContainsKey('ShutdownSeconds')) {
            $ShutdownSeconds = $MonitorOffSeconds + [int][Math]::Round([double]$v * 60)
        }
        $v = & $getCfg 'warningMinutes'
        if ($null -ne $v -and -not $PSBoundParameters.ContainsKey('WarnSeconds')) {
            $WarnSeconds = $ShutdownSeconds - [int][Math]::Round([double]$v * 60)
        }
        $v = & $getCfg 'finalCountdownSeconds'
        if ($null -ne $v -and -not $PSBoundParameters.ContainsKey('FinalCountdownSeconds')) { $FinalCountdownSeconds = [int]$v }
        $v = & $getCfg 'soundIntervalSeconds'
        if ($null -ne $v -and -not $PSBoundParameters.ContainsKey('SoundIntervalSeconds')) { $SoundIntervalSeconds = [int]$v }
        $v = & $getCfg 'warningSoundPath'
        if ($null -ne $v -and -not $PSBoundParameters.ContainsKey('WarningSoundPath')) { $WarningSoundPath = [string]$v }
        $v = & $getCfg 'xsoPort'
        if ($null -ne $v -and -not $PSBoundParameters.ContainsKey('XsoPort')) { $XsoPort = [int]$v }
        $v = & $getCfg 'xsoNotifyIntervalSeconds'
        if ($null -ne $v -and -not $PSBoundParameters.ContainsKey('XsoNotifyIntervalSeconds')) { $XsoNotifyIntervalSeconds = [int]$v }
        $v = & $getCfg 'soundVolume'
        if ($null -ne $v -and -not $PSBoundParameters.ContainsKey('SoundVolume')) { $SoundVolume = [double]$v }
        $v = & $getCfg 'finalSoundVolume'
        if ($null -ne $v -and -not $PSBoundParameters.ContainsKey('FinalSoundVolume')) { $FinalSoundVolume = [double]$v }
        $v = & $getCfg 'legacySound'
        if ($null -ne $v -and -not $PSBoundParameters.ContainsKey('LegacySound') -and [bool]$v) { $LegacySound = $true }
        $v = & $getCfg 'xsoEnabled'
        if ($null -ne $v -and -not $PSBoundParameters.ContainsKey('NoXso') -and -not [bool]$v) { $NoXso = $true }
        $configLoaded = $true
    }
    catch {
        Write-EarlyError ('設定ファイルの読み込みに失敗しました: {0} ({1})' -f $ConfigPath, $_.Exception.Message)
        exit 2
    }
}
# config.json で warningSoundPath が空の場合は既定の音に戻す
if ([string]::IsNullOrWhiteSpace($WarningSoundPath)) { $WarningSoundPath = Join-Path $env:WINDIR 'Media\Alarm01.wav' }

# ---------------------------------------------------------------
# 設定値の整合性チェック
# ---------------------------------------------------------------
if ($WarnSeconds -le $MonitorOffSeconds) {
    Write-EarlyError ('エラー: 警告開始({0}秒)は モニターOFF({1}秒)より後にしてください。' -f $WarnSeconds, $MonitorOffSeconds)
    exit 2
}
if (($ShutdownSeconds - $WarnSeconds) -lt 20) {
    Write-EarlyError ('エラー: シャットダウン({0}秒)は 警告開始({1}秒)より 20 秒以上後にしてください。' -f $ShutdownSeconds, $WarnSeconds)
    exit 2
}

# ---------------------------------------------------------------
# Win32 API
# ---------------------------------------------------------------
if (-not ('PcIdleGuard.Native' -as [type])) {
    Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;

namespace PcIdleGuard
{
    public static class Native
    {
        [StructLayout(LayoutKind.Sequential)]
        private struct LASTINPUTINFO
        {
            public uint cbSize;
            public uint dwTime;
        }

        [DllImport("user32.dll")]
        private static extern bool GetLastInputInfo(ref LASTINPUTINFO plii);

        [DllImport("kernel32.dll")]
        private static extern uint GetTickCount();

        [DllImport("user32.dll", SetLastError = true)]
        private static extern IntPtr SendMessageTimeout(
            IntPtr hWnd, uint Msg, UIntPtr wParam, IntPtr lParam,
            uint fuFlags, uint uTimeout, out UIntPtr lpdwResult);

        private static readonly IntPtr HWND_BROADCAST = new IntPtr(0xFFFF);
        private const uint WM_SYSCOMMAND = 0x0112;
        private const uint SC_MONITORPOWER = 0xF170;
        private const uint SMTO_ABORTIFHUNG = 0x0002;

        public static long GetIdleMilliseconds()
        {
            LASTINPUTINFO info = new LASTINPUTINFO();
            info.cbSize = (uint)Marshal.SizeOf(typeof(LASTINPUTINFO));
            if (!GetLastInputInfo(ref info)) { return -1; }
            uint idle = unchecked(GetTickCount() - info.dwTime);
            return (long)idle;
        }

        [DllImport("user32.dll", SetLastError = true)]
        [return: MarshalAs(UnmanagedType.Bool)]
        private static extern bool PostMessage(IntPtr hWnd, uint Msg, UIntPtr wParam, IntPtr lParam);

        // 即座に戻る（ブロードキャストの SendMessage 系は、反応の遅いウィンドウがあると数秒かかるため PostMessage を使う）
        public static bool MonitorOff()
        {
            return PostMessage(HWND_BROADCAST, WM_SYSCOMMAND, new UIntPtr(SC_MONITORPOWER), new IntPtr(2));
        }
    }
}
'@
}

# ---------------------------------------------------------------
# ログ
# ---------------------------------------------------------------
function Write-Log {
    param(
        [ValidateSet('INFO', 'WARN', 'ERROR')][string]$Level,
        [string]$Message
    )
    $line = '{0} [{1}] {2}' -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $Level, $Message
    Write-Host $line
    try {
        $dir = Split-Path -Parent $LogPath
        if ($dir -and -not (Test-Path -LiteralPath $dir)) {
            New-Item -ItemType Directory -Path $dir -Force | Out-Null
        }
        if ((Test-Path -LiteralPath $LogPath) -and ((Get-Item -LiteralPath $LogPath).Length -gt 5MB)) {
            Move-Item -LiteralPath $LogPath -Destination ($LogPath + '.1') -Force
        }
        Add-Content -LiteralPath $LogPath -Value $line -Encoding UTF8
    }
    catch {
        Write-Host ('[WARN] ログ書き込み失敗: ' + $_.Exception.Message)
    }
}

function Get-IdleSeconds {
    $ms = [PcIdleGuard.Native]::GetIdleMilliseconds()
    if ($ms -lt 0) { return -1.0 }
    return ([double]$ms / 1000.0)
}

# ---------------------------------------------------------------
# 警告音（失敗してもシャットダウン処理は止めない）
# ---------------------------------------------------------------
$script:player = $null          # SoundPlayer（音量は変えられない。フォールバック用）
$script:mediaPlayer = $null     # MediaPlayer（音量を指定できる）
$script:mediaPlayed = $false
$script:mediaFailed = $false

function Start-WarningSound {
    param([double]$Volume = 1.0)

    # 1) MediaPlayer（音量指定あり）
    if (-not $LegacySound -and -not $script:mediaFailed -and (Test-Path -LiteralPath $WarningSoundPath)) {
        try {
            if ($null -eq $script:mediaPlayer) {
                Add-Type -AssemblyName PresentationCore
                $script:mediaPlayer = New-Object System.Windows.Media.MediaPlayer
                $script:mediaPlayer.Open((New-Object System.Uri($WarningSoundPath)))
            }
            $script:mediaPlayer.Volume = $Volume
            if ($script:mediaPlayed) { $script:mediaPlayer.Position = [TimeSpan]::Zero }
            $script:mediaPlayer.Play()
            $script:mediaPlayed = $true
            return
        }
        catch {
            Write-Log WARN ('MediaPlayer での再生に失敗。音量調整なしの再生に切り替えます: ' + $_.Exception.Message)
            $script:mediaFailed = $true
        }
    }

    # 2) フォールバック: SoundPlayer（音量は変えられない）
    try {
        if ($null -eq $script:player -and (Test-Path -LiteralPath $WarningSoundPath)) {
            $script:player = New-Object System.Media.SoundPlayer $WarningSoundPath
            $script:player.Load()
        }
        if ($null -ne $script:player) { $script:player.Play() }
        else { [System.Media.SystemSounds]::Hand.Play() }
    }
    catch {
        Write-Log WARN ('警告音の再生に失敗: ' + $_.Exception.Message)
        try { [System.Media.SystemSounds]::Hand.Play() } catch { }
    }
}

function Stop-WarningSound {
    try { if ($null -ne $script:mediaPlayer) { $script:mediaPlayer.Stop() } } catch { }
    try { if ($null -ne $script:player) { $script:player.Stop() } } catch { }
}

# ---------------------------------------------------------------
# shutdown.exe
# ---------------------------------------------------------------
function Invoke-Shutdown {
    try {
        $arg = '/s /t {0} /c "PC idle guard: automatic shutdown"' -f $FinalCountdownSeconds
        $p = Start-Process -FilePath 'shutdown.exe' -ArgumentList $arg -Wait -PassThru -WindowStyle Hidden
        if ($p.ExitCode -eq 0) { return $true }
        Write-Log ERROR ('shutdown.exe が失敗: exit={0}' -f $p.ExitCode)
        return $false
    }
    catch {
        Write-Log ERROR ('shutdown.exe の起動に失敗: ' + $_.Exception.Message)
        return $false
    }
}

function Stop-PendingShutdown {
    try {
        $p = Start-Process -FilePath 'shutdown.exe' -ArgumentList '/a' -Wait -PassThru -WindowStyle Hidden
        Write-Log INFO ('shutdown /a を実行（exit={0}）' -f $p.ExitCode)
    }
    catch {
        Write-Log ERROR ('shutdown /a に失敗: ' + $_.Exception.Message)
    }
}

# ---------------------------------------------------------------
# XSOverlay 通知 / 状態ファイル（失敗しても本処理は止めない）
# ---------------------------------------------------------------
$script:xsoNextTry = [DateTime]::MinValue
$script:xsoFailLogged = $false

function Send-XsoNotification {
    param(
        [string]$Title,
        [string]$Content,
        [double]$Timeout = 6.0,
        [string]$Audio = 'warning',
        [double]$Volume = -1.0
    )
    if ($NoXso) { return }
    $vol = $Volume
    if ($vol -lt 0) { $vol = $SoundVolume }
    if ([DateTime]::Now -lt $script:xsoNextTry) { return }
    $ws = $null
    try {
        $ws = New-Object System.Net.WebSockets.ClientWebSocket
        $uri = New-Object System.Uri(('ws://localhost:{0}/?client=PcIdleGuard' -f $XsoPort))
        $cts = New-Object System.Threading.CancellationTokenSource
        $cts.CancelAfter(3000)
        [void]$ws.ConnectAsync($uri, $cts.Token).GetAwaiter().GetResult()
        $payload = @{ title = $Title; content = $Content; timeout = $Timeout; volume = $vol; audioPath = $Audio; sourceApp = 'PcIdleGuard' } | ConvertTo-Json -Compress
        $msg = [ordered]@{ sender = 'PcIdleGuard'; target = 'xsoverlay'; command = 'SendNotification'; jsonData = $payload; rawData = $null } | ConvertTo-Json -Compress
        $bytes = [System.Text.Encoding]::UTF8.GetBytes($msg)
        $seg = New-Object 'System.ArraySegment[byte]' -ArgumentList (, $bytes)
        [void]$ws.SendAsync($seg, [System.Net.WebSockets.WebSocketMessageType]::Text, $true, $cts.Token).GetAwaiter().GetResult()
        Start-Sleep -Milliseconds 300
        if ($script:xsoFailLogged) {
            Write-Log INFO 'XSOverlay に接続できました。'
            $script:xsoFailLogged = $false
        }
        Write-Log INFO ('XSOverlay 通知を送信: ' + $Title)
    }
    catch {
        $script:xsoNextTry = [DateTime]::Now.AddSeconds(30)
        if (-not $script:xsoFailLogged) {
            Write-Log WARN ('XSOverlay 通知に失敗（未起動の可能性。無視して続行）: ' + $_.Exception.Message)
            $script:xsoFailLogged = $true
        }
    }
    finally {
        if ($null -ne $ws) { try { $ws.Abort(); $ws.Dispose() } catch { } }
    }
}

function Write-StateFile {
    param([string]$State, [double]$RemainingSeconds)
    try {
        $obj = [ordered]@{
            state            = $State
            remainingSeconds = [int][Math]::Round($RemainingSeconds)
            armed            = [bool]$armed
            updated          = (Get-Date).ToString('o')
        }
        ($obj | ConvertTo-Json -Compress) | Set-Content -LiteralPath $StateFilePath -Encoding UTF8
    }
    catch { }
}

# ---------------------------------------------------------------
# 二重起動防止 / キャンセル用イベント（ログオンセッション単位）
# ---------------------------------------------------------------
$createdNew = $false
$mutex = New-Object System.Threading.Mutex($true, 'Local\PcIdleGuard.IdleMonitor', [ref]$createdNew)
if (-not $createdNew) {
    Write-Host '既に起動しています。終了します。'
    exit 1
}
$cancelEvent = New-Object System.Threading.EventWaitHandle($false, [System.Threading.EventResetMode]::AutoReset, 'Local\PcIdleGuard.Cancel')
$stopEvent = New-Object System.Threading.EventWaitHandle($false, [System.Threading.EventResetMode]::ManualReset, 'Local\PcIdleGuard.Stop')

# ---------------------------------------------------------------
# メイン
# ---------------------------------------------------------------
$state = 'Watching'   # Watching | MonitorOff | Warning | ShuttingDown | TestShutdownReached | ShutdownStalled
$armed = $false
$offset = 0.0         # 実効アイドル = 実アイドル - offset
$prevIdle = 0.0
$sw = [System.Diagnostics.Stopwatch]::StartNew()
$startAt = 0.0
$lastTick = 0.0
$lastBeat = 0.0
$warnStartedAt = 0.0
$lastSound = -9999.0
$shutdownStartedAt = 0.0
$lastWrittenState = ''
$lastXsoNotify = -9999.0

try {
    Write-Log INFO ('起動: Phase 4-1 / MonitorOff={0}s Warn={1}s Shutdown={2}s FinalCountdown={3}s DryRun={4}' -f `
            $MonitorOffSeconds, $WarnSeconds, $ShutdownSeconds, $FinalCountdownSeconds, [bool]$DryRun)

    Write-Log INFO ('警告音量: 通常={0:P0} / 最終カウントダウン={1:P0} / 旧方式={2}' -f $SoundVolume, $FinalSoundVolume, [bool]$LegacySound)
    if ($configLoaded) { Write-Log INFO ('設定ファイル: ' + $ConfigPath) }
    else { Write-Log INFO '設定ファイルなし（既定値と引数を使用）' }

    # --- 本番シャットダウンの許可判定（二重ロック + 警告時間の下限） ---
    if ($EnableShutdown) {
        $flagFile = Join-Path $scriptDir 'shutdown.enabled'
        if (-not (Test-Path -LiteralPath $flagFile)) {
            Write-Log WARN ('-EnableShutdown が指定されましたが {0} がありません。テストモードで動作します。' -f $flagFile)
        }
        elseif (($ShutdownSeconds - $WarnSeconds) -lt 300) {
            Write-Log WARN '警告時間が 300 秒未満のため本番モードを拒否します。テストモードで動作します。'
        }
        else {
            $armed = $true
        }
    }
    if ($armed) {
        Write-Log WARN '*** 本番モード: 条件到達時に shutdown.exe /s を実行します（/f なし）***'
    }
    else {
        Write-Log INFO 'テストモード: シャットダウン条件に到達してもログのみで、実際には実行しません。'
    }

    Write-StateFile 'Watching' 0
    $lastWrittenState = 'Watching'

    # --- 起動時点のアイドルは 0 として扱う（起動直後のシャットダウン防止） ---
    $idle0 = Get-IdleSeconds
    if ($idle0 -gt 0) {
        $offset = $idle0
        $prevIdle = $idle0
        Write-Log INFO ('起動時点のアイドル {0:N0} 秒は 0 として扱います。' -f $idle0)
    }

    while ($true) {
        Start-Sleep -Seconds $PollSeconds

        # 停止要求（Stop-IdleMonitor.ps1）。正常終了するので、タスクの再起動対象にならない
        if ($stopEvent.WaitOne(0)) {
            Write-Log INFO '停止要求を受信。終了します。'
            break
        }

        $now = $sw.Elapsed.TotalSeconds
        $elapsed = $now - $lastTick
        $lastTick = $now

        $idle = Get-IdleSeconds
        if ($idle -lt 0) {
            Write-Log WARN 'アイドル時間の取得に失敗。今回の判定をスキップします。'
            continue
        }

        # --- リセット判定（入力 or キャンセル要求） ---
        $resetReason = ''
        $inputDetected = ($idle -lt $prevIdle)
        if ($cancelEvent.WaitOne(0)) { $resetReason = 'cancel' }
        elseif ($inputDetected) { $resetReason = 'input' }

        if ($resetReason -ne '') {
            if ($resetReason -eq 'input') { $offset = 0.0 } else { $offset = $idle }
            if ($state -eq 'ShuttingDown' -and $armed) { Stop-PendingShutdown }
            Stop-WarningSound
            if ($state -ne 'Watching' -or $resetReason -eq 'cancel' -or $prevIdle -ge 5.0) {
                if ($resetReason -eq 'input') {
                    Write-Log INFO ('入力を検出（直前のアイドル {0:N0} 秒）。カウントをリセット。' -f $prevIdle)
                }
                else {
                    $inText = 'なし'
                    if ($inputDetected) { $inText = 'あり' }
                    Write-Log INFO ('キャンセル要求を受信（同時のWindows入力: {0}）。カウントをリセット。' -f $inText)
                }
            }
            if ($state -ne 'Watching') {
                Write-Log INFO ('状態: {0} -> Watching' -f $state)
            }
            $state = 'Watching'
        }
        else {
            # 実経過より大きくアイドルが増えた場合（スリープ復帰など）は、増加を実経過分に抑える
            $delta = $idle - $prevIdle
            if ($delta -gt ($elapsed + 5.0)) {
                $offset += ($delta - $elapsed)
                Write-Log WARN ('アイドル時間が不自然に増加（+{0:N1}s / 実経過 {1:N1}s）。増加を実経過分に補正。' -f $delta, $elapsed)
            }
        }
        $prevIdle = $idle
        $eff = [Math]::Max(0.0, $idle - $offset)

        if (($now - $startAt) -lt $StartupGraceSeconds) { continue }

        # --- Watching -> MonitorOff ---
        if ($state -eq 'Watching' -and $eff -ge $MonitorOffSeconds) {
            if ($DryRun) {
                Write-Log INFO ('[DryRun] モニターOFF条件に到達（実効idle={0:N0}s）。実際には消しません。' -f $eff)
            }
            elseif ([PcIdleGuard.Native]::MonitorOff()) {
                Write-Log INFO ('モニターOFFを送信（実効idle={0:N0}s）' -f $eff)
            }
            else {
                Write-Log ERROR 'モニターOFFの送信に失敗または応答なし。'
            }
            $state = 'MonitorOff'
            Write-Log INFO '状態: Watching -> MonitorOff'
        }

        # --- (Watching|MonitorOff) -> Warning ---
        if (($state -eq 'Watching' -or $state -eq 'MonitorOff') -and $eff -ge $WarnSeconds) {
            Write-Log WARN ('状態: {0} -> Warning（警告開始。あと約 {1:N0} 秒でシャットダウン条件）' -f $state, ($ShutdownSeconds - $eff))
            $state = 'Warning'
            $warnStartedAt = $now
            $lastSound = -9999.0
            $lastXsoNotify = -9999.0
        }

        # --- 警告音（Warning / ShuttingDown 中） ---
        if ($state -eq 'Warning' -or $state -eq 'ShuttingDown') {
            if (($now - $lastSound) -ge $SoundIntervalSeconds) {
                if ($state -eq 'ShuttingDown') { Start-WarningSound $FinalSoundVolume }
                else { Start-WarningSound $SoundVolume }
                $lastSound = $now
            }
        }
        if ($state -eq 'Warning' -and ($now - $lastXsoNotify) -ge $XsoNotifyIntervalSeconds) {
            $lastXsoNotify = $now
            $remainW = [Math]::Max(0.0, $ShutdownSeconds - $eff)
            if ($remainW -ge 90) { $remainText = ('約{0:N0}分' -f [Math]::Ceiling($remainW / 60.0)) }
            else { $remainText = ('約{0:N0}秒' -f $remainW) }
            Send-XsoNotification '<b>PCの自動シャットダウン警告</b>' ("PCが一定時間操作されていないため、{0}後にシャットダウンします。`nキャンセルするには、デスクトップのオーバーレイにレーザーを向けて動かすか、PCを操作してください。" -f $remainText) 8.0 'warning'
        }

        # --- Warning -> ShuttingDown / TestShutdownReached ---
        if ($state -eq 'Warning') {
            $warnElapsed = $now - $warnStartedAt
            $minWarn = $ShutdownSeconds - $WarnSeconds - 2
            # 実効アイドル条件 と 実際に警告が続いた時間 の両方を要求
            if ($eff -ge $ShutdownSeconds -and $warnElapsed -ge $minWarn) {
                # 直前の再確認: 入力があれば次のループでリセット処理に任せる
                $idle2 = Get-IdleSeconds
                if ($idle2 -ge 0 -and $idle2 -lt $idle) { continue }

                if ($armed) {
                    Write-Log WARN ('シャットダウン条件に到達。shutdown.exe /s /t {0} を実行します。' -f $FinalCountdownSeconds)
                    if (Invoke-Shutdown) {
                        $state = 'ShuttingDown'
                        $shutdownStartedAt = $now
                        $lastSound = -9999.0
                        Send-XsoNotification '<b>まもなくシャットダウンします</b>' ("あと約{0}秒でシャットダウンします。`n今すぐキャンセルするには、デスクトップのオーバーレイにレーザーを向けて動かすか、PCを操作してください。" -f $FinalCountdownSeconds) 10.0 'error' $FinalSoundVolume
                        Write-Log WARN '状態: Warning -> ShuttingDown（入力またはキャンセルで中止できます）'
                    }
                    else {
                        $state = 'ShutdownStalled'
                        Stop-WarningSound
                        Write-Log ERROR '状態: Warning -> ShutdownStalled（入力でリセットされるまで再試行しません）'
                    }
                }
                else {
                    Write-Log WARN ('[TEST] シャットダウン条件に到達。最終カウントダウン({0}秒)を模擬します（実際には実行しません）' -f $FinalCountdownSeconds)
                    Send-XsoNotification '<b>[テスト] まもなくシャットダウン（模擬）</b>' ("テストモードのため、実際にはシャットダウンしません。`nあと約{0}秒の模擬カウントダウンです。" -f $FinalCountdownSeconds) 10.0 'error' $FinalSoundVolume
                    $state = 'ShuttingDown'
                    $shutdownStartedAt = $now
                    $lastSound = -9999.0
                    Write-Log INFO '状態: Warning -> ShuttingDown（テスト: 模擬カウントダウン。入力でリセット）'
                }
            }
        }
        elseif ($state -eq 'ShuttingDown') {
            $sdElapsed = $now - $shutdownStartedAt
            if (-not $armed) {
                if ($sdElapsed -ge $FinalCountdownSeconds) {
                    Write-Log WARN '[TEST] 模擬カウントダウン終了。本番ならここでシャットダウンされます（テストモードのため実行しません）'
                    $state = 'TestShutdownReached'
                    Stop-WarningSound
                    Write-Log INFO '状態: ShuttingDown -> TestShutdownReached（入力でリセット）'
                }
            }
            elseif ($sdElapsed -gt ($FinalCountdownSeconds + 60)) {
                Write-Log WARN 'shutdown 開始から想定時間を超えても終了していません（アプリが阻止している可能性）。'
                $state = 'ShutdownStalled'
                Stop-WarningSound
            }
        }

        # --- 状態ファイル（キャンセルウィンドウ用） ---
        if ($state -ne $lastWrittenState -or $state -eq 'Warning' -or $state -eq 'ShuttingDown') {
            if ($state -eq 'ShuttingDown') { $remainS = $FinalCountdownSeconds - ($now - $shutdownStartedAt) }
            else { $remainS = $ShutdownSeconds - $eff }
            Write-StateFile $state ([Math]::Max(0.0, $remainS))
            $lastWrittenState = $state
        }

        # --- ハートビート ---
        if (($now - $lastBeat) -ge $HeartbeatSeconds) {
            $lastBeat = $now
            if ($state -eq 'Warning') {
                Write-Log INFO ('状態=Warning idle={0:N0}s 実効={1:N0}s シャットダウン条件まで {2:N0}s' -f $idle, $eff, [Math]::Max(0.0, $ShutdownSeconds - $eff))
            }
            else {
                Write-Log INFO ('状態={0} idle={1:N0}s 実効={2:N0}s' -f $state, $idle, $eff)
            }
        }
    }
}
finally {
    # 中断時は予約済みのシャットダウンを必ず取り消す（安全側）
    if ($state -eq 'ShuttingDown' -and $armed) { Stop-PendingShutdown }
    Stop-WarningSound
    Write-StateFile 'Stopped' 0
    Write-Log INFO '停止'
    try { $cancelEvent.Dispose() } catch { }
    try { $stopEvent.Dispose() } catch { }
    try { $mutex.ReleaseMutex(); $mutex.Dispose() } catch { }
}
