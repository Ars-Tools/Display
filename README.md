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
- `DECISIONS.md` — アーキテクチャおよび設計上の意思決定記録

## TestFlight 配布手順

### 事前準備（初回のみ）
1. Apple Developer Portal / App Store Connect に Bundle ID `tools.ars.display` のアプリレコードを作成します。
2. 2回目以降のアップロード時は `Package.swift` の `bundleVersion`（ビルド番号）を `"2"`, `"3"` … とインクリメントしてください。

### 方法A: Xcode GUI からアップロード（推奨）
1. Xcode で `Display.swiftpm` を開きます。
2. パッケージ設定の **Signing & Capabilities**（または `Package.swift` の `teamIdentifier`）で配布用の Apple Developer Team を選択します。
3. ビルド先デバイスを **Any iOS Device (arm64)**（Mac Catalyst 版も配布する場合は **Any Mac**）に設定します。
4. メニュー **Product > Archive** を実行します。
5. Organizer が開いたら **Distribute App** → **TestFlight & App Store** → **Upload** を選択して完了です（`ITSAppUsesNonExemptEncryption = false` 設定済みのため、App Store Connect 側での暗号化コンプライアンス手動回答は不要です）。

### 方法B: コマンドライン（`xcodebuild`）からアップロード
Xcode に Apple ID でサインイン済みの環境（または App Store Connect API キー併用）で、`YOUR_TEAM_ID` をご自身の10桁 Team ID に置き換えて実行します：

```sh
cd /path/to/Display.swiftpm

xcodebuild archive \
  -scheme Display \
  -destination "generic/platform=iOS" \
  -archivePath /tmp/Display.xcarchive \
  DEVELOPMENT_TEAM=YOUR_TEAM_ID \
  -allowProvisioningUpdates

cat << 'EOF' > /tmp/ExportOptions.plist
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>method</key>
	<string>app-store-connect</string>
	<key>destination</key>
	<string>upload</string>
</dict>
</plist>
EOF

xcodebuild -exportArchive \
  -archivePath /tmp/Display.xcarchive \
  -exportOptionsPlist /tmp/ExportOptions.plist \
  -exportPath /tmp/DisplayExport \
  -allowProvisioningUpdates
```
