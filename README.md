# Neochikenchier

> [!IMPORTANT]
> 本リポジトリは製作途中で、まだ未完成です。
>
> 利用の際は自己責任でお願いします。

最後のキーボード/マウス入力から一定時間たつと、モニターを消し、警告し、（本番モードのみ）シャットダウンします。
Windows 11 / Windows PowerShell 5.1 向け。スリープ・休止状態には移行しません。

## タイムライン（既定）

| 最後の入力から | 動作 |
|---|---|
| 15分 | モニターOFF |
| 70分 | 警告開始（PCの警告音 + XSOverlay通知）。5分間 |
| 75分 | シャットダウン条件に到達 |

- **既定はテストモード**です。75分に到達すると、最終カウントダウン（30秒）を**模擬**し（音量アップ・通知あり）、その後ログに `[TEST]` が出るだけで、何も実行しません。
- 警告中・最終カウントダウン中に入力があれば、すべてリセットされます。

## ファイル

| ファイル | 役割 |
|---|---|
| `IdleMonitor.ps1` | 本体 |
| `config.json` | 時間などの設定（分単位）。優先順位: 起動引数 > config.json > 既定値 |
| `Install-AutoStart.ps1` | ログオン時の自動起動を登録/削除（`-Uninstall`） |
| `Stop-IdleGuard.ps1` | 安全に停止（`-Disable` で自動起動も無効化） |
| `CancelIdle.ps1` | 入力なしでアイドルをリセット（キャンセル通知） |
| `CancelWindow.ps1` | 大きなキャンセルボタンのウィンドウ（任意。XSOverlayでキャプチャして使う） |
| `XsoProbe.ps1` | XSOverlay のキャプチャ確認用（リポジトリ直下） |
| `tools/` | 調査・検証用（`IdleProbe` / `IdleCulprit` / `OverlayVisibilityTest` / `SoundTest`） |

ログ: `logs\idle-monitor.log`（5MBで1世代退避） / 状態: `state.json`

## 基本操作

```powershell
# テスト実行（短い時間・モニターも消さない）
powershell -ExecutionPolicy Bypass -File .\IdleMonitor.ps1 -MonitorOffSeconds 20 -WarnSeconds 40 -ShutdownSeconds 70 -DryRun

# 自動起動の登録 / 削除
powershell -ExecutionPolicy Bypass -File .\Install-AutoStart.ps1
powershell -ExecutionPolicy Bypass -File .\Install-AutoStart.ps1 -Uninstall

# 停止
powershell -ExecutionPolicy Bypass -File .\Stop-IdleGuard.ps1
powershell -ExecutionPolicy Bypass -File .\Stop-IdleGuard.ps1 -Disable   # 自動起動も止める
```

## config.json

| キー | 既定 | 意味 |
|---|---|---|
| `monitorOffMinutes` | 15 | 最後の入力からモニターOFFまで |
| `shutdownAfterMonitorOffMinutes` | 60 | モニターOFFからシャットダウンまで |
| `warningMinutes` | 5 | シャットダウンの何分前から警告 |
| `finalCountdownSeconds` | 30 | `shutdown /t` の猶予（この間も入力で取り消せる） |
| `soundIntervalSeconds` | 20 | 警告音の間隔 |
| `soundVolume` | 0.67 | 通常の警告音量（0〜1。システム音量に対する割合） |
| `finalSoundVolume` | 1.0 | 最終カウントダウン中（最後の30秒）の音量。既定は通常より約50%大きい |
| `legacySound` | false | true にすると音量調整なしの旧方式で鳴らす（音が出ない場合の切り替え用） |
| `warningSoundPath` | 空 | 空なら `C:\Windows\Media\Alarm01.wav` |
| `xsoEnabled` | true | XSOverlayへ通知するか（未起動でも本体は動く） |
| `xsoPort` / `xsoNotifyIntervalSeconds` | 42070 / 60 | ポート / 再通知間隔 |

設定が壊れている・時間の関係がおかしい場合は、起動せずログにエラーを残して終了します。

## キャンセル方法

1. **キーボード/マウス操作**（VR内では、XSOverlayのデスクトップオーバーレイを**レーザーでクリック**）
2. `CancelWindow.ps1` のボタン（任意）
3. `CancelIdle.ps1` の実行

レーザーを向けて動かすだけでは反応しません（誤キャンセル防止のためクリックが必要）。

## 本番モード（実際にシャットダウンする）の有効化

次の**すべて**が必要です（二重ロック）。どれかが欠けるとテストモードで動きます。

1. 起動引数 `-EnableShutdown`（自動起動なら `Install-AutoStart.ps1 -EnableShutdown` で再登録）
2. `IdleMonitor.ps1` と同じフォルダに空ファイル `shutdown.enabled`
3. 警告時間（シャットダウン − 警告開始）が300秒以上

`config.json` からは有効にできません。
本番を解除するには `shutdown.enabled` を削除し、`Stop-IdleGuard.ps1` で止めてから再起動します。

### 最初の本番テスト（約7分・作業を保存してから）

```powershell
New-Item .\shutdown.enabled -ItemType File
powershell -ExecutionPolicy Bypass -File .\IdleMonitor.ps1 -EnableShutdown -MonitorOffSeconds 60 -WarnSeconds 120 -ShutdownSeconds 420
```

1. 何も触らず待つ → 60秒でモニターOFF、120秒で警告、420秒で `shutdown /s /t 30` → シャットダウン
2. もう一度実行し、**警告中**にマウスを動かす → 警告が止まる
3. もう一度実行し、**最終カウントダウン中（420秒以降の30秒）**にマウスを動かす → `shutdown /a` で取り消される

## 既知の注意点

- **VRでコントローラーだけを使っている間は、アイドル時間が増え続けます。** 起きて遊んでいても、70分で警告が出ます（警告後の5分間に、レーザークリックで解除してください）。
- 入力デバイスによっては、マウス/キーボードとして入力を送り続けるものがあります（PowerA製コントローラーの余分なインターフェースが原因だった事例あり）。`tools\IdleProbe.ps1` で、無操作時に `idleMs` が増えるか確認できます。
- シャットダウンに `/f` は使いません。未保存のアプリがあると、画面OFFのまま確認待ちで止まる場合があります。
- 警告音の音量は、システム音量に対する割合です（100%を超えられません）。システム音量そのものは変更しません。
- 通知音は、PCの既定の音声デバイスから鳴ります（HMDに聞こえない設定なら、XSOverlay側の通知音が頼りです）。

## 検証状況

| 項目 | 状況 |
|---|---|
| アイドル検出、モニターOFF、入力でリセット | 確認済み |
| 警告音、XSOverlay通知、キャンセル（レーザークリック） | 確認済み |
| XSOverlay未起動時の動作 | 確認済み（エラーのみで続行） |
| 設定ファイル、ログオン時の自動起動 | 確認済み |
| 15分の本番値でのモニターOFF | 未確認 |
| 実際のシャットダウン（本番モード）と、カウントダウン中の取り消し | **未確認**（上の手順でテスト） |
| 75分の本番値 | 未確認 |
