#if os(iOS)
import Foundation
@preconcurrency import AVFoundation
import CoreImage
import ImageIO
import Photos
import UIKit
import Observation
import UniformTypeIdentifiers
import os
import simd
import GRFilmCore

/// 点测白平衡（取白点）采样与锁定结果
public enum SpotWhiteBalanceResult: Sendable {
    case applied(temperature: Float, tint: Float, sampledPreviewRGB: SIMD3<Float>)
    case tooDark
    case clippedHighlights
    case unavailable
}

/// 焦段快捷档位（结合设备原生广角/传感器裁切变焦提供理光 GR 经典 28mm/35mm/50mm 体验）
public struct FocalZoomOption: Identifiable, Equatable, Sendable {
    public let id: String
    public let label: String
    public let zoomFactor: CGFloat
}

/// 纯原生 Swift 6 相机采集与冲印管理器（遵循 Apple AVCam / AVCamFilter 最佳实践）：
/// - 实时取景采用原生 YUV (`420f`) + `MetalPreviewRenderer` 直推 `MTKView`，零 SwiftUI 帧刷开销
/// - 采用 `AVCaptureDevice.RotationCoordinator` 同步横竖屏拍摄方向
/// - 监听 `subjectAreaDidChangeNotification` 自动恢复连续对焦与连续测光（彻底杜绝锁死）
/// - 监听会话中断、运行时错误与 App 前后台切换（弹窗看图/调色时自动暂停摄像头省电）
/// - 按 `resolvedSettings.uniqueID` 管理并行拍摄会话，支持连拍与零竞态冲印
@MainActor
@Observable
public final class CameraSessionManager: NSObject {
    public let presetStore: PresetStore
    public let renderPipeline: FilmRenderPipeline
    public let captureStore: CapturedPhotoStore
    public let previewRenderer: MetalPreviewRenderer
    public let locationManager: CameraLocationManager
    /// 独立可观察直方图模型（12Hz 刷新直方图浮窗本身，绝不触发 CameraMainView 整页重绘）
    public let histogramModel = LiveHistogramModel()
    private var lastNonOffHDRMode: PhotoHDRMode = .standard

    // MARK: - 相机配置与状态（严格 @MainActor 隔离）
    public var captureConfig = CapturePipelineConfig() {
        didSet {
            syncCaptureConfiguration()
        }
    }
    public private(set) var telemetry = CaptureRuntimeTelemetry()

    public var flashMode: AVCaptureDevice.FlashMode = .off
    public private(set) var exposureBias: Float = 0.0
    public private(set) var minExposureBias: Float = -2.0
    public private(set) var maxExposureBias: Float = 2.0

    // 硬件自动/手动白平衡（默认自动 AWB；拖动色温/色调时无缝切入硬件锁定白平衡，点击「自动」即刻恢复）
    public private(set) var isAutoWhiteBalance: Bool = true
    public private(set) var whiteBalanceTemperature: Float = 5200.0
    public private(set) var whiteBalanceTint: Float = 0.0

    public private(set) var currentZoomFactor: CGFloat = 1.0
    public private(set) var minZoomFactor: CGFloat = 1.0
    public private(set) var maxZoomFactor: CGFloat = 10.0
    public private(set) var availableZoomOptions: [FocalZoomOption] = [
        FocalZoomOption(id: "1x", label: "1×", zoomFactor: 1.0),
        FocalZoomOption(id: "1.5x", label: "1.5×", zoomFactor: 1.5),
        FocalZoomOption(id: "2x", label: "2×", zoomFactor: 2.0)
    ]

    /// 当前等效焦距（iPhone 主广角 1.0× 约 26mm）
    public var currentEquivalentFocalLengthMM: Int {
        Int((currentZoomFactor * 26.0).rounded())
    }

    public var isHoldingOriginalBypass: Bool = false {
        didSet {
            let bypass = isHoldingOriginalBypass
            videoThreadState.withLock { $0.bypassFilter = bypass }
        }
    }

    public private(set) var isSessionRunning: Bool = false
    public private(set) var isCapturingPhoto: Bool = false
    public private(set) var developingPhotoCount: Int = 0
    public private(set) var cameraAuthorized: Bool = false
    public private(set) var photoLibraryAuthorized: Bool = false
    public private(set) var locationAuthorized: Bool = false
    public private(set) var permissionRevision: Int = 0
    public private(set) var permissionErrorMessage: String?
    public private(set) var saveFeedbackMessage: String?
    public private(set) var saveFeedbackIsError: Bool = false
    public private(set) var hasReceivedFirstFrame: Bool = false

    public private(set) var lastMasterCGImage: CGImage?
    public private(set) var lastGradedThumbnail: UIImage?
    public private(set) var lastCaptureFilename: String?

    // MARK: - AVFoundation 管线对象（由 sessionQueue 专权操作）
    private nonisolated(unsafe) let captureSession = AVCaptureSession()
    private nonisolated(unsafe) let photoOutput = AVCapturePhotoOutput()
    private nonisolated(unsafe) let videoDataOutput = AVCaptureVideoDataOutput()
    private nonisolated let sessionQueue = DispatchQueue(label: "com.jarvislu.grfilmcamera.session", qos: .userInitiated)
    private nonisolated let videoSampleQueue = DispatchQueue(label: "com.jarvislu.grfilmcamera.videoSample", qos: .userInteractive)
    private nonisolated let photoProcessingQueue = DispatchQueue(label: "com.jarvislu.grfilmcamera.photoProcessing", qos: .userInitiated)

    private nonisolated let sessionBox = SessionMutableState()

    private struct PendingZoomRequest: Sendable {
        var factor: CGFloat
        var config: CapturePipelineConfig
        var animated: Bool
        var scheduled: Bool
    }
    private nonisolated let zoomLock = OSAllocatedUnfairLock(
        initialState: PendingZoomRequest(factor: 1.0, config: CapturePipelineConfig(), animated: false, scheduled: false)
    )

    private final class SessionMutableState: @unchecked Sendable {
        var activeVideoDevice: AVCaptureDevice?
        var rotationCoordinator: AVCaptureDevice.RotationCoordinator?
        var captureRotationObservation: NSKeyValueObservation?
        var subjectAreaObserver: NSObjectProtocol?
        var sessionInterruptedObserver: NSObjectProtocol?
        var sessionInterruptionEndedObserver: NSObjectProtocol?
        var sessionRuntimeErrorObserver: NSObjectProtocol?
    }

    private nonisolated var activeVideoDevice: AVCaptureDevice? {
        get { sessionBox.activeVideoDevice }
        set { sessionBox.activeVideoDevice = newValue }
    }
    private nonisolated var rotationCoordinator: AVCaptureDevice.RotationCoordinator? {
        get { sessionBox.rotationCoordinator }
        set { sessionBox.rotationCoordinator = newValue }
    }
    private nonisolated var captureRotationObservation: NSKeyValueObservation? {
        get { sessionBox.captureRotationObservation }
        set { sessionBox.captureRotationObservation = newValue }
    }
    private nonisolated var subjectAreaObserver: NSObjectProtocol? {
        get { sessionBox.subjectAreaObserver }
        set { sessionBox.subjectAreaObserver = newValue }
    }
    private nonisolated var sessionInterruptedObserver: NSObjectProtocol? {
        get { sessionBox.sessionInterruptedObserver }
        set { sessionBox.sessionInterruptedObserver = newValue }
    }
    private nonisolated var sessionInterruptionEndedObserver: NSObjectProtocol? {
        get { sessionBox.sessionInterruptionEndedObserver }
        set { sessionBox.sessionInterruptionEndedObserver = newValue }
    }
    private nonisolated var sessionRuntimeErrorObserver: NSObjectProtocol? {
        get { sessionBox.sessionRuntimeErrorObserver }
        set { sessionBox.sessionRuntimeErrorObserver = newValue }
    }

    private struct PendingSpotWBSample: Sendable {
        let normalizedPoint: CGPoint
        let viewfinderSize: CGSize
        let isContinuousDrag: Bool
        let completion: @MainActor @Sendable (SpotWhiteBalanceResult) -> Void
    }

    private struct VideoThreadState {
        var bypassFilter: Bool = false
        var previewOrientation: CGImagePropertyOrientation = .right
        var softwareZoomFactor: CGFloat = 1.0
        var activeZoomStrategy: String = CaptureRuntimeTelemetry().activeZoomStrategyDescription
        var lastCapturedDimensions: String = "--"
        var locationStatus: String = L10n.tr("loc.locating")
        var firstFrameNotified: Bool = false
        var lastPhotoOISStatus: String = L10n.tr("stab.ois_auto")
        var lastCapturedHDR: String = "--"
        var isAutoWhiteBalance: Bool = true
        var lastAWBPollTimestamp: CFAbsoluteTime = 0
        var pendingSpotWBSample: PendingSpotWBSample?
        var spotWBInFlight: Bool = false
        var spotWBInFlightDeadline: CFAbsoluteTime = 0
        var wbSettledSyncTime: CMTime = .zero
        var wbFallbackReadyTime: CFAbsoluteTime = 0
    }
    private nonisolated let videoThreadState = OSAllocatedUnfairLock(initialState: VideoThreadState())

    /// 按 `resolvedSettings.uniqueID` 隔离每次抓拍会话（防止连拍/RAW+HEIF 双回调互相覆盖）
    private struct InFlightCapture {
        let presetSnapshot: FilmPreset
        let expectsRAW: Bool
        let expectsProRAW: Bool
        let exportFormat: PhotoExportFormat
        let rawDevelopMode: RAWDevelopMode
        let hdrMode: PhotoHDRMode
        let zoomPostProcess: ZoomPostProcessMode
        let zoomStrategyDescription: String
        let captureMetadata: PhotoCaptureMetadata
        var rawData: Data?
        var compressedData: Data?
        var oisStatus: AVCaptureDevice.LensStabilizationStatus = .unsupported
        var auditCompletion: (@Sendable (DevelopedPhotoBundle?, Data?, Bool, String) -> Void)?
    }
    private nonisolated let inFlightLock = OSAllocatedUnfairLock(initialState: [Int64: InFlightCapture]())

