# Display

UVC（USB Video Class）対応のHDMIキャプチャデバイスからの映像・音声を取り込み、iPad（およびMac Catalyst）を外部HDMIディスプレイとして利用するためのSwift Playgrounds App（`.swiftpm`）プロジェクトです。

## 主な仕様

- **映像プレビュー**: `AVCaptureSession` と `AVCaptureVideoPreviewLayer` による低負荷なハードウェア直結プレビュー表示。
- **HDMI音声パススルー**: 選択中のUVCデバイスに付属するUSBオーディオ入力（`AVAudioSession.Port.usbAudio`）が有効なオーディオレート信号（`sampleRate > 0` かつ `channelCount > 0`）を持つ場合、`AVAudioEngine`（`inputNode` → `mainMixerNode` → `outputNode`）でスピーカへ直接出力。
- **マイク等の完全除外**: 内蔵マイク（`.builtInMic`）・ヘッドセットマイク（`.headsetMic`）・Bluetooth HFP・ライン入力など、UVC付属USBオーディオ以外の音声入力は一切使用しません。
- **シンプルな操作系**: 起動時に映像デバイスを選択するとフルスクリーン表示となり、画面タップでデバイス選択画面に戻ります。オーディオ入力の手動選択UIは設けず、UVCデバイスに連動して自動選択・自動停止します。

## 構成

- `Package.swift` — Swift Playgrounds App マニフェスト（iPadOS 26.0 / Mac Catalyst 26.0, Swift 6）
- `Info.plist` — 追加プロパティリスト（輸出コンプライアンス `ITSAppUsesNonExemptEncryption = false`、Mac Catalyst 外部UVC検出 `NSCameraUseExternalDeviceType = true`）
- `Sources/App.swift` — アプリ本体（`App`, `View`, `Selector`, `Audio`, `ViewRepresentable`）
- `Sources/Assets.xcassets` — TestFlight / App Store Connect 対応の透過なし 1024×1024 `AppIcon`
- `Tests/Tests.swift` — UVCオーディオ入力ポート自動選択・マイク除外ロジックの単体テスト
- `scripts/testflight.sh` — ビルド番号自動採番・アーカイブ・自動署名・TestFlightアップロード一括スクリプト
- `.github/workflows/testflight.yml` — push / Release / 手動実行で TestFlight を自動更新する GitHub Actions ワークフロー
- `DECISIONS.md` — アーキテクチャおよび設計上の意思決定記録

## TestFlight 自動デプロイ・配布手順

### 初回のみの準備（App Store Connect）
1. **App Store Connect**（「App」→「＋」→「新規App」）で、作成済みの Bundle ID `tools.ars.display` のアプリレコードを作成します。
2. アップロード後の配信まで完全自動化するため、App Store Connect の **TestFlight > 内部テスト** でグループを作成し、**「ビルドの自動配布を有効にする（Enable automatic distribution）」** をオンにします（`Info.plist` に `ITSAppUsesNonExemptEncryption = false` 設定済みのため、輸出コンプライアンス回答も自動でスキップされます）。
3. CI や完全ヘッドレス実行を行う場合は、App Store Connect の **ユーザとアクセス > 統合 > App Store Connect API（チームキー）** から **App Manager**（または **Admin**）権限の API キー（`.p8`）を1つ発行し、`Issuer ID`・`Key ID`・`.p8` ファイルを控えます。

---

### 方法A: ワンコマンド自動更新（ローカルMac）
`scripts/testflight.sh` は UTC タイムスタンプ（`YYYYMMDDHHMMSS`）で `CFBundleVersion` を自動採番し、クローン先ディレクトリ名が `.swiftpm` で終わらない場合も自動ステージングしてアーカイブ〜TestFlightアップロードまで完結します（`Package.swift` の `bundleVersion` 手動変更は不要です）。

リポジトリ直下に `.env.local`（Git管理外）を作成しておくと、次回以降は `./scripts/testflight.sh` だけで更新できます：

```sh
cat << 'EOF' > .env.local
APPLE_TEAM_ID=YOUR_10_CHAR_TEAM_ID
# Xcode に Apple ID サインイン済みなら以下3つは省略可能（設定すれば完全ヘッドレス実行）
ASC_KEY_ID=YOUR_KEY_ID
ASC_ISSUER_ID=YOUR_ISSUER_ID
ASC_KEY_PATH=/path/to/AuthKey_YOUR_KEY_ID.p8
EOF

# iPadOS版をビルドしてTestFlightへ自動アップロード
./scripts/testflight.sh

# Mac Catalyst版もまとめてアップロードする場合
./scripts/testflight.sh --platform all

# アップロードせずアーカイブ生成・Info.plist検証のみ行う場合
./scripts/testflight.sh --dry-run
```

---

### 方法B: GitHub Actions で push 時に自動更新
`.github/workflows/testflight.yml` により、`develop` / `main` へのコード push・GitHub Release 公開・Actions 画面からの手動実行（`workflow_dispatch`）で自動的に TestFlight へアップロードされます。

1. GitHub リポジトリの **Settings > Secrets and variables > Actions > Secrets** に以下4件を登録します（`.p12` 証明書やプロビジョニングプロファイルの登録は不要です）：
   - `APPLE_TEAM_ID`: 10桁の Apple Developer Team ID
   - `ASC_KEY_ID`: App Store Connect API の Key ID
   - `ASC_ISSUER_ID`: App Store Connect API の Issuer ID
   - `ASC_KEY_P8`: `AuthKey_<KEY_ID>.p8` の中身そのまま（または base64 文字列）
2. **Xcode 27 ランナーに関する設定**:
   - 本プロジェクトは `iOS 26.0` / `Swift 6.3`（Xcode 27以降）を対象としています。GitHub 標準の `macos-latest` が該当 Xcode バージョンに未対応の間は、Xcode 27 をインストールした手元の Mac を GitHub Actions の Self-hosted Runner として登録し、Repository Variables（**Variables** タブ）に `TESTFLIGHT_RUNNER=self-hosted`（必要に応じて `XCODE_DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer`）を設定してください。

---

### 方法C: Xcode GUI から手動アップロード
1. Xcode で `Display.swiftpm` を開き、**Signing & Capabilities** で Team を選択します。
2. ビルド先を **Any iOS Device (arm64)** に設定し、**Product > Archive** → Organizer の **Distribute App** → **TestFlight & App Store** → **Upload** を実行します。
