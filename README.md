# Display

UVC（USB Video Class）対応のHDMIキャプチャデバイスからの映像・音声を取り込み、iPad（およびMac Catalyst）を外部HDMIディスプレイとして利用するためのSwift Playgrounds App（`.swiftpm`）プロジェクトです。

## 主な仕様

- **映像プレビュー**: `AVCaptureSession` と `AVCaptureVideoPreviewLayer` による低負荷なハードウェア直結プレビュー表示。
- **HDMI音声パススルー**: 選択中のUVCデバイスに付属するUSBオーディオ入力（`AVAudioSession.Port.usbAudio`）が有効なオーディオレート信号（`sampleRate > 0` かつ `channelCount > 0`）を持つ場合、`AVAudioEngine`（`inputNode` → `mainMixerNode` → `outputNode`）でスピーカへ直接出力。
- **マイク等の完全除外**: 内蔵マイク（`.builtInMic`）・ヘッドセットマイク（`.headsetMic`）・Bluetooth HFP・ライン入力など、UVC付属USBオーディオ以外の音声入力は一切使用しません。
- **シンプルな操作系**: 起動時に映像デバイスを選択するとフルスクリーン表示となり、画面タップでデバイス選択画面に戻ります。オーディオ入力の手動選択UIは設けず、UVCデバイスに連動して自動選択・自動停止します。

## 構成

- `Package.swift` — Swift Playgrounds App マニフェスト（iPadOS 26.0 / Mac Catalyst 26.0, Swift 6）
- `Sources/App.swift` — アプリ本体（`App`, `View`, `Selector`, `Audio`, `ViewRepresentable`）
- `Tests/Tests.swift` — UVCオーディオ入力ポート自動選択・マイク除外ロジックの単体テスト
- `DECISIONS.md` — アーキテクチャおよび設計上の意思決定記録