    private var isPausedByOverlayOrBackground = false
    private var hasConfiguredSession = false
    private var hasStartedAudit = false

    public init(
        presetStore: PresetStore,
        renderPipeline: FilmRenderPipeline = FilmRenderPipeline(),
        captureStore: CapturedPhotoStore? = nil
    ) {
        self.presetStore = presetStore
        self.renderPipeline = renderPipeline
        let resolvedStore = captureStore ?? CapturedPhotoStore()
        self.captureStore = resolvedStore
        self.previewRenderer = MetalPreviewRenderer(renderPipeline: renderPipeline)
        self.locationManager = CameraLocationManager()
        super.init()

        self.locationAuthorized = locationManager.isAuthorized
        let initialLocDesc = locationManager.statusDescription
        self.telemetry.locationStatusDescription = initialLocDesc
        self.videoThreadState.withLock { $0.locationStatus = initialLocDesc }
        self.locationManager.onStatusChange = { [weak self] desc, authorized in
            guard let self else { return }
            self.locationAuthorized = authorized
            self.telemetry.locationStatusDescription = desc
            self.videoThreadState.withLock { $0.locationStatus = desc }
        }

        self.histogramModel.isEnabled = captureConfig.showHistogram
        self.histogramModel.displayMode = captureConfig.histogramMode
        self.previewRenderer.setHistogramEnabled(captureConfig.showHistogram)
        self.previewRenderer.setHistogramHandler { [weak self] histogram in
            Task { @MainActor [weak self] in
                self?.histogramModel.histogram = histogram
            }
        }

        refreshLatestCapturePreviewFromStore()
    }

    /// 当用户在内置相册中重冲或删除照片后同步刷新主界面快门区缩略图与默认参考底片
    public func refreshLatestCapturePreviewFromStore() {
        guard let latest = captureStore.latestItem else {
            lastCaptureFilename = nil
            lastGradedThumbnail = nil
            lastMasterCGImage = nil
            return
        }
        lastCaptureFilename = latest.masterFilename
        let store = captureStore
        Task { [weak self] in
            guard let self else { return }
            let thumb = await store.loadBakedImageAsync(for: latest, maxPixelSize: 160)
            let master = await store.loadMasterCGImageAsync(for: latest, maxPixelSize: 2048)
            self.lastGradedThumbnail = thumb
            self.lastMasterCGImage = master
        }
    }

    deinit {
        if let obs = subjectAreaObserver { NotificationCenter.default.removeObserver(obs) }
        if let obs = sessionInterruptedObserver { NotificationCenter.default.removeObserver(obs) }
        if let obs = sessionInterruptionEndedObserver { NotificationCenter.default.removeObserver(obs) }
        if let obs = sessionRuntimeErrorObserver { NotificationCenter.default.removeObserver(obs) }
        captureRotationObservation?.invalidate()
    }

