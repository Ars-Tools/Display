# Architecture & Design Decisions

## 1. 映像と音声の分離による軽量・短コード構成

- **決定**: 映像は `AVCaptureSession` + `AVCaptureVideoPreviewLayer` のみで表示し、音声は `AVCaptureSession` に入れず `AVAudioSession` + `AVAudioEngine`（`inputNode` → `mainMixerNode`）で直接スピーカ出力へ接続する。
- **理由**:
  - iPadOS / Mac Catalyst には macOS 専用の `AVCaptureAudioPreviewOutput` が存在しないため、`AVCaptureSession` に音声入力を追加するだけではスピーカ出力されない。
  - `AVCaptureAudioDataOutput` と `AVSampleBufferRenderSynchronizer` 等による映像・音声同期パイプラインはバッファ処理負荷とコード量が増大する。
  - `AVAudioEngine` の `inputNode` から `mainMixerNode` への直結は CoreAudio グラフ内でサンプルレート変換（例: 96kHz/48kHz/44.1kHz）およびチャンネル変換（モノラル/ステレオ等）を完結でき、Swift 側のリアルタイムコールバック不要で最小限のコードと負荷で動作する。
  - `AVCaptureSession.automaticallyConfiguresApplicationAudioSession = false` を指定し、`AVCaptureSession` が勝手に内蔵マイク等へオーディオセッションを再構成することを防止する。

## 2. UVC付属USBオーディオ入力の自動選択とマイク等の厳格な除外

- **決定**:
  1. 選択された映像デバイスが外部UVCデバイスでない場合（内蔵カメラ等）はオーディオ処理を一切起動しない。
  2. `AVAudioSession` のカテゴリオプションには `.allowBluetoothHFP` を含めず（出力用の `.defaultToSpeaker`, `.allowBluetoothA2DP`, `.allowAirPlay` のみ）、Bluetoothマイクを入力候補に出さない。
  3. 入力ポート候補は `portType == .usbAudio` のみに限定し、`.builtInMic` / `.headsetMic` / `.lineIn` 等を完全に除外する。さらに `setPreferredInput` 適用後の `currentRoute.inputs` もすべて `.usbAudio` であることを検証し、一致しない場合は即座にエンジン停止・セッション非アクティブ化を行う。
  4. 複数のUSB機器や汎用UVC+UAC変換アダプタ（例: 映像側 `"USB Video"` / 音声側 `"USB Digital Audio"`）に対応するため、USBロケーションID・デバイス名・メーカー名の優先スコアで対応ポートを特定し、単一接続の汎用キャプチャデバイスもApple製ヘッドセットや単体USBマイクを除外した上で自動選択する。
  5. `inputNode.inputFormat(forBus: 0)` の `sampleRate > 0` かつ `channelCount > 0` を確認し、有効なHDMIオーディオレート信号があるときのみ `AVAudioEngine` を稼働させる。

## 3. TestFlight / App Store Connect 配布対応

- **決定**:
  - `Package.swift` に `bundleVersion: "1"` を明示し、プレースホルダアイコン（`.placeholder(icon: .tv)`）を `Sources/Assets.xcassets/AppIcon.appiconset` の透過なし 1024×1024 sRGB PNG（`appIcon: .asset("AppIcon")`）へ置き換える。
  - 外部テスター審査（Guideline 5.1.1）を通過できるよう、`.camera` / `.microphone` の `purposeString` にUVC HDMI映像表示・HDMI音声再生用途である旨を具体的に記載する。
  - `Info.plist`（`additionalInfoPlistContentFilePath`）を追加し、`ITSAppUsesNonExemptEncryption = false`（TestFlightアップロード毎の暗号化コンプライアンス確認省略）および `NSCameraUseExternalDeviceType = true`（Mac Catalystでの外部UVCデバイス認識）を設定する。
  - `teamIdentifier` はリポジトリに個人/組織固有IDをハードコードせず、Xcode の Signing 設定または `DEVELOPMENT_TEAM` 引数で注入できる構成とする。

## 4. TestFlight 自動ビルド・自動アップロード構成

- **決定**:
  - `scripts/testflight.sh` と `.github/workflows/testflight.yml` を追加し、ローカルのワンコマンド実行および GitHub Actions（`develop`/`main` へのコード push・Release・手動実行）から TestFlight への自動アップロードを行える構成とする。
- **理由と技術的検証結果**:
  - **`.swiftpm` ワークスペース拡張子制約への対応**: `AppleProductTypes` を使用するパッケージは、実ディレクトリ名が `.swiftpm` で終わらない場合（通常の `git clone` による `Display/` や Git worktree、シンボリックリンクを含む）に `xcodebuild` がワークスペースとして認識しない。そのため GitHub Actions では `actions/checkout` の `path: Display.swiftpm` を指定し、`scripts/testflight.sh` でも非 `.swiftpm` ディレクトリからの実行時は一時 `Display.swiftpm` 実ディレクトリへ自動ステージングする。
  - **ビルド番号の自動単調増加**: `Package.swift` は Swift Playgrounds により自動再生成されるため手動書き換えを避け、`xcodebuild archive` 実行時に UTC タイムスタンプ（`YYYYMMDDHHMMSS`）を `CURRENT_PROJECT_VERSION` として注入し、`ExportOptions.plist` の `manageAppVersionAndBuildNumber = true` と併用して重複エラーを防止する。
  - **証明書管理レスの Cloud-Managed 署名**: iOS ビルドでは `.camera` / `.microphone` が `Info.plist` キーのみで追加 Entitlement を要しないため、`archive` 時は `CODE_SIGNING_ALLOWED=NO` とし、`-exportArchive` 時に `signingStyle = automatic` + `-allowProvisioningUpdates`（および CI では App Store Connect API キー `-authenticationKey*`）で Cloud-Managed Distribution 証明書とプロビジョニングプロファイルを自動取得・署名してアップロードする。Mac Catalyst ビルド時は App Sandbox 等の `.xcent` 生成のため `archive` 時から自動署名を有効化する。
