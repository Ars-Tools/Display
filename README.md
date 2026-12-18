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
- `scripts/lib.sh` — スクリプト共通ヘルパー（`.env.local` 読込・ブランチ判定・ビルド番号採番・`.swiftpm` ステージング）
- `scripts/verify.sh` — 設定整合性検査（`Package.swift` / `Info.plist` / `AppIcon`）・単体テスト実行・署名なし iOS ビルド検証
- `scripts/archive.sh` — ビルド番号注入・Release `.xcarchive` 生成・生成物メタデータ検査
- `scripts/distribute.sh` — `release` ブランチ制約・認証情報厳格検証・重複防止・Cloud-Managed 署名・TestFlight アップロード
- `scripts/invite.sh` — App Store Connect API による TestFlight テスター招待・再送（内部／外部グループ管理・審査自動提出なし）
- `scripts/testflight.sh` — ローカル／CI 共通の統合オーケストレータ（デフォルトは `--mode dry-run`、`invite` サブコマンド対応）
- `.github/workflows/ci.yml` — Pull Request / `develop` push 用のビルド・単体テスト専用ワークフロー（アップロード禁止）
- `.github/workflows/testflight.yml` — `release` push / GitHub Release 公開 / 手動実行用のリリースワークフロー
- `DECISIONS.md` — アーキテクチャおよび設計上の意思決定記録

## 開発・配布のブランチ運用フロー

日常的な開発検証と App Store Connect（TestFlight）への配布ライフサイクルを明確に分離しています。

1. **日常開発（Disco タスクスレッド → `develop`）**
   - タスクスレッドで実装し、`/complete` で `develop` にマージして push します。
   - Pull Request および `develop` への push では `.github/workflows/ci.yml`（`./scripts/verify.sh`）が**ビルド・設定検査・単体テストのみ**を実行し、App Store Connect へのアップロードは行いません。
2. **TestFlight 内部配布（`develop` → `release` へ push）**
   - 配布したいタイミングで `develop` を `release` ブランチへマージ（fast-forward）して push します。
   - `.github/workflows/testflight.yml`（`./scripts/testflight.sh --mode internal`）が検証・自動採番（`<コミット数>.1`）・アーカイブ・署名を行い、**内部テスター限定ビルド（`testFlightInternalTestingOnly = true`）** として TestFlight へアップロードします。
3. **外部テスト配布の準備（GitHub Release 公開）**
   - `release` ブランチ上のコミットに対して GitHub Release（例: `v1.0`）を公開（Published）すると、`--mode external-prep --skip-if-exists`（自動採番 `<コミット数>.2`、`testFlightInternalTestingOnly = false`）で外部テスト利用可能なビルドを App Store Connect に登録します。
   - 外部テスターグループへの割り当て・ベータApp審査の提出・App Store 公開はいずれも自動実行せず、App Store Connect 上での明示的な手動操作に限定しています。

---

## ローカル実行手順（GitHub Actions 非依存）

GitHub Actions 上の処理はすべて `scripts/` 配下のスクリプトを呼び出しているだけのため、ローカル Mac 単体でもまったく同じ検証・ドライラン・配布を実行できます。

### 1. 日常の検証・ドライラン（認証情報不要・任意のブランチで実行可能）
```sh
# 設定整合性（Package.swift / Info.plist / AppIcon）＋単体テスト6件＋署名なしiOSビルド検証
./scripts/verify.sh

# リリース用アーカイブ生成＋生成物 Info.plist / Assets.car 検証（デフォルトは dry-run のためアップロードしない）
./scripts/testflight.sh
```

### 2. ローカルからの TestFlight 配布（`release` ブランチ上で実行）
初回のみ、App Store Connect に Bundle ID `tools.ars.display` の App レコードを作成し、TestFlight「内部テスト」グループで「ビルドの自動配布を有効にする」をオンにしておきます。

リポジトリ直下に `.env.local`（Git管理外）を用意します：
```sh
cat << 'EOF' > .env.local
APPLE_TEAM_ID=YOUR_10_CHAR_TEAM_ID
# Xcode に Apple ID サインイン済みなら以下3つは省略可能（設定時は完全ヘッドレス実行＋事前重複照会が有効化）
ASC_KEY_ID=YOUR_KEY_ID
ASC_ISSUER_ID=YOUR_ISSUER_ID
ASC_KEY_PATH=/path/to/AuthKey_YOUR_KEY_ID.p8
EOF

# release ブランチ上で内部テスター向けビルドを配布
./scripts/testflight.sh --mode internal

# 外部テスト候補ビルドを準備登録（審査提出・公開自体は App Store Connect で手動実施）
./scripts/testflight.sh --mode external-prep --skip-if-exists
```
※ `develop` 等の非 `release` ブランチや、認証情報が不足・不正な状態では即座にエラー終了し、誤配布や擬似成功を防ぎます。

### 3. ローカルからの TestFlight テスター招待（App Store Connect API キー必須）
`xcodebuild` 単体にはテスター招待機能がないため、CLI からの招待送信には `.env.local` の `ASC_KEY_ID` / `ASC_ISSUER_ID` / `ASC_KEY_PATH`（または `ASC_KEY_P8`）を使用します：
```sh
# 既存の App Store Connect ユーザー（Account Holder 本人等）を内部テストグループへ追加して招待送信
./scripts/testflight.sh invite --email tester@example.com

# 未登録メールを内部テスターとして招待する場合（先に ASC ユーザー招待 DEVELOPER 権限［Display 限定］を送信）
./scripts/testflight.sh invite --email tester@example.com --channel internal --invite-asc-user

# 外部テスターグループへ追加して招待（Beta App Review 承認済みビルドが必要・自動審査提出は行わない）
./scripts/testflight.sh invite --email tester@example.com --channel external
```

---

## GitHub Actions 設定

1. **Secrets の登録**（**Settings > Secrets and variables > Actions > Secrets**）：
   - `APPLE_TEAM_ID`: 10桁の Apple Developer Team ID
   - `ASC_KEY_ID`: App Store Connect API（App Manager または Admin 権限）の Key ID
   - `ASC_ISSUER_ID`: App Store Connect API の Issuer ID
   - `ASC_KEY_P8`: `AuthKey_<KEY_ID>.p8` の中身そのまま（または base64 文字列）
2. **ランナー設定**（**Variables** タブ）：
   - 本プロジェクトは `iOS 26.0` / `Swift 6.3`（Xcode 27以降）を対象としています。GitHub 標準の `macos-latest` が該当 Xcode に対応するまでは、Xcode 27 導入済みの Mac を Self-hosted Runner として登録し、`TESTFLIGHT_RUNNER=self-hosted`（必要に応じて `XCODE_DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer`）を設定してください。
3. **手動実行（`workflow_dispatch`）**：
   - デフォルトは `mode: dry-run` です。`internal` / `external-prep` による実配布は `release` ブランチを指定して実行した場合のみ許可されます。