    public var cameraPermissionStatusDescription: String {
        _ = permissionRevision
        if cameraAuthorized {
            return L10n.tr("settings.photos_allowed")
        }
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            return L10n.tr("settings.photos_allowed")
        case .notDetermined:
            return L10n.tr("loc.not_determined")
        default:
            return L10n.tr("settings.photos_denied")
        }
    }

    public var photoLibraryPermissionStatusDescription: String {
        _ = permissionRevision
        if photoLibraryAuthorized {
            return L10n.tr("settings.photos_allowed")
        }
        let rw = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        let add = PHPhotoLibrary.authorizationStatus(for: .addOnly)
        if rw == .authorized || rw == .limited || add == .authorized || add == .limited {
            return L10n.tr("settings.photos_allowed")
        }
        if rw == .notDetermined || add == .notDetermined {
            return L10n.tr("loc.not_determined")
        }
        return L10n.tr("settings.photos_denied")
    }

    // MARK: - 权限与会话生命周期
    public func refreshPermissionStatuses() {
        let camStatus = AVCaptureDevice.authorizationStatus(for: .video)
        let camOK = (camStatus == .authorized)
        let becameAuthorized = camOK && !cameraAuthorized
        cameraAuthorized = camOK
        if camOK {
            permissionErrorMessage = nil
            if becameAuthorized || !hasConfiguredSession {
                configureAndStartSession(startImmediately: !isPausedByOverlayOrBackground)
            }
        } else if camStatus == .denied || camStatus == .restricted {
            permissionErrorMessage = L10n.tr("session.camera_perm_denied")
        }

        let rwStatus = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        let addStatus = PHPhotoLibrary.authorizationStatus(for: .addOnly)
        photoLibraryAuthorized = (rwStatus == .authorized || rwStatus == .limited || addStatus == .authorized || addStatus == .limited)

        locationManager.updateTracking(
            enabled: captureConfig.embedLocationMetadata,
            isCameraActive: cameraAuthorized && !isPausedByOverlayOrBackground,
            requestPermissionIfNeeded: false
        )
        permissionRevision &+= 1
    }

    /// 供设置页“相机信息”按钮调用：未决定时拉起系统相机授权弹窗，已被拒/受限时跳转系统设置
    public func requestCameraPermissionOrOpenSettings() {
        let status = AVCaptureDevice.authorizationStatus(for: .video)
        switch status {
        case .authorized:
            refreshPermissionStatuses()
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .video) { [weak self] granted in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.cameraAuthorized = granted
                    self.permissionRevision &+= 1
                    if granted {
                        self.permissionErrorMessage = nil
                        self.locationManager.updateTracking(
                            enabled: self.captureConfig.embedLocationMetadata,
                            isCameraActive: !self.isPausedByOverlayOrBackground,
                            requestPermissionIfNeeded: false
                        )
                        self.configureAndStartSession(startImmediately: !self.isPausedByOverlayOrBackground)
                    } else {
                        self.permissionErrorMessage = L10n.tr("session.camera_perm_needed")
                    }
                }
            }
        default:
            openSystemAppSettings()
        }
    }

    /// 供设置页定位权限按钮调用：未决定时拉起系统定位授权弹窗，已被拒/受限时跳转系统设置
    public func requestLocationPermissionOrOpenSettings() {
        if !captureConfig.embedLocationMetadata {
            captureConfig.embedLocationMetadata = true
        }
        switch locationManager.authorizationStatus {
        case .authorizedWhenInUse, .authorizedAlways:
            refreshPermissionStatuses()
        case .notDetermined:
            locationManager.requestWhenInUseAuthorizationDirectly()
            permissionRevision &+= 1
        default:
            openSystemAppSettings()
        }
    }

    /// 供设置页相册权限按钮调用：未决定时拉起系统相册授权弹窗，已被拒/受限时跳转系统设置
    public func requestPhotoLibraryPermissionOrOpenSettings() {
        let rwStatus = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        let addStatus = PHPhotoLibrary.authorizationStatus(for: .addOnly)
        if rwStatus == .authorized || rwStatus == .limited || addStatus == .authorized || addStatus == .limited {
            photoLibraryAuthorized = true
            permissionRevision &+= 1
            return
        }
        if rwStatus == .notDetermined {
            PHPhotoLibrary.requestAuthorization(for: .readWrite) { [weak self] newStatus in
                let ok = (newStatus == .authorized || newStatus == .limited)
                Task { @MainActor [weak self] in
                    self?.photoLibraryAuthorized = ok
                    self?.permissionRevision &+= 1
                }
            }
        } else if addStatus == .notDetermined {
            PHPhotoLibrary.requestAuthorization(for: .addOnly) { [weak self] newAddStatus in
                let ok = (newAddStatus == .authorized || newAddStatus == .limited)
                Task { @MainActor [weak self] in
                    self?.photoLibraryAuthorized = ok
                    self?.permissionRevision &+= 1
                }
            }
        } else {
            openSystemAppSettings()
        }
    }

    private func openSystemAppSettings() {
        if let url = URL(string: UIApplication.openSettingsURLString) {
            UIApplication.shared.open(url)
        }
    }

    public func requestPermissionsAndStart() {
        let camStatus = AVCaptureDevice.authorizationStatus(for: .video)
        switch camStatus {
        case .authorized:
            cameraAuthorized = true
            permissionRevision &+= 1
            requestPhotoLibraryPermissionIfNeeded()
            locationManager.updateTracking(
                enabled: captureConfig.embedLocationMetadata,
                isCameraActive: !isPausedByOverlayOrBackground,
                requestPermissionIfNeeded: true
            )
            configureAndStartSession(startImmediately: !isPausedByOverlayOrBackground)

        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .video) { [weak self] granted in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.cameraAuthorized = granted
                    self.permissionRevision &+= 1
                    if !granted {
                        self.permissionErrorMessage = L10n.tr("session.camera_perm_needed")
                    }
                    self.requestPhotoLibraryPermissionIfNeeded()
                    if granted {
                        self.locationManager.updateTracking(
                            enabled: self.captureConfig.embedLocationMetadata,
                            isCameraActive: !self.isPausedByOverlayOrBackground,
                            requestPermissionIfNeeded: true
                        )
                        self.configureAndStartSession(startImmediately: !self.isPausedByOverlayOrBackground)
                    }
                }
            }

        default:
            cameraAuthorized = false
            permissionRevision &+= 1
            permissionErrorMessage = L10n.tr("session.camera_perm_denied")
            requestPhotoLibraryPermissionIfNeeded()
        }
    }

    public func requestPhotoLibraryPermissionIfNeeded() {
        let status = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        switch status {
        case .authorized, .limited:
            photoLibraryAuthorized = true
            permissionRevision &+= 1
        case .notDetermined:
            PHPhotoLibrary.requestAuthorization(for: .readWrite) { [weak self] newStatus in
                let ok = (newStatus == .authorized || newStatus == .limited)
                Task { @MainActor [weak self] in
                    self?.photoLibraryAuthorized = ok
                    self?.permissionRevision &+= 1
                    if !ok {
                        self?.presentSaveBanner(L10n.tr("session.photos_perm_denied_banner"), isError: true)
                    }
                }
            }
        default:
            let addStatus = PHPhotoLibrary.authorizationStatus(for: .addOnly)
            if addStatus == .notDetermined {
                PHPhotoLibrary.requestAuthorization(for: .addOnly) { [weak self] newAddStatus in
                    let ok = (newAddStatus == .authorized || newAddStatus == .limited)
                    Task { @MainActor [weak self] in
                        self?.photoLibraryAuthorized = ok
                        self?.permissionRevision &+= 1
                    }
                }
            } else {
                photoLibraryAuthorized = (addStatus == .authorized || addStatus == .limited)
                permissionRevision &+= 1
            }
        }
    }

    /// 供 `scenePhase` 与弹窗状态（看图/调色）使用：后台或弹窗遮挡时立刻停流省电，返回时无缝恢复
    public func setSessionPaused(_ paused: Bool) {
        isPausedByOverlayOrBackground = paused
        locationManager.updateTracking(
            enabled: captureConfig.embedLocationMetadata,
            isCameraActive: !paused && cameraAuthorized,
            requestPermissionIfNeeded: false
        )
        if paused {
            stopSession()
        } else if cameraAuthorized {
            resumeSession()
        }
    }

    public func resumeSession() {
        guard cameraAuthorized, !isPausedByOverlayOrBackground else { return }
        locationManager.updateTracking(
            enabled: captureConfig.embedLocationMetadata,
            isCameraActive: true,
            requestPermissionIfNeeded: false
        )
        sessionQueue.async { [weak self] in
            guard let self, !self.captureSession.inputs.isEmpty else { return }
            if !self.captureSession.isRunning {
                self.captureSession.startRunning()
            }
            let running = self.captureSession.isRunning
            Task { @MainActor [weak self] in
                self?.isSessionRunning = running
            }
        }
    }

    public func stopSession() {
        locationManager.updateTracking(
            enabled: captureConfig.embedLocationMetadata,
            isCameraActive: false,
            requestPermissionIfNeeded: false
        )
        videoThreadState.withLock { state in
            state.pendingSpotWBSample = nil
            state.spotWBInFlight = false
            state.spotWBInFlightDeadline = 0
            state.wbSettledSyncTime = .zero
            state.wbFallbackReadyTime = 0
        }
        sessionQueue.async { [weak self] in
            guard let self, self.captureSession.isRunning else { return }
            self.captureSession.stopRunning()
            Task { @MainActor [weak self] in
                self?.isSessionRunning = false
            }
        }
    }

    // MARK: - 相机光学控制：对焦测光（自动恢复）、曝光补偿、等效焦段变焦、闪光灯
    public func focusAndExpose(at normalizedViewPoint: CGPoint) {
        // 若当前处于 48MP/超分虚拟裁切取景，先将取景框点击点反向映射回传感器中央裁切区，再转为竖屏后置传感器坐标系
        let softwareZoom = videoThreadState.withLock { $0.softwareZoomFactor }
        let devicePoint = ZoomSuperSamplingPlan.mapViewfinderPointToDevicePoint(
            normalizedViewPoint,
            softwareCropFactor: softwareZoom
        )
        sessionQueue.async { [weak self] in
            guard let device = self?.activeVideoDevice else { return }
            do {
                try device.lockForConfiguration()
                if device.isFocusPointOfInterestSupported && device.isFocusModeSupported(.autoFocus) {
                    device.focusPointOfInterest = devicePoint
                    device.focusMode = .autoFocus
                }
                if device.isExposurePointOfInterestSupported && device.isExposureModeSupported(.autoExpose) {
                    device.exposurePointOfInterest = devicePoint
                    device.exposureMode = .autoExpose
                }
                device.isSubjectAreaChangeMonitoringEnabled = true
                device.unlockForConfiguration()
            } catch {}
        }
    }

    /// 场景变化后自动恢复连续自动对焦与连续自动测光（彻底修复点按一次永远锁死的问题）
    private nonisolated func restoreContinuousFocusAndExposure() {
        sessionQueue.async { [weak self] in
            guard let self, let device = self.activeVideoDevice else { return }
            do {
                try device.lockForConfiguration()
                let center = CGPoint(x: 0.5, y: 0.5)
                if device.isFocusPointOfInterestSupported && device.isFocusModeSupported(.continuousAutoFocus) {
                    device.focusPointOfInterest = center
                    device.focusMode = .continuousAutoFocus
                }
                if device.isExposurePointOfInterestSupported && device.isExposureModeSupported(.continuousAutoExposure) {
                    device.exposurePointOfInterest = center
                    device.exposureMode = .continuousAutoExposure
                }
                device.isSubjectAreaChangeMonitoringEnabled = false
                device.unlockForConfiguration()
            } catch {}
        }
    }

    public func setExposureBias(_ ev: Float) {
        let clamped = min(maxExposureBias, max(minExposureBias, ev))
        exposureBias = clamped
        sessionQueue.async { [weak self] in
            guard let device = self?.activeVideoDevice else { return }
            let target = min(device.maxExposureTargetBias, max(device.minExposureTargetBias, clamped))
            do {
                try device.lockForConfiguration()
                device.setExposureTargetBias(target, completionHandler: nil)
                device.unlockForConfiguration()
            } catch {}
        }
    }

    /// 恢复硬件连续自动白平衡 (AWB)
    public func setAutoWhiteBalance() {
        isAutoWhiteBalance = true
        videoThreadState.withLock { state in
            state.isAutoWhiteBalance = true
            state.pendingSpotWBSample = nil
            state.spotWBInFlight = false
            state.spotWBInFlightDeadline = 0
            state.wbSettledSyncTime = .zero
            state.wbFallbackReadyTime = CFAbsoluteTimeGetCurrent() + 0.14
        }
        sessionQueue.async { [weak self] in
            guard let device = self?.activeVideoDevice,
                  device.isWhiteBalanceModeSupported(.continuousAutoWhiteBalance) else { return }
            do {
                try device.lockForConfiguration()
                device.whiteBalanceMode = .continuousAutoWhiteBalance
                device.unlockForConfiguration()
            } catch {}
        }
    }

    /// 切入硬件手动白平衡（开尔文色温 2500K~8500K + 色调 -100~+100，严格钳制硬件增益范围防止越界异常）
    public func setManualWhiteBalance(temperature: Float? = nil, tint: Float? = nil) {
        let nextTemp = min(8500.0, max(2500.0, temperature ?? whiteBalanceTemperature))
        let nextTint = min(100.0, max(-100.0, tint ?? whiteBalanceTint))
        isAutoWhiteBalance = false
        whiteBalanceTemperature = nextTemp
        whiteBalanceTint = nextTint
        videoThreadState.withLock { state in
            state.isAutoWhiteBalance = false
            state.pendingSpotWBSample = nil
            state.spotWBInFlight = false
            state.spotWBInFlightDeadline = 0
            state.wbSettledSyncTime = .zero
            state.wbFallbackReadyTime = CFAbsoluteTimeGetCurrent() + 0.14
        }

        sessionQueue.async { [weak self] in
            guard let device = self?.activeVideoDevice,
                  device.isWhiteBalanceModeSupported(.locked) else { return }
            let tt = AVCaptureDevice.WhiteBalanceTemperatureAndTintValues(
                temperature: nextTemp,
                tint: nextTint
            )
            let rawGains = device.deviceWhiteBalanceGains(for: tt)
            let maxGain = max(1.0, device.maxWhiteBalanceGain)
            let safeGains = AVCaptureDevice.WhiteBalanceGains(
                redGain: min(maxGain, max(1.0, rawGains.redGain)),
                greenGain: min(maxGain, max(1.0, rawGains.greenGain)),
                blueGain: min(maxGain, max(1.0, rawGains.blueGain))
            )
            do {
                try device.lockForConfiguration()
                device.setWhiteBalanceModeLocked(with: safeGains, completionHandler: nil)
                device.unlockForConfiguration()
            } catch {}
        }
    }

    /// 点测白平衡（灰卡/白点取样，支持轻点与长按拖动实时采样）：
    /// 在硬件白平衡生效后的滤镜前原生视频帧上采样线性 RGB 均值，结合当前传感器白平衡增益精确反解中和偏色的新色温/色调并锁定硬件白平衡
    public func sampleWhiteBalance(
        at normalizedViewPoint: CGPoint,
        viewfinderSize: CGSize,
        isContinuousDrag: Bool = false,
        completion: @escaping @MainActor @Sendable (SpotWhiteBalanceResult) -> Void
    ) {
        guard isSessionRunning, hasReceivedFirstFrame,
              viewfinderSize.width > 1, viewfinderSize.height > 1 else {
            completion(.unavailable)
            return
        }
        let req = PendingSpotWBSample(
            normalizedPoint: normalizedViewPoint,
            viewfinderSize: viewfinderSize,
            isContinuousDrag: isContinuousDrag,
            completion: completion
        )
        videoThreadState.withLock { $0.pendingSpotWBSample = req }
    }

    public func setZoomFactor(_ factor: CGFloat, animated: Bool = true) {
        let clamped = min(maxZoomFactor, max(minZoomFactor, factor))
        currentZoomFactor = clamped
        let configSnapshot = captureConfig

        let shouldSchedule = zoomLock.withLock { state -> Bool in
            state.factor = clamped
            state.config = configSnapshot
            state.animated = animated
            if state.scheduled { return false }
            state.scheduled = true
            return true
        }
        guard shouldSchedule else { return }

        sessionQueue.async { [weak self] in
            guard let self else { return }
            let req = self.zoomLock.withLock { state -> (CGFloat, CapturePipelineConfig, Bool) in
                state.scheduled = false
                return (state.factor, state.config, state.animated)
            }
            self.applyZoomPlanOnSessionQueue(
                requestedZoom: req.0,
                config: req.1,
                animated: req.2
            )
        }
    }

    public func cycleFlashMode() {
        switch flashMode {
        case .off: flashMode = .auto
        case .auto: flashMode = .on
        case .on: flashMode = .off
        @unknown default: flashMode = .off
        }
    }

    public func setCaptureFormat(_ mode: CaptureFormatMode) {
        captureConfig.formatMode = mode
    }

    public func setExportFormat(_ format: PhotoExportFormat) {
        captureConfig.exportFormat = format
    }

    public func setRAWDevelopMode(_ mode: RAWDevelopMode) {
        captureConfig.rawDevelopMode = mode
    }

    public func setPhotoQuality(_ mode: PhotoQualityMode) {
        captureConfig.qualityMode = mode
    }

    public func setViewfinderStabilization(_ mode: ViewfinderStabilizationMode) {
        captureConfig.viewfinderStabilization = mode
    }

    public func setSuperSamplingZoomEnabled(_ enabled: Bool) {
        captureConfig.superSamplingZoomEnabled = enabled
    }

    public func toggleSuperSamplingZoom() {
        captureConfig.superSamplingZoomEnabled.toggle()
    }

    public func setSuperSamplingOutputMode(_ mode: SuperSamplingOutputMode) {
        captureConfig.superSamplingOutputMode = mode
    }

    public func setEmbedLocationMetadata(_ enabled: Bool) {
        captureConfig.embedLocationMetadata = enabled
    }

    public func toggleEmbedLocationMetadata() {
        captureConfig.embedLocationMetadata.toggle()
    }

    public func setPhotoHDRMode(_ mode: PhotoHDRMode) {
        if mode != .off {
            lastNonOffHDRMode = mode
        }
        captureConfig.hdrMode = mode
    }

    public func togglePhotoHDR() {
        if captureConfig.hdrMode.isEnabled {
            lastNonOffHDRMode = captureConfig.hdrMode
            captureConfig.hdrMode = .off
        } else {
            captureConfig.hdrMode = lastNonOffHDRMode == .off ? .standard : lastNonOffHDRMode
        }
    }

    public func toggleHistogram() {
        captureConfig.showHistogram.toggle()
    }

    public func setHistogramMode(_ mode: HistogramDisplayMode) {
        captureConfig.histogramMode = mode
    }

    public func cycleHistogramMode() {
        captureConfig.histogramMode = (captureConfig.histogramMode == .rgbOverlay) ? .luminance : .rgbOverlay
    }

    /// 在 sessionQueue 上统一解算并应用硬件/软件混合变焦（确保 1.5× 锁定 1× 采 48MP、2× 优先命中硬件原生 12MP、Bayer RAW 严守 1× 防崩）
    private nonisolated func applyZoomPlanOnSessionQueue(
        requestedZoom: CGFloat,
        config: CapturePipelineConfig,
        animated: Bool
    ) {
        guard let device = activeVideoDevice else { return }
        let caps = StabilizationController.inspectCapabilities(photoOutput: photoOutput, device: device)
        let plan = ZoomSuperSamplingPlan.resolve(
            requestedZoomFactor: requestedZoom,
            superSamplingEnabled: config.superSamplingZoomEnabled,
            outputMode: config.superSamplingOutputMode,
            formatMode: config.formatMode,
            qualityMode: config.qualityMode,
            supports48MP: caps.supports48MPSensor,
            supportsHardware2xNative: caps.supportsHardware2xNative,
            supportsMetalFX: renderPipeline.supportsMetalFXSpatialScaling,
            currentISO: 0
        )

        let targetHW = min(
            min(10.0, device.activeFormat.videoMaxZoomFactor),
            max(device.minAvailableVideoZoomFactor, plan.hardwareZoomFactor)
        )
        let prevSoftwareZoom = videoThreadState.withLock { $0.softwareZoomFactor }
        let hwNeedsChange = abs(device.videoZoomFactor - targetHW) > 0.005
        let crossesHybridBoundary = (plan.softwareCropFactor > 1.001) != (prevSoftwareZoom > 1.001)

        if hwNeedsChange {
            do {
                try device.lockForConfiguration()
                if device.isRampingVideoZoom {
                    device.cancelVideoZoomRamp()
                }
                if animated && !crossesHybridBoundary && plan.softwareCropFactor <= 1.001 {
                    device.ramp(toVideoZoomFactor: targetHW, withRate: 16.0)
                } else {
                    device.videoZoomFactor = targetHW
                }
                device.unlockForConfiguration()
            } catch {}
            // 硬件与软件裁切同时切换时立刻对齐虚拟裁切倍率，防止出现 1.5× ↔ 2× 跳变过冲
            previewRenderer.snapSoftwareZoom(plan.softwareCropFactor)
        } else if !animated {
            // 无极缩放连续捏合/拖尺时直接跟手更新软件裁切倍率，杜绝缓动滞后
            previewRenderer.snapSoftwareZoom(plan.softwareCropFactor)
        }

        videoThreadState.withLock { state in
            state.softwareZoomFactor = plan.softwareCropFactor
            state.activeZoomStrategy = plan.strategyDescription
        }

        let effectiveLogicalZoom: CGFloat = plan.softwareCropFactor > 1.001
            ? plan.requestedZoomFactor
            : targetHW
        let strategyDesc = plan.strategyDescription

        Task { @MainActor [weak self] in
            guard let self else { return }
            if animated, abs(self.currentZoomFactor - effectiveLogicalZoom) > 0.005 {
                self.currentZoomFactor = effectiveLogicalZoom
            }
            self.telemetry.activeZoomStrategyDescription = strategyDesc
        }
    }

    // MARK: - 拍照触发
    public func capturePhoto() {
        guard isSessionRunning, !isCapturingPhoto else { return }
        isCapturingPhoto = true

        let configSnapshot = captureConfig
        let flashSnapshot = flashMode
        let lockedPreset = presetStore.effectiveActivePreset
        let requestedZoomSnapshot = currentZoomFactor
        let capturedAt = Date()
        let locationSnapshot = configSnapshot.embedLocationMetadata ? locationManager.currentLocationMetadata() : nil
        let wbAuto = isAutoWhiteBalance
        let wbTemp = whiteBalanceTemperature
        let wbTint = whiteBalanceTint
        let evBias = exposureBias
        let appVersion = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.1.0"
        let deviceModel = UIDevice.current.model

        triggerPhotoCaptureInternal(
            config: configSnapshot,
            flash: flashSnapshot,
            lockedPreset: lockedPreset,
            requestedZoom: requestedZoomSnapshot,
            capturedAt: capturedAt,
            locationSnapshot: locationSnapshot,
            isAutoWhiteBalance: wbAuto,
            whiteBalanceTemperature: wbTemp,
            whiteBalanceTint: wbTint,
            exposureBias: evBias,
            appVersion: appVersion,
            deviceModel: deviceModel,
            auditCompletion: nil
        )
    }

    private func triggerPhotoCaptureInternal(
        config: CapturePipelineConfig,
        flash: AVCaptureDevice.FlashMode,
        lockedPreset: FilmPreset,
        requestedZoom: CGFloat = 1.0,
        capturedAt: Date = Date(),
        locationSnapshot: PhotoLocationMetadata? = nil,
        isAutoWhiteBalance: Bool = true,
        whiteBalanceTemperature: Float? = nil,
        whiteBalanceTint: Float? = nil,
        exposureBias: Float? = nil,
        appVersion: String = "0.1.0",
        deviceModel: String? = nil,
        auditCompletion: (@Sendable (DevelopedPhotoBundle?, Data?, Bool, String) -> Void)?
    ) {
        sessionQueue.async { [weak self] in
            guard let self else { return }
            guard self.captureSession.isRunning,
                  let photoConn = self.photoOutput.connection(with: .video),
                  photoConn.isEnabled && photoConn.isActive else {
                Task { @MainActor [weak self] in
                    self?.isCapturingPhoto = false
                }
                auditCompletion?(nil, nil, false, "Session not active")
                return
            }

            // 按当前物理重力方向同步照片旋转角（横握手机也能拍出正向照片！）
            if let coordinator = self.rotationCoordinator {
                let captureAngle = coordinator.videoRotationAngleForHorizonLevelCapture
                if photoConn.isVideoRotationAngleSupported(captureAngle) {
                    photoConn.videoRotationAngle = captureAngle
                }
            }

            let caps = StabilizationController.inspectCapabilities(
                photoOutput: self.photoOutput,
                device: self.activeVideoDevice
            )
            let liveISO = self.activeVideoDevice?.iso ?? 0
            let zoomPlan = ZoomSuperSamplingPlan.resolve(
                requestedZoomFactor: requestedZoom,
                superSamplingEnabled: config.superSamplingZoomEnabled,
                outputMode: config.superSamplingOutputMode,
                formatMode: config.formatMode,
                qualityMode: config.qualityMode,
                supports48MP: caps.supports48MPSensor,
                supportsHardware2xNative: caps.supportsHardware2xNative,
                supportsMetalFX: self.renderPipeline.supportsMetalFXSpatialScaling,
                currentISO: liveISO
            )

            // 防御性校验：拍照瞬间硬件倍率必须严格满足计划（尤其纯 Bayer RAW 必须为 1.0，杜绝崩溃）
            if let device = self.activeVideoDevice {
                let targetHW = min(
                    min(10.0, device.activeFormat.videoMaxZoomFactor),
                    max(device.minAvailableVideoZoomFactor, zoomPlan.hardwareZoomFactor)
                )
                if abs(device.videoZoomFactor - targetHW) > 0.01 {
                    do {
                        try device.lockForConfiguration()
                        if device.isRampingVideoZoom {
                            device.cancelVideoZoomRamp()
                        }
                        device.videoZoomFactor = targetHW
                        device.unlockForConfiguration()
                    } catch {}
                }
            }

            let resolved = StabilizationController.makePhotoCaptureSettings(
                config: config,
                photoOutput: self.photoOutput,
                device: self.activeVideoDevice,
                flashMode: flash,
                zoomPlan: zoomPlan
            )

            let colorSpaceName: String = {
                guard let space = self.activeVideoDevice?.activeColorSpace else { return "Display P3" }
                switch space {
                case .P3_D65: return "Display P3"
                case .sRGB: return "sRGB"
                case .HLG_BT2020: return "HLG BT.2020"
                default: return "Display P3"
                }
            }()
            var extraKeywords: [String] = []
            if config.superSamplingZoomEnabled && requestedZoom > 1.02 {
                extraKeywords.append("SuperSampling")
            }

            let captureMeta = PhotoCaptureMetadata(
                capturedAt: capturedAt,
                timeZone: .current,
                location: locationSnapshot,
                softwareName: "GR Film Cam",
                softwareVersion: appVersion,
                deviceMake: "Apple",
                deviceModel: deviceModel,
                presetName: lockedPreset.name,
                recipe: lockedPreset.recipe,
                captureFormat: config.formatMode,
                rawDevelopMode: config.formatMode == .heif ? nil : config.rawDevelopMode,
                qualityMode: config.qualityMode,
                requestedZoomFactor: requestedZoom,
                softwareCropFactor: zoomPlan.softwareCropFactor,
                zoomStrategyDescription: zoomPlan.strategyDescription,
                isAutoWhiteBalance: isAutoWhiteBalance,
                whiteBalanceTemperature: whiteBalanceTemperature,
                whiteBalanceTint: whiteBalanceTint,
                exposureBias: exposureBias,
                oisStatus: nil,
                colorSpaceName: colorSpaceName,
                hdrMode: config.hdrMode,
                extraKeywords: extraKeywords
            )

            let uniqueID = resolved.settings.uniqueID
            self.inFlightLock.withLock { dict in
                dict[uniqueID] = InFlightCapture(
                    presetSnapshot: lockedPreset,
                    expectsRAW: resolved.expectsRAW,
                    expectsProRAW: resolved.expectsProRAW,
                    exportFormat: config.exportFormat,
                    rawDevelopMode: config.rawDevelopMode,
                    hdrMode: config.hdrMode,
                    zoomPostProcess: zoomPlan.postProcess,
                    zoomStrategyDescription: zoomPlan.strategyDescription,
                    captureMetadata: captureMeta,
                    rawData: nil,
                    compressedData: nil,
                    oisStatus: .unsupported,
                    auditCompletion: auditCompletion
                )
            }

            self.photoOutput.capturePhoto(with: resolved.settings, delegate: self)
        }
    }

    public func loadReferenceImageDataForGrading(_ data: Data, filename: String = "ImportedReference.jpg") {
        Task { [weak self] in
            let orientedCG = await Task.detached(priority: .userInitiated) {
                CapturedPhotoStore.decodeOrientedCGImage(from: data, maxPixelSize: 1800)
            }.value
            guard let self, let orientedCG else { return }
            self.lastMasterCGImage = orientedCG
            self.lastCaptureFilename = filename
        }
    }

    // MARK: - 会话配置（原生 YUV、Display P3 广色域、RotationCoordinator、通知监听）
    private func configureAndStartSession(startImmediately: Bool = true) {
        hasConfiguredSession = true
        let initialConfig = captureConfig
        sessionQueue.async { [weak self] in
            guard let self else { return }
            if self.captureSession.inputs.isEmpty {
                self.captureSession.beginConfiguration()
                self.captureSession.sessionPreset = .photo
                self.captureSession.automaticallyConfiguresCaptureDeviceForWideColor = true

                guard let camera = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back),
                      let input = try? AVCaptureDeviceInput(device: camera),
                      self.captureSession.canAddInput(input) else {
                    self.captureSession.commitConfiguration()
                    Task { @MainActor [weak self] in
                        self?.permissionErrorMessage = L10n.tr("session.no_rear_camera")
                    }
                    return
                }
                self.activeVideoDevice = camera
                self.captureSession.addInput(input)

                // 配置连续自动对焦、自动测光与自动白平衡
                do {
                    try camera.lockForConfiguration()
                    if camera.isFocusModeSupported(.continuousAutoFocus) {
                        camera.focusMode = .continuousAutoFocus
                    }
                    if camera.isExposureModeSupported(.continuousAutoExposure) {
                        camera.exposureMode = .continuousAutoExposure
                    }
                    if camera.isWhiteBalanceModeSupported(.continuousAutoWhiteBalance) {
                        camera.whiteBalanceMode = .continuousAutoWhiteBalance
                    }
                    camera.unlockForConfiguration()
                } catch {}

                if self.captureSession.canAddOutput(self.photoOutput) {
                    self.captureSession.addOutput(self.photoOutput)
                    self.photoOutput.maxPhotoQualityPrioritization = .quality

                    // 仅在支持 Apple ProRAW 时开启能力开关（非 Pro 机型保持 false，避免无关格式切换）
                    if self.photoOutput.isAppleProRAWSupported {
                        self.photoOutput.isAppleProRAWEnabled = true
                    }

                    // 解锁 48MP 传感器上限（若硬件支持 8064×6048 则设为上限，供 1.5× 超采样动态按帧请求；
                    // 非 48MP 机型则精准选定 12MP 4:3，避开无 deferred 时静默降级的 24MP 档位）
                    let caps = StabilizationController.inspectCapabilities(photoOutput: self.photoOutput, device: camera)
                    if let outputCap = caps.full48MPDimensions ?? caps.standard12MPDimensions {
                        self.photoOutput.maxPhotoDimensions = outputCap
                    }
                }

                // 遵循 Apple 官方最佳实践：使用传感器原生高效 Full-Range YUV，不在 videoConnection 上做像素拷贝旋转
                self.videoDataOutput.alwaysDiscardsLateVideoFrames = true
                if self.videoDataOutput.availableVideoPixelFormatTypes.contains(kCVPixelFormatType_420YpCbCr8BiPlanarFullRange) {
                    self.videoDataOutput.videoSettings = [
                        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
                    ]
                } else {
                    self.videoDataOutput.videoSettings = [
                        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA
                    ]
                }
                self.videoDataOutput.setSampleBufferDelegate(self, queue: self.videoSampleQueue)
                if self.captureSession.canAddOutput(self.videoDataOutput) {
                    self.captureSession.addOutput(self.videoDataOutput)
                }

                // 使用 iOS 17 官方 RotationCoordinator 同步静态拍照重力旋转；
                // 注意：当 previewLayer == nil 时，RotationCoordinator.videoRotationAngleForHorizonLevelPreview 固定返回 0，
                // 因此对于竖屏锁定的 UI 与后置广角传感器，GPU 取景旋转应根据摄像头位置设为 .right (90° 顺时针)
                let coordinator = AVCaptureDevice.RotationCoordinator(device: camera, previewLayer: nil)
                self.rotationCoordinator = coordinator
                let previewOrientation: CGImagePropertyOrientation = (camera.position == .front) ? .leftMirrored : .right
                self.videoThreadState.withLock { $0.previewOrientation = previewOrientation }
                if let photoConn = self.photoOutput.connection(with: .video) {
                    let angle = coordinator.videoRotationAngleForHorizonLevelCapture
                    if photoConn.isVideoRotationAngleSupported(angle) {
                        photoConn.videoRotationAngle = angle
                    }
                }
                self.captureRotationObservation = coordinator.observe(\.videoRotationAngleForHorizonLevelCapture, options: [.new]) { [weak self] _, change in
                    guard let self, let angle = change.newValue else { return }
                    self.sessionQueue.async {
                        if let photoConn = self.photoOutput.connection(with: .video),
                           photoConn.isVideoRotationAngleSupported(angle) {
                            photoConn.videoRotationAngle = angle
                        }
                    }
                }

                self.registerSessionObservers(for: camera)
                self.captureSession.commitConfiguration()
            }

            self.syncViewfinderVideoHDR(for: initialConfig.formatMode, device: self.activeVideoDevice)

            let initialZoom: CGFloat = 1.0
            self.applyZoomPlanOnSessionQueue(
                requestedZoom: initialZoom,
                config: initialConfig,
                animated: false
            )

            let (lastOIS, activeStrategy, lastDims, locStatus, lastHDR) = self.videoThreadState.withLock {
                ($0.lastPhotoOISStatus, $0.activeZoomStrategy, $0.lastCapturedDimensions, $0.locationStatus, $0.lastCapturedHDR)
            }
            let updatedTelemetry = StabilizationController.applyViewfinderStabilization(
                config: initialConfig,
                to: self.videoDataOutput,
                photoOutput: self.photoOutput,
                device: self.activeVideoDevice,
                lastOISStatus: lastOIS,
                activeZoomStrategy: activeStrategy,
                lastCapturedDimensions: lastDims,
                supportsMetalFX: self.renderPipeline.supportsMetalFXSpatialScaling,
                locationStatus: locStatus,
                lastCapturedHDR: lastHDR
            )

            let minEV = max(-2.0, self.activeVideoDevice?.minExposureTargetBias ?? -2.0)
            let maxEV = min(2.0, self.activeVideoDevice?.maxExposureTargetBias ?? 2.0)
            let hwMinZoom = self.activeVideoDevice?.minAvailableVideoZoomFactor ?? 1.0
            let hwMaxZoom = min(10.0, self.activeVideoDevice?.activeFormat.videoMaxZoomFactor ?? 6.0)

            if startImmediately && !self.captureSession.isRunning {
                self.captureSession.startRunning()
            }
            let running = self.captureSession.isRunning

            Task { @MainActor [weak self] in
                guard let self else { return }
                self.telemetry = updatedTelemetry
                self.minExposureBias = minEV
                self.maxExposureBias = maxEV
                self.minZoomFactor = hwMinZoom
                self.maxZoomFactor = max(hwMinZoom, hwMaxZoom)
                self.availableZoomOptions = [
                    FocalZoomOption(id: "1x", label: "1×", zoomFactor: 1.0),
                    FocalZoomOption(id: "1.5x", label: "1.5×", zoomFactor: 1.5),
                    FocalZoomOption(id: "2x", label: "2×", zoomFactor: 2.0)
                ]
                // 如果当前机型不支持用户选择的 RAW 模式，安全回退到可用模式
                if self.captureConfig.formatMode == .proRAW && !updatedTelemetry.supportsProRAW {
                    self.captureConfig.formatMode = updatedTelemetry.supportsBayerRAW ? .bayerRAW : .heif
                } else if self.captureConfig.formatMode == .bayerRAW && !updatedTelemetry.supportsBayerRAW {
                    self.captureConfig.formatMode = .heif
                }
                self.isSessionRunning = running
                self.permissionErrorMessage = nil

                #if DEBUG
                self.runDebugAuditCaptureIfRequested()
                #endif
            }
        }
    }

    private nonisolated func registerSessionObservers(for device: AVCaptureDevice) {
        let nc = NotificationCenter.default
        if let obs = subjectAreaObserver { nc.removeObserver(obs) }
        subjectAreaObserver = nc.addObserver(
            forName: AVCaptureDevice.subjectAreaDidChangeNotification,
            object: device,
            queue: nil
        ) { [weak self] _ in
            self?.restoreContinuousFocusAndExposure()
        }

        if let obs = sessionInterruptedObserver { nc.removeObserver(obs) }
        sessionInterruptedObserver = nc.addObserver(
            forName: AVCaptureSession.wasInterruptedNotification,
            object: captureSession,
            queue: nil
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.isSessionRunning = false
            }
        }

        if let obs = sessionInterruptionEndedObserver { nc.removeObserver(obs) }
        sessionInterruptionEndedObserver = nc.addObserver(
            forName: AVCaptureSession.interruptionEndedNotification,
            object: captureSession,
            queue: nil
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.resumeSession()
            }
        }

        if let obs = sessionRuntimeErrorObserver { nc.removeObserver(obs) }
        sessionRuntimeErrorObserver = nc.addObserver(
            forName: AVCaptureSession.runtimeErrorNotification,
            object: captureSession,
            queue: nil
        ) { [weak self] notification in
            guard let error = notification.userInfo?[AVCaptureSessionErrorKey] as? AVError,
                  error.code == .mediaServicesWereReset else { return }
            Task { @MainActor [weak self] in
                self?.resumeSession()
            }
        }
    }

    private func syncCaptureConfiguration() {
        let currentConfig = captureConfig
        let requestedZoom = currentZoomFactor
        histogramModel.isEnabled = currentConfig.showHistogram
        histogramModel.displayMode = currentConfig.histogramMode
        previewRenderer.setHistogramEnabled(currentConfig.showHistogram)
        locationManager.updateTracking(
            enabled: currentConfig.embedLocationMetadata,
            isCameraActive: cameraAuthorized && !isPausedByOverlayOrBackground,
            requestPermissionIfNeeded: currentConfig.embedLocationMetadata
        )
        sessionQueue.async { [weak self] in
            guard let self else { return }
            self.syncViewfinderVideoHDR(for: currentConfig.formatMode, device: self.activeVideoDevice)
            self.applyZoomPlanOnSessionQueue(
                requestedZoom: requestedZoom,
                config: currentConfig,
                animated: false
            )
            let (lastOIS, activeStrategy, lastDims, locStatus, lastHDR) = self.videoThreadState.withLock {
                ($0.lastPhotoOISStatus, $0.activeZoomStrategy, $0.lastCapturedDimensions, $0.locationStatus, $0.lastCapturedHDR)
            }
            let updatedTelemetry = StabilizationController.applyViewfinderStabilization(
                config: currentConfig,
                to: self.videoDataOutput,
                photoOutput: self.photoOutput,
                device: self.activeVideoDevice,
                lastOISStatus: lastOIS,
                activeZoomStrategy: activeStrategy,
                lastCapturedDimensions: lastDims,
                supportsMetalFX: self.renderPipeline.supportsMetalFXSpatialScaling,
                locationStatus: locStatus,
                lastCapturedHDR: lastHDR
            )
            Task { @MainActor [weak self] in
                self?.telemetry = updatedTelemetry
            }
        }
    }

    private func presentSaveBanner(_ text: String, isError: Bool) {
        saveFeedbackMessage = text
        saveFeedbackIsError = isError
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(2.2))
            if self?.saveFeedbackMessage == text {
                self?.saveFeedbackMessage = nil
            }
        }
    }

    /// 按采集格式同步取景器 Video HDR：
    /// 纯 Bayer RAW 为单帧 12MP 线性输出（无多帧 HDR 合成），关闭取景流 Video HDR 以保持动态范围所见即所得
    private nonisolated func syncViewfinderVideoHDR(for formatMode: CaptureFormatMode, device: AVCaptureDevice?) {
        guard let device, device.activeFormat.isVideoHDRSupported else { return }
        let shouldEnableVideoHDR = (formatMode != .bayerRAW)
        let needsChange = (device.automaticallyAdjustsVideoHDREnabled != shouldEnableVideoHDR)
            || (!shouldEnableVideoHDR && device.isVideoHDREnabled)
        guard needsChange else { return }
        do {
            try device.lockForConfiguration()
            if shouldEnableVideoHDR {
                device.automaticallyAdjustsVideoHDREnabled = true
            } else {
                device.automaticallyAdjustsVideoHDREnabled = false
                device.isVideoHDREnabled = false
            }
            device.unlockForConfiguration()
        } catch {}
    }
}

