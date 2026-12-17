//
//  App.swift
//  Display
//
//  Created by Kota on 2/5/26.
//
@preconcurrency import SwiftUI
@preconcurrency import AVFoundation
#if canImport(UIKit)
@main
struct App: SwiftUI.App {
    @inlinable
    var body: some Scene {
        WindowGroup {
            View()
        }
    }
}
struct View: SwiftUI.View {
    @usableFromInline
    let videos: AVCaptureDevice.DiscoverySession = .init(deviceTypes: [.external, .builtInWideAngleCamera], mediaType: .some(.video), position: .unspecified)
    @usableFromInline
    @AppStorage("video") var videoStore: String = ""
    @inlinable
    var videoInput: Optional<AVCaptureDevice> {
        get {
            videos.devices.first {
                $0.uniqueID == videoStore
            }
        }
        nonmutating set {
            videoStore = newValue.map(\.uniqueID) ?? ""
        }
    }
    @inlinable
    var body: some SwiftUI.View {
        switch videoInput {
        case.some(let video):
            ZStack {
                // Layer 0: Background Color
                Color.black.ignoresSafeArea()
                ViewRepresentable(video: video)
                    .id(video.uniqueID)
                    .onTapGesture {
                        videoInput = .none
                    }
            }
        case.none:
            Selector(discovery: videos, video: $videoStore)
        }
    }
}
@usableFromInline
struct Selector: SwiftUI.View {
    @usableFromInline
    let discovery: AVCaptureDevice.DiscoverySession
    @usableFromInline
    @Binding var video: String
    @usableFromInline
    @State var state: AVAuthorizationStatus = AVCaptureDevice.authorizationStatus(for: .video)
    @usableFromInline
    @Environment(\.dismiss) var dismiss
    @usableFromInline
    @State var animation: Bool = false
    @inlinable
    var body: some SwiftUI.View {
        GlassEffectContainer(spacing: 40.0) {
            ZStack {
                // Layer 0: Background Color
                Color.black.ignoresSafeArea()
                
                // Layer 1: Ambient Animation
                GeometryReader {
                    ZStack {
                        Circle()
                            .fill(
                                LinearGradient(
                                    colors: [.blue.opacity(0.4), .purple.opacity(0.4)],
                                    startPoint: .topLeading,
                                    endPoint: .bottomTrailing
                                )
                            )
                            .frame(width: 300, height: 300)
                            .blur(radius: 60)
                            .offset(x: animation ? -100 : 100, y: animation ? -150 : 150)
                        
                        Circle()
                            .fill(
                                LinearGradient(
                                    colors: [.cyan.opacity(0.4), .mint.opacity(0.3)],
                                    startPoint: .bottom,
                                    endPoint: .top
                                )
                            )
                            .frame(width: 250, height: 250)
                            .blur(radius: 50)
                            .offset(x: animation ? 150 : -50, y: animation ? 200 : -100)
                    }
                    .frame(width: $0.size.width, height: $0.size.height)
                }
                
                // Layer 2: UI Content
                VStack(spacing: 0) {
                    Spacer().frame(height: 60)
                    Text("Display")
                        .font(.system(size: 64, weight: .black, design: .serif))
                        .foregroundStyle(
                            LinearGradient(
                                colors: [.white, .white.opacity(0.7)],
                                startPoint: animation ? .top : .leading,
                                endPoint: animation ? .bottom : .trailing
                            )
                        )
                        .glassEffect(.identity)
                        .blur(radius: animation ? 4 : 0)
                    
                    Spacer()
                    
                    switch state {
                    case .notDetermined:
                        Text("Not Determined")
                            .foregroundStyle(.white.opacity(0.8))
                            .onAppear {
                                Task {
                                    state = await AVCaptureDevice.requestAccess(for: .video) ? .authorized : .denied
                                }
                            }
                    case .restricted:
                        Text("Restricted").foregroundStyle(.red)
                    case .denied:
                        Text("Denied").foregroundStyle(.red)
                    case .authorized:
                        switch discovery.devices {
                        case .init():
                            Button("No Video Device Found", action: dismiss.callAsFunction)
                                .buttonStyle(.glass)
                        case let devices:
                            GlassEffectContainer {
                                VStack(spacing: 16) {
                                    ForEach(devices, id: \.uniqueID) { device in
                                        Button(device.localizedName) {
                                            video = device.uniqueID
                                            dismiss.callAsFunction()
                                        }
                                        .buttonStyle(.glass)
                                    }
                                }
                            }
                            .frame(width: .some(880))
                        }
                    @unknown default:
                        preconditionFailure()
                    }
                    Spacer()
                    
                    // Layer 4
                    Text("© 2026 Ars Tools. All rights reserved.")
                        .font(.system(size: 12, weight: .medium, design: .rounded))
                        .foregroundStyle(.white.opacity(0.4))
                        .padding(.bottom, 20)
                }
            }
        }
        .onAppear {
            withAnimation(.linear(duration: 10).repeatForever(autoreverses: true)) {
                animation.toggle()
            }
        }
    }
}
#else
@main
struct App: SwiftUI.App {
    var body: some Scene {
        WindowGroup {
            EmptyView()
        }
    }
}
#endif
@usableFromInline
@MainActor
final class Audio {
#if canImport(UIKit)
    @usableFromInline
    typealias Port = AVAudioSession.Port
    @usableFromInline
    let video: AVCaptureDevice
    private var engine: Optional<AVAudioEngine> = .none
    private var observers: Array<any NSObjectProtocol> = []
    private var engineObserver: Optional<any NSObjectProtocol> = .none
    private var active: Bool = false
    private var configuring: Bool = false
    @usableFromInline
    init(video: AVCaptureDevice) {
        self.video = video
    }
    isolated deinit {
        stop()
    }
    @inlinable
    static func isExternal(_ video: AVCaptureDevice) -> Bool {
        #if targetEnvironment(macCatalyst)
        video.deviceType == .external || (video.position == .unspecified && video.manufacturer != "Apple Inc.")
        #else
        video.deviceType == .external
        #endif
    }
#else
    @usableFromInline
    struct Port: Equatable, Sendable {
        @usableFromInline
        let rawValue: String
        @usableFromInline
        init(rawValue: String) {
            self.rawValue = rawValue
        }
        @usableFromInline static let usbAudio: Self = .init(rawValue: "MicrophoneUSBAudio")
        @usableFromInline static let builtInMic: Self = .init(rawValue: "MicrophoneBuiltIn")
        @usableFromInline static let headsetMic: Self = .init(rawValue: "MicrophoneWired")
        @usableFromInline static let bluetoothHFP: Self = .init(rawValue: "BluetoothHFP")
        @usableFromInline static let lineIn: Self = .init(rawValue: "LineIn")
    }
#endif
    @usableFromInline
    nonisolated static func selectPortIndex(
        isExternalVideo: Bool,
        videoUniqueID: String,
        videoName: String,
        videoManufacturer: String,
        ports: Array<(uid: String, name: String, type: Port)>
    ) -> Optional<Int> {
        guard isExternalVideo else { return .none }
        let usb = ports.enumerated().filter { $0.element.type == .usbAudio }
        guard !usb.isEmpty else { return .none }
        let location: String = if videoUniqueID.hasPrefix("0x"), videoUniqueID.count > 10 {
            String(videoUniqueID.dropFirst(2).dropLast(8).drop { $0 == "0" })
        } else {
            ""
        }
        let score = { (port: (uid: String, name: String, type: Port)) -> Int in
            var value = 0
            if !location.isEmpty, port.uid.localizedCaseInsensitiveContains(location) {
                value += 8
            }
            if !videoName.isEmpty, port.name.caseInsensitiveCompare(videoName) == .orderedSame {
                value += 4
            } else if min(videoName.count, port.name.count) >= 4,
                      port.name.localizedCaseInsensitiveContains(videoName) || videoName.localizedCaseInsensitiveContains(port.name) {
                value += 2
            }
            if !videoManufacturer.isEmpty, videoManufacturer != "Apple Inc.",
               port.uid.localizedCaseInsensitiveContains(videoManufacturer) || port.name.localizedCaseInsensitiveContains(videoManufacturer) {
                value += 1
            }
            return value
        }
        if let best = usb.max(by: { score($0.element) < score($1.element) }), score(best.element) > 0 {
            return best.offset
        }
        let isMic = { (text: String) -> Bool in
            text.localizedCaseInsensitiveContains("Microphone") ||
            text.split { !$0.isLetter }.contains { $0.caseInsensitiveCompare("mic") == .orderedSame }
        }
        if usb.count == 1,
           !usb[0].element.uid.localizedCaseInsensitiveContains("Apple Inc."),
           !isMic(usb[0].element.name),
           !isMic(usb[0].element.uid) {
            return usb[0].offset
        }
        return .none
    }
#if canImport(UIKit)
    @usableFromInline
    func start() {
        guard !active, Self.isExternal(video) else { return }
        active = true
        let center = NotificationCenter.default
        observers = [
            center.addObserver(forName: AVAudioSession.routeChangeNotification, object: .none, queue: .main) { [weak self] notification in
                guard let raw = notification.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt,
                      let reason = AVAudioSession.RouteChangeReason(rawValue: raw),
                      reason == .newDeviceAvailable || reason == .oldDeviceUnavailable else { return }
                MainActor.assumeIsolated {
                    self?.configure()
                }
            },
            center.addObserver(forName: AVAudioSession.mediaServicesWereResetNotification, object: .none, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.configure()
                }
            },
            center.addObserver(forName: UIApplication.willEnterForegroundNotification, object: .none, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.configure()
                }
            }
        ]
        switch AVAudioApplication.shared.recordPermission {
        case .granted:
            configure()
        case .undetermined:
            Task { @MainActor [weak self] in
                if await AVAudioApplication.requestRecordPermission() {
                    self?.configure()
                }
            }
        case .denied:
            break
        @unknown default:
            break
        }
    }
    @usableFromInline
    func stop() {
        guard active else { return }
        active = false
        let center = NotificationCenter.default
        observers.forEach(center.removeObserver)
        observers.removeAll()
        if let engineObserver {
            center.removeObserver(engineObserver)
            self.engineObserver = .none
        }
        engine?.stop()
        engine = .none
        deactivate(.sharedInstance())
    }
    private func configure() {
        guard active, !configuring, Self.isExternal(video), AVAudioApplication.shared.recordPermission == .granted else { return }
        configuring = true
        defer { configuring = false }
        if let engineObserver {
            NotificationCenter.default.removeObserver(engineObserver)
            self.engineObserver = .none
        }
        engine?.stop()
        engine = .none
        let audioSession = AVAudioSession.sharedInstance()
        do {
            try audioSession.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker, .allowBluetoothA2DP, .allowAirPlay])
            try audioSession.setActive(true)
            let inputs = audioSession.availableInputs ?? []
            guard let index = Self.selectPortIndex(
                isExternalVideo: true,
                videoUniqueID: video.uniqueID,
                videoName: video.localizedName,
                videoManufacturer: video.manufacturer,
                ports: inputs.map { ($0.uid, $0.portName, $0.portType) }
            ) else {
                deactivate(audioSession)
                return
            }
            let port = inputs[index]
            try audioSession.setPreferredInput(port)
            let routedInputs = audioSession.currentRoute.inputs
            guard !routedInputs.isEmpty, routedInputs.allSatisfy({ $0.portType == .usbAudio }) else {
                deactivate(audioSession)
                return
            }
            if audioSession.currentRoute.outputs.contains(where: { $0.uid == port.uid }) {
                try? audioSession.overrideOutputAudioPort(.speaker)
            }
            let engine = AVAudioEngine()
            let input = engine.inputNode
            let format = input.inputFormat(forBus: 0)
            let outputFormat = engine.outputNode.outputFormat(forBus: 0)
            guard format.sampleRate > 0, format.channelCount > 0,
                  outputFormat.sampleRate > 0, outputFormat.channelCount > 0 else {
                deactivate(audioSession)
                return
            }
            engine.connect(input, to: engine.mainMixerNode, format: format)
            try engine.start()
            self.engine = engine
            engineObserver = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.configure()
                }
            }
        } catch {
            deactivate(audioSession)
        }
    }
    private func deactivate(_ audioSession: AVAudioSession) {
        try? audioSession.setPreferredInput(.none)
        try? audioSession.setActive(false, options: .notifyOthersOnDeactivation)
    }
