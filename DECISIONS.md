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

## 4. 開発と配布のライフサイクル分離・TestFlight 自動配布設計

- **決定**:
  1. **ブランチ・イベント別の厳格なライフサイクル分離**:
     - Pull Request および `develop` への push は `.github/workflows/ci.yml`（`scripts/verify.sh`）によるビルド・設定検証・単体テスト専用とし、App Store Connect 認証情報へのアクセス自体を持たせずアップロードを禁止する。
     - `release` ブランチへの push のみで TestFlight 内部配布（`--mode internal`、`testFlightInternalTestingOnly = true`）を実行する。
     - GitHub Release（`published`、非プレリリース）公開時は、`release` ブランチ上のコミットであることを検証した上で外部テスト準備ビルド（`--mode external-prep`、`testFlightInternalTestingOnly = false`）を App Store Connect に登録する。外部テスターグループ配信・ベータApp審査提出・App Store公開は App Store Connect 上の明示的な手動操作に限定する。
     - 手動実行（`workflow_dispatch` およびローカル `scripts/testflight.sh`）のデフォルトは `dry-run` とし、実配布は `release` ブランチのみ許可する。
  2. **ローカル完結かつ責務分離されたスクリプト構成**:
     - `scripts/lib.sh`（共通処理）、`scripts/verify.sh`（設定整合性検証・シェルスクリプト構文検査・単体テスト・署名なしビルド）、`scripts/archive.sh`（採番・アーカイブ生成・成果物検査）、`scripts/distribute.sh`（ブランチ制約・認証厳格検査・重複防止・署名・アップロード）、`scripts/invite.sh`（App Store Connect API によるテスター招待・再送）、`scripts/testflight.sh`（オーケストレータ）に分離し、GitHub Actions はこれらを薄く呼び出すのみとする。
  3. **認証情報不足時のフェイルファスト**:
     - 配布モード時に `APPLE_TEAM_ID` や App Store Connect 認証情報が未設定・不正な場合、`dry-run` へフォールバックせずビルド前に非ゼロ終了コードで即座に失敗させる。
  4. **決定論的ビルド番号と二重配布防止**:
     - コミット数と配布チャネルに基づく決定論的ビルド番号（`<commit数>.1`＝内部配布、`<commit数>.2`＝外部テスト準備）を `CURRENT_PROJECT_VERSION` に注入し、`ExportOptions.plist` の `manageAppVersionAndBuildNumber = false` と組み合わせることで勝手な再採番による重複アップロードを防ぐ。さらに API キー利用時はビルド前に App Store Connect API（`/v1/builds`）を照会し、ローカル実行時も `.build/upload-ledger.tsv` で重複配布を防止する。
  5. **`swift test` と Xcode（`AppleProductTypes`）の両立および `Package.swift` 整合性維持**:
     - 標準の SwiftPM CLI（`swift test`）の `ManifestAPI` には Xcode 専用の `AppleProductTypes` モジュールが含まれないため、`Package.swift` を `#if canImport(AppleProductTypes)` で分岐し、Xcode / `xcodebuild` 時は `.iOSApplication`、SwiftPM CLI 時は `Assets.xcassets` を除外した `App` ターゲット＋`AppTests` ターゲットとして解決させる。あわせて `Sources/App.swift` の UIKit / `AVAudioSession` 依存部を `#if canImport(UIKit)` で分離し、ポート選択純粋ロジック（`Audio.selectPortIndex`）を macOS 上の `swift test` で直接単体テスト可能にする。
     - Xcode GUI 操作による `Package.swift` 上書きで `#if canImport(AppleProductTypes)`・`appIcon`・`additionalInfoPlistContentFilePath`・`purposeString` が欠落していないかを `scripts/verify.sh` で毎回自動検査し、Xcode が自動生成する `.swiftpm/` 配下のメタデータ（サムネイル・標準スキーム等）は `.gitignore` の `/.swiftpm/` で一括除外する。
  6. **GitHub Actions の実行コスト配慮と CI 基盤の選定指針**:
     - ドキュメント変更（`**.md`）の除外、PR / `develop` での `cancel-in-progress: true` と `fetch-depth: 1`、配布前の高速プリフライト検証、アーカイブ時の重複 iOS ビルド省略により macOS ランナー消費時間を最小化する。
     - 本プロジェクトは最新 SDK（`iOS 26.0` / `Swift 6.3` / Xcode 27）を使用し開発環境もローカル Mac（Disco）上にあるため、GitHub Actions ホストランナーの Xcode 対応遅延や macOS 課金単価（Linux の10倍）を踏まえると、実運用上は「ローカルの `./scripts/testflight.sh` 直接実行（または Xcode Cloud の併用）」が最も簡潔・低コストであり、GitHub Actions ワークフローはオプションの自動化レイヤーとして位置付ける。
  7. **TestFlight テスター招待の CLI 対応と安全境界（`scripts/invite.sh`）**:
     - `xcodebuild`（Xcode のサインイン済み Apple ID セッション）はビルドアップロード専用でありテスター管理 API を持たないため、CLI からの TestFlight 招待は App Store Connect REST API（`ASC_KEY_ID` / `ASC_ISSUER_ID` / `.p8` 必須）を用いる `scripts/invite.sh`（および `./scripts/testflight.sh invite`）として実装する。
     - デフォルトの `--channel auto` では対象メールアドレスが既存の App Store Connect チームユーザー（Account Holder 等）である場合のみ即座に内部テストグループ（`isInternalGroup = true`, `hasAccessToAllBuilds = true`）へ紐付けて `betaTesterInvitations` を送信し、未登録アドレスに対して勝手にチーム権限付与（`userInvitations`）や外部グループ登録を行わず、`--invite-asc-user`（`Display` 限定の `DEVELOPER` 権限付与）または `--channel external` の明示指定を要求する。また外部チャネル指定時も Beta App Review への自動提出は一切行わない。
     - ドキュメント・スクリプト・テストコード内に実在の個人メールアドレス（Apple ID 等）を記載することを禁止し、コマンド例等には RFC 2606 予約済みダミードメイン（`tester@example.com` 等）を使用する（`scripts/verify.sh` で自動検査）。