// MARK: - 实时视频流代理（零 SwiftUI 刷新、零拷贝 GPU 直推 MTKView）
extension CameraSessionManager: AVCaptureVideoDataOutputSampleBufferDelegate {
    public nonisolated func captureOutput(
        _ output: AVCaptureOutput,
        didOutput sampleBuffer: CMSampleBuffer,
        from connection: AVCaptureConnection
    ) {
        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        let framePTS = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        let (bypass, orientation, softwareZoom, needsNotifyFirst, shouldPollAWB, spotWBRequest) = videoThreadState.withLock { state -> (Bool, CGImagePropertyOrientation, CGFloat, Bool, Bool, PendingSpotWBSample?) in
            let first = !state.firstFrameNotified
            if first { state.firstFrameNotified = true }
            let now = CFAbsoluteTimeGetCurrent()
            let poll = state.isAutoWhiteBalance && (now - state.lastAWBPollTimestamp > 0.35)
            if poll { state.lastAWBPollTimestamp = now }

            var readySpotReq: PendingSpotWBSample? = nil
            let effectiveInFlight = state.spotWBInFlight && now < state.spotWBInFlightDeadline
            if !effectiveInFlight && state.spotWBInFlight {
                state.spotWBInFlight = false
            }
            if let pending = state.pendingSpotWBSample, !effectiveInFlight {
                let settled: Bool = {
                    if state.wbSettledSyncTime.isValid && state.wbSettledSyncTime > .zero && framePTS.isValid {
                        return CMTimeCompare(framePTS, state.wbSettledSyncTime) >= 0 || now >= state.wbFallbackReadyTime
                    }
                    return now >= state.wbFallbackReadyTime
                }()
                if settled {
                    readySpotReq = pending
                    state.pendingSpotWBSample = nil
                    state.spotWBInFlight = true
                    state.spotWBInFlightDeadline = now + 0.65
                }
            }
            return (state.bypassFilter, state.previewOrientation, state.softwareZoomFactor, first, poll, readySpotReq)
        }

        // 若有待处理的画面取白点请求，直接对滤镜前原生视频帧做 1×1 线性均值采样，随即释放 PixelBuffer
        if let spotWBRequest {
            let linearRGB = measureLinearPatchRGB(
                pixelBuffer: pixelBuffer,
                orientation: orientation,
                softwareZoom: softwareZoom,
                normalizedPoint: spotWBRequest.normalizedPoint,
                viewfinderSize: spotWBRequest.viewfinderSize
            )
            resolveAndApplySpotWhiteBalance(sampledLinearRGB: linearRGB, completion: spotWBRequest.completion)
        }

        let snapshot = presetStore.currentRenderSnapshot()
        previewRenderer.enqueueFrame(
            pixelBuffer: pixelBuffer,
            orientation: orientation,
            bypassFilter: bypass,
            softwareZoomFactor: softwareZoom,
            snapshot: snapshot
        )

        if shouldPollAWB {
            sessionQueue.async { [weak self] in
                guard let self, let device = self.activeVideoDevice else { return }
                let rawGains = device.deviceWhiteBalanceGains
                let maxGain = max(1.0, device.maxWhiteBalanceGain)
                guard rawGains.redGain.isFinite, rawGains.greenGain.isFinite, rawGains.blueGain.isFinite else { return }
                let safeGains = AVCaptureDevice.WhiteBalanceGains(
                    redGain: min(maxGain, max(1.0, rawGains.redGain)),
                    greenGain: min(maxGain, max(1.0, rawGains.greenGain)),
                    blueGain: min(maxGain, max(1.0, rawGains.blueGain))
                )
                let tt = device.temperatureAndTintValues(for: safeGains)
                let temp = min(8500.0, max(2500.0, tt.temperature))
                let tint = min(100.0, max(-100.0, tt.tint))
                Task { @MainActor [weak self] in
                    guard let self, self.isAutoWhiteBalance else { return }
                    self.whiteBalanceTemperature = temp
                    self.whiteBalanceTint = tint
                }
            }
        }

        if needsNotifyFirst {
            Task { @MainActor [weak self] in
                self?.hasReceivedFirstFrame = true
            }
        }
    }