#endif
}
#if canImport(UIKit)
@usableFromInline
struct ViewRepresentable: UIViewRepresentable {
    @usableFromInline
    let video: AVCaptureDevice
    @usableFromInline
    @MainActor
    struct Coordinator {
        @usableFromInline
        let session: AVCaptureSession
        @usableFromInline
        let audio: Audio
        @usableFromInline
        func start() {
            if !session.isRunning {
                session.startRunning()
            }
            audio.start()
        }
        @usableFromInline
        func stop() {
            audio.stop()
            if session.isRunning {
                session.stopRunning()
            }
        }
    }
    @usableFromInline
    final class UIViewType: UIView {
        @inlinable
        override class var layerClass: AnyClass {
            AVCaptureVideoPreviewLayer.self
        }
    }
    @usableFromInline
    func makeCoordinator() -> Coordinator {
        .init(video: video)
    }
    @inlinable
    func makeUIView(context: Context) -> UIViewType {
        let view = UIViewType()
        switch view.layer {
        case let layer as AVCaptureVideoPreviewLayer:
            layer.session = context.coordinator.session
            layer.videoGravity = .resizeAspect
            switch layer.connection {
            case.some(let connection) where connection.isVideoMirroringSupported:
                connection.automaticallyAdjustsVideoMirroring = false
                connection.isVideoMirrored = false
            case.some,.none:
                break
            }
        default:
            break
        }
        return view
    }
    @inlinable
    func updateUIView(_ uiView: UIViewType, context: Context) {
        switch (uiView.isHidden, context.coordinator.session.isRunning) {
        case((false, false)):
            context.coordinator.start()
        case((true, true)):
            context.coordinator.stop()
        case((false, true)), ((true, false)):
            break
        }
    }
    @inlinable
    static func dismantleUIView(_ uiView: UIViewType, coordinator: Coordinator) {
        coordinator.stop()
    }
}
extension ViewRepresentable.Coordinator {
    @usableFromInline
    init(video: AVCaptureDevice) {
        session = .init()
        session.beginConfiguration()
        session.automaticallyConfiguresApplicationAudioSession = false
        session.sessionPreset = .high
        if let input = try? AVCaptureDeviceInput(device: video), session.canAddInput(input) {
            session.addInput(input)
        }
        session.commitConfiguration()
        audio = .init(video: video)
    }
}
#endif