    /// 在滤镜前原始方向/虚拟裁切图像上测量点击区域的线性 RGB 均值
    private nonisolated func measureLinearPatchRGB(
        pixelBuffer: CVPixelBuffer,
        orientation: CGImagePropertyOrientation,
        softwareZoom: CGFloat,
        normalizedPoint: CGPoint,
        viewfinderSize: CGSize
    ) -> SIMD3<Float>? {
        var ci = CIImage(cvPixelBuffer: pixelBuffer).oriented(orientation)
        if softwareZoom > 1.001 {
            ci = renderPipeline.centerCrop(ci, factor: softwareZoom)
        }
        guard !ci.extent.isEmpty else { return nil }

        let sampleRect = WhiteBalanceSpotSolver.sampleRectInCIImage(
            normalizedViewPoint: normalizedPoint,
            viewfinderSize: viewfinderSize,
            imageExtent: ci.extent
        )
        guard let avgFilter = CIFilter(name: "CIAreaAverage") else { return nil }
        avgFilter.setValue(ci, forKey: kCIInputImageKey)
        avgFilter.setValue(CIVector(cgRect: sampleRect), forKey: kCIInputExtentKey)
        guard let avgOut = avgFilter.outputImage else {
            return nil
        }

        var rgba = [Float](repeating: 0, count: 4)
        renderPipeline.ciContext.render(
            avgOut,
            toBitmap: &rgba,
            rowBytes: MemoryLayout<Float>.size * 4,
            bounds: CGRect(x: 0, y: 0, width: 1, height: 1),
            format: .RGBAf,
            colorSpace: renderPipeline.workingColorSpace
        )
        return SIMD3<Float>(rgba[0], rgba[1], rgba[2])
    }

    private nonisolated func resolveAndApplySpotWhiteBalance(
        sampledLinearRGB: SIMD3<Float>?,
        completion: @escaping @MainActor @Sendable (SpotWhiteBalanceResult) -> Void
    ) {
        guard let sampledLinearRGB else {
            videoThreadState.withLock { $0.spotWBInFlight = false }
            Task { @MainActor in completion(.unavailable) }
            return
        }

        sessionQueue.async { [weak self] in
            guard let self,
                  let device = self.activeVideoDevice,
                  device.isWhiteBalanceModeSupported(.locked) else {
                self?.videoThreadState.withLock { $0.spotWBInFlight = false }
                Task { @MainActor in completion(.unavailable) }
                return
            }

            let rawCurrent = device.deviceWhiteBalanceGains
            let maxGain = max(1.0, device.maxWhiteBalanceGain)
            guard rawCurrent.redGain.isFinite,
                  rawCurrent.greenGain.isFinite,
                  rawCurrent.blueGain.isFinite else {
                self.videoThreadState.withLock { $0.spotWBInFlight = false }
                Task { @MainActor in completion(.unavailable) }
                return
            }

            let currentGains = SIMD3<Float>(
                min(maxGain, max(1.0, rawCurrent.redGain)),
                min(maxGain, max(1.0, rawCurrent.greenGain)),
                min(maxGain, max(1.0, rawCurrent.blueGain))
            )

            switch WhiteBalanceSpotSolver.solveNeutralizingGains(
                currentGains: currentGains,
                sampledLinearRGB: sampledLinearRGB,
                maxGain: maxGain
            ) {
            case .tooDark:
                self.videoThreadState.withLock { $0.spotWBInFlight = false }
                Task { @MainActor in completion(.tooDark) }
                return
            case .clippedHighlights:
                self.videoThreadState.withLock { $0.spotWBInFlight = false }
                Task { @MainActor in completion(.clippedHighlights) }
                return
            case .resolved(let solvedGains):
                let candidateGains = AVCaptureDevice.WhiteBalanceGains(
                    redGain: solvedGains.x,
                    greenGain: solvedGains.y,
                    blueGain: solvedGains.z
                )
                let tt = device.temperatureAndTintValues(for: candidateGains)
                let clampedTemp = min(8500.0, max(2500.0, tt.temperature.isFinite ? tt.temperature : 5200.0))
                let clampedTint = min(100.0, max(-100.0, tt.tint.isFinite ? tt.tint : 0.0))

                // 使用与 2D 矩阵完全一致的钳制色温/色调重新映射硬件增益，保证矩阵准星与实拍增益 1:1 严格对齐
                let alignedTT = AVCaptureDevice.WhiteBalanceTemperatureAndTintValues(
                    temperature: clampedTemp,
                    tint: clampedTint
                )
                let alignedRaw = device.deviceWhiteBalanceGains(for: alignedTT)
                let safeLockedGains = AVCaptureDevice.WhiteBalanceGains(
                    redGain: min(maxGain, max(1.0, alignedRaw.redGain)),
                    greenGain: min(maxGain, max(1.0, alignedRaw.greenGain)),
                    blueGain: min(maxGain, max(1.0, alignedRaw.blueGain))
                )

                self.videoThreadState.withLock { $0.isAutoWhiteBalance = false }
                do {
                    try device.lockForConfiguration()
                    device.setWhiteBalanceModeLocked(with: safeLockedGains) { [weak self] syncTime in
                        self?.videoThreadState.withLock { state in
                            let now = CFAbsoluteTimeGetCurrent()
                            if syncTime.isValid && syncTime > .zero {
                                state.wbSettledSyncTime = syncTime
                                state.wbFallbackReadyTime = now + 0.35
                            } else {
                                state.wbSettledSyncTime = .zero
                                state.wbFallbackReadyTime = now + 0.16
                            }
                            state.spotWBInFlight = false
                            state.spotWBInFlightDeadline = 0
                        }
                    }
                    device.unlockForConfiguration()
                } catch {
                    self.videoThreadState.withLock { $0.spotWBInFlight = false }
                }

                let previewRGB = SIMD3<Float>(
                    pow(min(1, max(0, sampledLinearRGB.x)), 1.0 / 2.2),
                    pow(min(1, max(0, sampledLinearRGB.y)), 1.0 / 2.2),
                    pow(min(1, max(0, sampledLinearRGB.z)), 1.0 / 2.2)
                )

                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.isAutoWhiteBalance = false
                    self.whiteBalanceTemperature = clampedTemp
                    self.whiteBalanceTint = clampedTint
                    completion(.applied(temperature: clampedTemp, tint: clampedTint, sampledPreviewRGB: previewRGB))
                }
            }
        }
    }
}

// MARK: - 静态拍照代理（按 uniqueID 隔离，单遍冲印，完整保留 EXIF 与 Display P3）
extension CameraSessionManager: AVCapturePhotoCaptureDelegate {
    public nonisolated func photoOutput(
        _ output: AVCapturePhotoOutput,
        didFinishProcessingPhoto photo: AVCapturePhoto,
        error: Error?
    ) {
        let uniqueID = photo.resolvedSettings.uniqueID
        if let error {
            Task { @MainActor [weak self] in
                self?.presentSaveBanner(L10n.fmt("session.capture_failed_fmt", error.localizedDescription), isError: true)
            }
            return
        }

        let data = photo.fileDataRepresentation()
        let isRaw = photo.isRawPhoto
        let ois = photo.lensStabilizationStatus

        inFlightLock.withLock { dict in
            guard var entry = dict[uniqueID] else { return }
            if entry.oisStatus == .unsupported || ois == .active || ois == .off {
                entry.oisStatus = ois
            }
            if isRaw {
                entry.rawData = data
            } else {
                entry.compressedData = data
            }
            dict[uniqueID] = entry
        }
    }

    public nonisolated func photoOutput(
        _ output: AVCapturePhotoOutput,
        didFinishCaptureFor resolvedSettings: AVCaptureResolvedPhotoSettings,
        error: Error?
    ) {
        let uniqueID = resolvedSettings.uniqueID
        let finished = inFlightLock.withLock { dict in
            dict.removeValue(forKey: uniqueID)
        }

        let oisDesc = StabilizationController.describeLensStabilizationStatus(finished?.oisStatus ?? .unsupported)
        videoThreadState.withLock { $0.lastPhotoOISStatus = oisDesc }

        Task { @MainActor [weak self] in
            guard let self else { return }
            self.isCapturingPhoto = false
            self.telemetry.lastPhotoOISStatusDescription = oisDesc
        }

        if let error {
            finished?.auditCompletion?(nil, nil, false, error.localizedDescription)
            Task { @MainActor [weak self] in
                self?.presentSaveBanner(L10n.fmt("session.interrupted_fmt", error.localizedDescription), isError: true)
            }
            return
        }

        guard let finished else { return }

        let useRAW = finished.expectsRAW && (finished.rawData != nil)
        guard let sourceData = (useRAW ? finished.rawData : nil) ?? finished.compressedData ?? finished.rawData else {
            let noDataMsg = L10n.tr("session.no_image_data")
            finished.auditCompletion?(nil, nil, false, noDataMsg)
            Task { @MainActor [weak self] in
                self?.presentSaveBanner(noDataMsg, isError: true)
            }
            return
        }

        let store = presetStore
        let pipeline = renderPipeline
        let lockedPreset = finished.presetSnapshot
        let isProRAW = useRAW && finished.expectsProRAW
        let zoomPostProcess = finished.zoomPostProcess
        let zoomStrategyDesc = finished.zoomStrategyDescription
        var captureMetadata = finished.captureMetadata
        captureMetadata.oisStatus = oisDesc
        let finalCaptureMetadata = captureMetadata
        let auditCompletion = finished.auditCompletion

        Task { @MainActor [weak self] in
            self?.developingPhotoCount += 1
        }

        let capturesDir = captureStore.directoryURL

        photoProcessingQueue.async { [weak self] in
            guard let self else { return }

            // 单遍冲印：一次解码完成中心超分采样/裁切、自适应 HDR 增益图重建、完整 EXIF/GPS/TIFF/IPTC 写入、HEIC 成片与副底片
            guard let bundle = pipeline.developCapturedPhoto(
                rawOrCompressedData: sourceData,
                isRAW: useRAW,
                isProRAW: isProRAW,
                rawDevelopMode: finished.rawDevelopMode,
                preset: lockedPreset,
                store: store,
                zoomPostProcess: zoomPostProcess,
                captureMetadata: finalCaptureMetadata,
                hdrMode: finished.hdrMode,
                exportFormat: finished.exportFormat
            ) else {
                let renderErr = L10n.tr("session.render_failed")
                auditCompletion?(nil, sourceData, useRAW, renderErr)
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.developingPhotoCount = max(0, self.developingPhotoCount - 1)
                    self.presentSaveBanner(renderErr, isError: true)
                }
                return
            }

            let dimsDesc: String = {
                let sw = Int(bundle.sourcePixelSize.width.rounded())
                let sh = Int(bundle.sourcePixelSize.height.rounded())
                let dw = Int(bundle.pixelSize.width.rounded())
                let dh = Int(bundle.pixelSize.height.rounded())
                if sw != dw || sh != dh {
                    return "\(sw)×\(sh) → \(dw)×\(dh)"
                }
                return "\(dw)×\(dh)"
            }()
            let hdrDesc: String = {
                if bundle.isHDR {
                    let stops = log2(max(1.0, bundle.hdrHeadroom))
                    return String(format: "HDR · +%.1f EV (%.1f×)", stops, bundle.hdrHeadroom)
                }
                return "SDR"
            }()
            self.videoThreadState.withLock {
                $0.lastCapturedDimensions = dimsDesc
                $0.lastCapturedHDR = hdrDesc
            }

            if let auditCompletion {
                auditCompletion(bundle, sourceData, useRAW, oisDesc)
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.telemetry.lastCapturedDimensionsDescription = dimsDesc
                    self.telemetry.activeZoomStrategyDescription = zoomStrategyDesc
                    self.telemetry.lastCapturedHDRDescription = hdrDesc
                    self.developingPhotoCount = max(0, self.developingPhotoCount - 1)
                }
                return
            }

            let savedItem = CapturedPhotoStore.writeCaptureFiles(
                in: capturesDir,
                bakedData: bundle.bakedData,
                bakedExtension: bundle.bakedFileExtension,
                masterJPEGData: bundle.masterJPEGData,
                preset: lockedPreset,
                oisStatus: oisDesc,
                hdrMode: bundle.isHDR ? finished.hdrMode : .off
            )
            let thumbUI = bundle.thumbnailCGImage.map { UIImage(cgImage: $0) }

            Task { @MainActor [weak self] in
                guard let self else { return }
                self.telemetry.lastCapturedDimensionsDescription = dimsDesc
                self.telemetry.activeZoomStrategyDescription = zoomStrategyDesc
                self.telemetry.lastCapturedHDRDescription = hdrDesc
                if let item = savedItem {
                    self.captureStore.commitAppendedItem(item, previewThumbnail: thumbUI)
                    self.lastCaptureFilename = item.masterFilename
                }
                if let cg = bundle.masterPreviewCGImage {
                    self.lastMasterCGImage = cg
                }
                if let thumb = thumbUI {
                    self.lastGradedThumbnail = thumb
                }
            }

            // 同步写入 iOS 系统相册（完整保留 Display P3、EXIF/IPTC 与 GPS 地理位置索引）
            self.writePhotoToSystemLibrary(
                bundle.bakedData,
                fileExtension: bundle.bakedFileExtension,
                capturedAt: finalCaptureMetadata.capturedAt,
                location: finalCaptureMetadata.location
            ) { savedOK, errText in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.developingPhotoCount = max(0, self.developingPhotoCount - 1)
                    if savedOK {
                        Haptics.success()
                        self.presentSaveBanner(L10n.tr("session.saved"), isError: false)
                    } else {
                        Haptics.warning()
                        self.presentSaveBanner(errText ?? L10n.tr("session.saved_app_only"), isError: true)
                    }
                }
            }
        }
    }

    private nonisolated func writePhotoToSystemLibrary(
        _ data: Data,
        fileExtension: String? = nil,
        capturedAt: Date,
        location: PhotoLocationMetadata?,
        completion: @escaping @Sendable (Bool, String?) -> Void
    ) {
        let targetUTI: String? = {
            guard let ext = fileExtension?.lowercased() else { return nil }
            if ext == "jpg" || ext == "jpeg" {
                return UTType.jpeg.identifier
            } else if ext == "heic" || ext == "heif" {
                return UTType.heic.identifier
            }
            return nil
        }()
        let saveBlock: @Sendable () -> Void = {
            PHPhotoLibrary.shared().performChanges({
                let creationRequest = PHAssetCreationRequest.forAsset()
                let resourceOptions: PHAssetResourceCreationOptions? = targetUTI.map { uti in
                    let opts = PHAssetResourceCreationOptions()
                    opts.uniformTypeIdentifier = uti
                    return opts
                }
                creationRequest.addResource(with: .photo, data: data, options: resourceOptions)
                creationRequest.creationDate = capturedAt
                if let location, location.isValidCoordinate {
                    creationRequest.location = CameraLocationManager.makeCLLocation(from: location)
                }
            }, completionHandler: { success, error in
                if success {
                    completion(true, nil)
                } else {
                    completion(false, error?.localizedDescription ?? L10n.tr("session.save_photos_failed"))
                }
            })
        }

        let readWriteStatus = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        if readWriteStatus == .authorized || readWriteStatus == .limited {
            saveBlock()
            return
        }

        let addOnlyStatus = PHPhotoLibrary.authorizationStatus(for: .addOnly)
        if addOnlyStatus == .authorized || addOnlyStatus == .limited {
            saveBlock()
            return
        }

        if addOnlyStatus == .notDetermined {
            PHPhotoLibrary.requestAuthorization(for: .addOnly) { [weak self] status in
                let ok = (status == .authorized || status == .limited)
                Task { @MainActor [weak self] in self?.photoLibraryAuthorized = ok }
                if ok {
                    saveBlock()
                } else {
                    completion(false, L10n.tr("session.saved_app_only"))
                }
            }
        } else {
            completion(false, L10n.tr("session.saved_app_only"))
        }
    }

    // MARK: - DEBUG 真机实拍画质闭环自检（仅当显式传入 `--audit-capture` 启动参数时运行）
    #if DEBUG
    private func runDebugAuditCaptureIfRequested() {
        let args = ProcessInfo.processInfo.arguments
        guard args.contains("--audit-capture"), !hasStartedAudit else { return }
        hasStartedAudit = true

        Task { @MainActor in
            let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
                ?? URL(fileURLWithPath: NSTemporaryDirectory())
            let auditDir = docs.appendingPathComponent("GRFilmAudit", isDirectory: true)
            try? FileManager.default.removeItem(at: auditDir)
            try? FileManager.default.createDirectory(at: auditDir, withIntermediateDirectories: true)

            // 等待实时流稳定与自动对焦/自动测光收敛
            try? await Task.sleep(for: .seconds(2.2))

            var report: [String: Any] = [
                "timestamp": ISO8601DateFormatter().string(from: Date()),
                "supportsProRAW": self.telemetry.supportsProRAW,
                "supportsBayerRAW": self.telemetry.supportsBayerRAW,
                "activeColorSpace": self.telemetry.activeColorSpaceDescription,
                "activePhotoResolution": self.telemetry.activePhotoResolutionDescription,
                "viewfinderStabilization": self.telemetry.activeViewfinderStabilizationDescription,
                "receivedFirstFrame": self.hasReceivedFirstFrame
            ]

            // 1. 抓取当前实时取景帧，用于对比“所见 vs 所得”
            if let previewJPG = self.previewRenderer.captureLatestPreviewJPEG(quality: 0.92) {
                try? previewJPG.write(to: auditDir.appendingPathComponent("00_LIVE_PREVIEW_GR_Positive.jpg"))
                report["previewBytes"] = previewJPG.count
            }

            // 2. 实拍标准 Display P3 HEIF 并输出全部 7 款预设对比样张
            let heifResult = await self.performAuditShot(
                config: CapturePipelineConfig(formatMode: .heif, qualityMode: .balanced, viewfinderStabilization: .off),
                preset: BuiltinPresets.ricohPositive
            )
            if let bundle = heifResult.bundle, let rawInput = heifResult.sourceData {
                try? bundle.masterJPEGData.write(to: auditDir.appendingPathComponent("01_HEIF_MASTER.jpg"))
                try? bundle.bakedData.write(to: auditDir.appendingPathComponent("02_HEIF_SOOC_GR_Positive.\(bundle.bakedFileExtension)"))
                report["heifWidth"] = Int(bundle.pixelSize.width)
                report["heifHeight"] = Int(bundle.pixelSize.height)
                report["heifBakedBytes"] = bundle.bakedData.count
                report["heifBakedExt"] = bundle.bakedFileExtension
                report["heifOISStatus"] = heifResult.oisDesc

                // 将同一张真实传感器底片用其余 6 款内置预设冲洗，便于横向评估色彩科学
                let pipeline = self.renderPipeline
                let store = self.presetStore
                await Task.detached(priority: .userInitiated) {
                    for preset in BuiltinPresets.all where preset.id != BuiltinPresets.ricohPositiveID {
                        if let out = pipeline.developCapturedPhoto(
                            rawOrCompressedData: rawInput,
                            isRAW: false,
                            isProRAW: false,
                            preset: preset,
                            store: store
                        ) {
                            let safeName = preset.name
                                .replacingOccurrences(of: " ", with: "_")
                                .replacingOccurrences(of: ".", with: "")
                            try? out.bakedData.write(to: auditDir.appendingPathComponent("03_PRESET_\(safeName).\(out.bakedFileExtension)"))
                        }
                    }
                }.value
            } else {
                report["heifError"] = heifResult.oisDesc
            }

            // 3. 若设备支持 Bayer RAW 或 ProRAW，额外实拍一张 RAW 验证线性解码一致性
            if self.telemetry.supportsProRAW || self.telemetry.supportsBayerRAW {
                let rawMode: CaptureFormatMode = self.telemetry.supportsProRAW ? .proRAW : .bayerRAW
                try? await Task.sleep(for: .milliseconds(600))
                let rawResult = await self.performAuditShot(
                    config: CapturePipelineConfig(formatMode: rawMode, qualityMode: .balanced, viewfinderStabilization: .off),
                    preset: BuiltinPresets.ricohPositive
                )
                report["rawModeTested"] = rawMode.rawValue
                if let bundle = rawResult.bundle {
                    try? bundle.masterJPEGData.write(to: auditDir.appendingPathComponent("04_RAW_MASTER.jpg"))
                    try? bundle.bakedData.write(to: auditDir.appendingPathComponent("05_RAW_SOOC_GR_Positive.\(bundle.bakedFileExtension)"))
                    report["rawWidth"] = Int(bundle.pixelSize.width)
                    report["rawHeight"] = Int(bundle.pixelSize.height)
                    report["rawBakedBytes"] = bundle.bakedData.count
                    report["rawUsedFlag"] = rawResult.usedRAW
                    report["rawOISStatus"] = rawResult.oisDesc
                } else {
                    report["rawError"] = rawResult.oisDesc
                }
            }

            report["completed"] = true
            if let jsonData = try? JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys]) {
                try? jsonData.write(to: auditDir.appendingPathComponent("audit_report.json"), options: .atomic)
            }
            self.presentSaveBanner(L10n.tr("session.audit_done"), isError: false)
        }
    }

    private func performAuditShot(
        config: CapturePipelineConfig,
        preset: FilmPreset
    ) async -> (bundle: DevelopedPhotoBundle?, sourceData: Data?, usedRAW: Bool, oisDesc: String) {
        await withCheckedContinuation { continuation in
            triggerPhotoCaptureInternal(
                config: config,
                flash: .off,
                lockedPreset: preset
            ) { bundle, sourceData, usedRAW, oisDesc in
                continuation.resume(returning: (bundle, sourceData, usedRAW, oisDesc))
            }
        }
    }
    #endif
}
#endif
