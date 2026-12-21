//
//  MultitaskDockView.swift
//  LiveContainer
//
//  Created by boa-z on 2025/6/28.
//

import Foundation
import SwiftUI
import UIKit
import Combine
import AVFoundation

// MARK: - App Info Provider
class AppInfoProvider {
    
    static let shared = AppInfoProvider()
    
    private var infoCacheByUUID = [String: LCAppInfo]()
    private var infoCacheByName = [String: LCAppInfo]()
    private let cacheQueue = DispatchQueue(label: "com.livecontainer.appinfoprovider.cachequeue", attributes: .concurrent)
    
    private init() {}
    
    public func findAppInfo(appName: String, dataUUID: String) -> LCAppInfo? {
        if let appInfo = findAppInfoFromSharedModel(appName: appName, dataUUID: dataUUID) {
            return appInfo
        }
        if let appInfo = findAppInfo(byUUID: dataUUID) {
            return appInfo
        }
        return findAppInfo(byName: appName)
    }
    
    public func findAppInfo(byUUID dataUUID: String) -> LCAppInfo? {
        if let cachedInfo = cacheQueue.sync(execute: { infoCacheByUUID[dataUUID] }) {
            return cachedInfo
        }
        
        guard let appGroupPath = LCSharedUtils.appGroupPath()?.path else { return nil }
        
        let searchPaths = [
            "\(appGroupPath)/LiveContainer/Data/Application/\(dataUUID)/LCAppInfo.plist",
            "\(appGroupPath)/Containers/\(dataUUID)/LCAppInfo.plist",
            "\(FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first?.path ?? "")/Data/Application/\(dataUUID)/LCAppInfo.plist"
        ]
        
        for path in searchPaths {
            if FileManager.default.fileExists(atPath: path),
               let appInfoDict = NSDictionary(contentsOfFile: path),
               let bundlePath = appInfoDict["bundlePath"] as? String,
               let appInfo = LCAppInfo(bundlePath: bundlePath) {
                
                cacheQueue.async(flags: .barrier) { self.infoCacheByUUID[dataUUID] = appInfo }
                return appInfo
            }
        }
        return nil
    }

    public func findAppInfo(byName appName: String) -> LCAppInfo? {
        if let cachedInfo = cacheQueue.sync(execute: { infoCacheByName[appName] }) {
            return cachedInfo
        }

        var searchPaths: [String] = []
        if let appGroupPath = LCSharedUtils.appGroupPath()?.path {
            searchPaths.append("\(appGroupPath)/LiveContainer/Applications")
        }
        if let docPath = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first?.path {
            searchPaths.append("\(docPath)/Applications")
        }

        for appsPath in searchPaths {
            guard let appDirs = try? FileManager.default.contentsOfDirectory(atPath: appsPath) else { continue }
            
            for appDir in appDirs where appDir.hasSuffix(".app") {
                if let appInfo = LCAppInfo(bundlePath: "\(appsPath)/\(appDir)"), appInfo.displayName() == appName {
                    cacheQueue.async(flags: .barrier) { self.infoCacheByName[appName] = appInfo }
                    return appInfo
                }
            }
        }
        return nil
    }

    private func findAppInfoFromSharedModel(appName: String, dataUUID: String) -> LCAppInfo? {
        let allApps = DataManager.shared.model.apps + DataManager.shared.model.hiddenApps
        
        for appModel in allApps {
            if appModel.appInfo.containers.contains(where: { $0.folderName == dataUUID }) {
                return appModel.appInfo
            }
        }
        
        for appModel in allApps {
            if appModel.appInfo.displayName() == appName {
                return appModel.appInfo
            }
        }
        return nil
    }
    
    public func clearCache() {
        cacheQueue.async(flags: .barrier) {
            self.infoCacheByUUID.removeAll()
            self.infoCacheByName.removeAll()
        }
    }
}

// MARK: - App Model for Dock
@objc class DockAppModel: NSObject, ObservableObject, Identifiable {
    let id = UUID()
    @objc let appName: String
    @objc let appUUID: String
    let appInfo: LCAppInfo?
    let view: UIView?
    
    @objc init(appName: String, appUUID: String, appInfo: LCAppInfo? = nil, view: UIView?) {
        self.appName = appName
        self.appUUID = appUUID
        self.appInfo = appInfo
        self.view = view
        super.init()
    }
}

// MARK: - Dedicated Pass-through Overlay Window (system-standard floating UI, always rotates & stays on top)
@available(iOS 16.0, *)
final class DockOverlayWindow: UIWindow {
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        guard let hit = super.hitTest(point, with: event) else { return nil }
        // 仅命中透明底板（窗口自身或 rootViewController.view）时放行穿透；
        // 命中侧边栏/胶囊，或系统挂载到窗口上的 .contextMenu / 弹窗容器时全部正常响应点击。
        if hit === self || hit === rootViewController?.view {
            return nil
        }
        return hit
    }
}

@available(iOS 16.0, *)
final class DockOverlayRootViewController: UIViewController {
    var onLayoutChange: (() -> Void)?
    private var lastBounds: CGRect = .zero
    private var lastSafeArea: UIEdgeInsets = .zero

    override var supportedInterfaceOrientations: UIInterfaceOrientationMask { .all }
    override var prefersStatusBarHidden: Bool { false }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear
        view.isOpaque = false
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        notifyIfGeometryChanged()
    }

    override func viewSafeAreaInsetsDidChange() {
        super.viewSafeAreaInsetsDidChange()
        notifyIfGeometryChanged()
    }

    override func viewWillTransition(to size: CGSize, with coordinator: UIViewControllerTransitionCoordinator) {
        super.viewWillTransition(to: size, with: coordinator)
        coordinator.animate(alongsideTransition: { _ in
            self.onLayoutChange?()
        }, completion: { _ in
            self.onLayoutChange?()
        })
    }

    private func notifyIfGeometryChanged() {
        if view.bounds != lastBounds || view.safeAreaInsets != lastSafeArea {
            lastBounds = view.bounds
            lastSafeArea = view.safeAreaInsets
            onLayoutChange?()
        }
    }
}

// MARK: - MultitaskDockView Manager
@available(iOS 16.0, *)
@objc public class MultitaskDockManager: NSObject, ObservableObject {
    @objc public static let shared = MultitaskDockManager()
    
    @objc public static var isFullscreenSwitcherEnabled: Bool {
        let defaults = LCUtils.appGroupUserDefault
        if defaults.object(forKey: "LCFullscreenSwitcherMode") == nil {
            return true
        }
        return defaults.bool(forKey: "LCFullscreenSwitcherMode")
    }
    
    @Published var apps: [DockAppModel] = []
    @Published var isVisible: Bool = false
    @Published @objc var isCollapsed: Bool = false
    @Published var isDockHidden: Bool = false
    @Published var settingsChanged: Bool = false
    @Published var isFullscreenSwitcherMode: Bool = MultitaskDockManager.isFullscreenSwitcherEnabled
    @Published var activeAppUUID: String? = nil
    @Published var recentAppUUIDs: [String] = []
    @Published var isOnRightEdge: Bool = true
    private var activeEdgeGestures: [UIScreenEdgePanGestureRecognizer] = []
    private var dockOverlayWindow: DockOverlayWindow?
    private var dockOverlayRootVC: DockOverlayRootViewController?
    private var pendingPanelPiPFallbackWorkItem: DispatchWorkItem?
    private var lastHandledPiPTimestamp: Double = 0
    private var bgSilentPlayer: AVAudioPlayer?

    @objc public var windowHostingView = VirtualWindowsHostView()
    internal var hostingController: UIHostingController<AnyView>?

    public struct Constants {
        // MARK: - Layout & Sizing
        static let defaultDockWidth: CGFloat = 90.0
        static let minAdaptiveDockWidth: CGFloat = 50.0
        static let minAdaptiveIconSize: CGFloat = 10.0
        static let maxIconSize: CGFloat = 100.0
        static let minCollapsedHeight: CGFloat = 60.0
        static let minCollapsedButtonSize: CGFloat = 44.0
        static let maxCollapsedButtonSize: CGFloat = 80.0
        static let initialDockShowHeight: CGFloat = 120.0

        // MARK: - Margins & Padding
        static let adaptiveWidthVerticalMargin: CGFloat = 20.0
        static let dockVerticalMargin: CGFloat = 30.0
        static let dockContentSpacing: CGFloat = 8.0
        static let dockVerticalPadding: CGFloat = 30.0
        // Extra padding is derived from dockVerticalPadding to match the SwiftUI layout exactly
        
        // MARK: - Ratios & Factors
        static let iconToWidthRatio: CGFloat = 0.75
        static let collapsedButtonToWidthRatio: CGFloat = 0.7
        static let maxHeightRatioOfAvailableArea: CGFloat = 0.85
        
        // MARK: - Animation & Interaction
        static var dockHiddenOffset: CGFloat {
            get {
                let ans = LCUtils.appGroupUserDefault.double(forKey: "LCDockWidth")
                if ans != 0 {
                    return ans * 2 / 3
                } else {
                    return 50
                }
            }
        }
        static var hideGestureThreshold: CGFloat {
            get {
                let ans = LCUtils.appGroupUserDefault.double(forKey: "LCDockWidth")
                if ans != 0 {
                    return ans / 5
                } else {
                    return 16
                }
            }
        }
        static let edgeSwipeThreshold: CGFloat = 30.0
        
        static let standardAnimationDuration: TimeInterval = 0.3
        static let longAnimationDuration: TimeInterval = 0.4
        static let shortAnimationDuration1: TimeInterval = 0.15
        static let shortAnimationDuration2: TimeInterval = 0.1
        
        static let standardSpringDamping: CGFloat = 0.8
        static let showHideSpringDamping: CGFloat = 0.7
        static let standardSpringVelocity: CGFloat = 0.3
        static let showHideSpringVelocity: CGFloat = 0.5
        
        static let initialScale: CGFloat = 0.8
        static let bringToFrontScale: CGFloat = 1.02
    }
    
    // Original dock width from user settings (without auto-adjustment)
    private var originalDockWidth: CGFloat {
        let storedValue = LCUtils.appGroupUserDefault.double(forKey: "LCDockWidth")
        return storedValue > 0 ? CGFloat(storedValue) : Constants.defaultDockWidth
    }
    
    // Calculate adaptive dock width (auto-adjust when exceeding safe area)
    public var dockWidth: CGFloat {
        guard !apps.isEmpty else { return originalDockWidth }
        
        let totalVerticalMargin = Constants.adaptiveWidthVerticalMargin * 2
        let availableHeight = self.safeAreaHeight - totalVerticalMargin
        
        let maxSafeHeight = availableHeight * Constants.maxHeightRatioOfAvailableArea
        
        let userWidth = originalDockWidth
        let iconSize = calculateIconSize(for: userWidth)
        let requiredHeight = expandedDockHeight(for: userWidth, iconSize: iconSize)
        
        if requiredHeight > maxSafeHeight && !apps.isEmpty {
            let buttonSize = calculateButtonSize(for: userWidth)
            let baseHeight = expandedDockBaseHeight(for: userWidth, buttonSize: buttonSize)
            let availableForIcons = maxSafeHeight - baseHeight
            let maxAllowedIconSize = availableForIcons / CGFloat(apps.count)
            
            let targetIconSize = max(Constants.minAdaptiveIconSize, maxAllowedIconSize)
            
            let targetWidth = targetIconSize / Constants.iconToWidthRatio
            
            return max(Constants.minAdaptiveDockWidth, targetWidth)
        }
        
        return userWidth
    }
    
    // Calculate icon size based on dock width
    private func calculateIconSize(for width: CGFloat) -> CGFloat {
        let iconSize = width * Constants.iconToWidthRatio
        return max(Constants.minAdaptiveIconSize, min(Constants.maxIconSize, iconSize))
    }

    private func calculateButtonSize(for width: CGFloat) -> CGFloat {
        let targetSize = width * Constants.collapsedButtonToWidthRatio
        return max(Constants.minCollapsedButtonSize, min(Constants.maxCollapsedButtonSize, targetSize))
    }

    private func expandedDockBaseHeight(for width: CGFloat, buttonSize: CGFloat) -> CGFloat {
        let spacingCount = max(self.apps.count + 1, 0)
        let totalSpacingHeight = CGFloat(spacingCount) * Constants.dockContentSpacing
        return Constants.dockVerticalPadding + buttonSize * 2 + totalSpacingHeight
    }

    private func expandedDockHeight(for width: CGFloat, iconSize: CGFloat) -> CGFloat {
        let buttonSize = calculateButtonSize(for: width)
        let baseHeight = expandedDockBaseHeight(for: width, buttonSize: buttonSize)
        let iconHeight = CGFloat(self.apps.count) * iconSize
        return baseHeight + iconHeight
    }

    private func collapsedDockHeight(for width: CGFloat) -> CGFloat {
        let buttonSize = calculateButtonSize(for: width)
        return Constants.dockVerticalPadding + buttonSize
    }
    

    // Calculate adaptive icon size
    public var adaptiveIconSize: CGFloat {
        return calculateIconSize(for: dockWidth)
    }

    public var keyWindow: UIWindow? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let activeScene = scenes.first(where: { $0.activationState == .foregroundActive }) ?? scenes.first
        let hostWindows = activeScene?.windows.filter { !($0 is DockOverlayWindow) } ?? []
        return hostWindows.first(where: { $0.isKeyWindow }) ?? hostWindows.first
    }

    public var safeAreaInsets: UIEdgeInsets {
        if let rootView = dockOverlayRootVC?.view, rootView.window != nil {
            return rootView.safeAreaInsets
        }
        if #available(iOS 11.0, *) {
            return keyWindow?.safeAreaInsets ?? .zero
        }
        return .zero
    }

    private var currentScreenBounds: CGRect {
        if let rootView = dockOverlayRootVC?.view, rootView.bounds.width > 1, rootView.bounds.height > 1 {
            return rootView.bounds
        }
        return keyWindow?.bounds ?? UIScreen.main.bounds
    }

    private var safeAreaHeight: CGFloat {
        currentScreenBounds.height - safeAreaInsets.top - safeAreaInsets.bottom
    }
    
    override init() {
        super.init()
        if Self.isFullscreenSwitcherEnabled {
            self.isCollapsed = true
            self.isDockHidden = false
        }
        keyWindow!.rootViewController!.view.subviews.first!.addSubview(self.windowHostingView)
        setupDockView()
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(userDefaultsDidChange),
            name: UserDefaults.didChangeNotification,
            object: LCUtils.appGroupUserDefault
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(deviceOrientationDidChange),
            name: UIDevice.orientationDidChangeNotification,
            object: nil
        )
        registerHostBridgeObservers()
    }
    
    deinit {
        CFNotificationCenterRemoveEveryObserver(CFNotificationCenterGetDarwinNotifyCenter(), Unmanaged.passUnretained(self).toOpaque())
        NotificationCenter.default.removeObserver(self)
        NotificationCenter.default.removeObserver(self, name: UIDevice.orientationDidChangeNotification, object: nil)
    }

    private func registerHostBridgeObservers() {
        let center = CFNotificationCenterGetDarwinNotifyCenter()
        let observer = Unmanaged.passUnretained(self).toOpaque()
        CFNotificationCenterAddObserver(
            center,
            observer,
            { _, _, _, _, _ in
                DispatchQueue.main.async {
                    MultitaskDockManager.shared.handleGuestOrientationRequest()
                }
            },
            "com.livecontainer.host.requestOrientation" as CFString,
            nil,
            .deliverImmediately
        )
        CFNotificationCenterAddObserver(
            center,
            observer,
            { _, _, _, _, _ in
                DispatchQueue.main.async {
                    MultitaskDockManager.shared.handleGuestNativePiPRequest()
                }
            },
            "com.livecontainer.host.startNativePiP" as CFString,
            nil,
            .deliverImmediately
        )
        CFNotificationCenterAddObserver(
            center,
            observer,
            { _, _, _, _, _ in
                DispatchQueue.main.async {
                    MultitaskDockManager.shared.handleGuestIdleTimerRequest()
                }
            },
            "com.livecontainer.host.setIdleTimerDisabled" as CFString,
            nil,
            .deliverImmediately
        )
        NotificationCenter.default.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            guard let self else { return }
            if let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
               AVAudioSession.InterruptionType(rawValue: raw) == .ended {
                self.syncBackgroundKeepAlive()
            }
        }
    }

    private func handleGuestIdleTimerRequest() {
        let defaults = LCUtils.appGroupUserDefault
        let disabled = defaults.bool(forKey: "LCHostRequestedIdleTimerDisabled")
        UIApplication.shared.isIdleTimerDisabled = disabled
    }

    private static func makeSilentWAVData(durationSeconds: Int = 1, sampleRate: Int = 8000) -> Data {
        let numChannels: UInt16 = 1
        let bitsPerSample: UInt16 = 16
        let blockAlign: UInt16 = numChannels * (bitsPerSample / 8)
        let byteRate = UInt32(sampleRate) * UInt32(blockAlign)
        let dataSize = UInt32(max(1, durationSeconds)) * byteRate
        func appendLE<T: FixedWidthInteger>(_ d: inout Data, _ v: T) {
            var le = v.littleEndian
            withUnsafeBytes(of: &le) { d.append(contentsOf: $0) }
        }
        var d = Data(capacity: 44 + Int(dataSize))
        d.append(contentsOf: "RIFF".utf8)
        appendLE(&d, UInt32(36) + dataSize)
        d.append(contentsOf: "WAVE".utf8)
        d.append(contentsOf: "fmt ".utf8)
        appendLE(&d, UInt32(16))
        appendLE(&d, UInt16(1))
        appendLE(&d, numChannels)
        appendLE(&d, UInt32(sampleRate))
        appendLE(&d, byteRate)
        appendLE(&d, blockAlign)
        appendLE(&d, bitsPerSample)
        d.append(contentsOf: "data".utf8)
        appendLE(&d, dataSize)
        d.append(Data(count: Int(dataSize)))
        return d
    }

    @objc public func syncBackgroundKeepAlive() {
        let enabled = LCUtils.appGroupUserDefault.bool(forKey: "LCBackgroundKeepAlive")
        let shouldRun = enabled && !apps.isEmpty
        if shouldRun {
            if let player = bgSilentPlayer, player.isPlaying { return }
            do {
                let session = AVAudioSession.sharedInstance()
                try session.setCategory(.playback, mode: .default, options: [.mixWithOthers])
                try session.setActive(true)
                let player = try AVAudioPlayer(data: Self.makeSilentWAVData())
                player.numberOfLoops = -1
                player.volume = 0.0
                player.prepareToPlay()
                if player.play() {
                    bgSilentPlayer = player
                }
            } catch {
                NSLog("[LiveContainer] Background keep-alive audio error: %@", error.localizedDescription)
            }
        } else {
            bgSilentPlayer?.stop()
            bgSilentPlayer = nil
        }
    }

    private func applyHostOrientationMask(_ target: UIInterfaceOrientationMask) {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        guard let scene = scenes.first(where: { $0.activationState == .foregroundActive }) ?? scenes.first else { return }
        scene.requestGeometryUpdate(.iOS(interfaceOrientations: target)) { error in
            NSLog("[LiveContainer] Host rotate error: %@", error.localizedDescription)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
            if self?.isVisible == true { self?.updateDockFrame(animated: false) }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { [weak self] in
            if self?.isVisible == true { self?.updateDockFrame(animated: false) }
        }
    }

    private func handleGuestOrientationRequest() {
        let defaults = LCUtils.appGroupUserDefault
        let rawMask = defaults.integer(forKey: "LCHostRequestedOrientationMask")
        guard rawMask != 0 else { return }
        let requested = UIInterfaceOrientationMask(rawValue: UInt(rawMask))
        let target: UIInterfaceOrientationMask
        if requested == .portrait {
            target = .portrait
        } else if requested == .landscapeLeft {
            target = .landscapeLeft
        } else if requested == .landscapeRight {
            target = .landscapeRight
        } else if requested.contains(.landscapeRight) && !requested.contains(.portrait) {
            target = .landscapeRight
        } else if requested.contains(.landscapeLeft) && !requested.contains(.portrait) {
            target = .landscapeLeft
        } else {
            target = requested
        }
        applyHostOrientationMask(target)
    }

    private func handleGuestNativePiPRequest() {
        pendingPanelPiPFallbackWorkItem?.cancel()
        pendingPanelPiPFallbackWorkItem = nil

        let defaults = LCUtils.appGroupUserDefault
        guard let payload = defaults.dictionary(forKey: "LCHostMediaRelayPayload") else { return }
        let ts = payload["ts"] as? Double ?? 0
        if ts > 0 && ts == lastHandledPiPTimestamp {
            return
        }
        lastHandledPiPTimestamp = ts

        if let unavailable = payload["unavailable"] as? Bool, unavailable {
            fallbackToActiveAppVideoPiP()
            return
        }

        guard let urlStr = payload["url"] as? String, !urlStr.isEmpty else {
            fallbackToActiveAppVideoPiP()
            return
        }
        let headers = payload["headers"] as? [String: String]
        let startTime = payload["time"] as? Double ?? 0
        let rate = (payload["rate"] as? NSNumber)?.floatValue ?? 1.0
        PiPManager.shared.startNativeMediaPiP(withURL: urlStr, headers: headers, startTime: startTime, rate: rate)
        collapseSwitcher()
    }

    private func fallbackToActiveAppVideoPiP() {
        let targetApp = apps.first(where: { $0.appUUID == activeAppUUID }) ?? apps.first
        guard let app = targetApp,
              let vc = app.view?._viewDelegate() as? DecoratedAppSceneViewController else { return }
        vc.toggleVideoPiP()
        collapseSwitcher()
    }

    public func toggleHostOrientation() {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        guard let scene = scenes.first(where: { $0.activationState == .foregroundActive }) ?? scenes.first else { return }
        let target: UIInterfaceOrientationMask = scene.interfaceOrientation.isLandscape ? .portrait : .landscapeRight
        applyHostOrientationMask(target)
    }

    public func toggleActiveAppVideoPiP() {
        if PiPManager.shared.isNativeMediaPiPActive() {
            PiPManager.shared.stopNativeMediaPiP()
            collapseSwitcher()
            return
        }
        // 优先请子进程通过 Host Bridge 交出当前 AVPlayer 流，以弹出带暂停/快进控键的原生 PiP；
        // 若当前并非 AVPlayer 视频页面，0.45 秒后自动优雅降级为 16:9 画面裁切小窗
        pendingPanelPiPFallbackWorkItem?.cancel()
        let fallback = DispatchWorkItem { [weak self] in
            self?.fallbackToActiveAppVideoPiP()
        }
        pendingPanelPiPFallbackWorkItem = fallback
        CFNotificationCenterPostNotification(
            CFNotificationCenterGetDarwinNotifyCenter(),
            CFNotificationName("com.livecontainer.guest.requestMediaRelay" as CFString),
            nil,
            nil,
            true
        )
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.45, execute: fallback)
        collapseSwitcher()
    }

    @objc private func deviceOrientationDidChange() {
        DispatchQueue.main.async {
            if self.isVisible {
                self.updateDockFrame()
            }
        }
    }
    
    @objc private func userDefaultsDidChange() {
        DispatchQueue.main.async {
            let newMode = Self.isFullscreenSwitcherEnabled
            let modeChanged = newMode != self.isFullscreenSwitcherMode
            self.isFullscreenSwitcherMode = newMode
            if modeChanged {
                if newMode {
                    self.isCollapsed = true
                    self.isDockHidden = false
                }
                self.notifyDockCollapseChanged()
                self.setupEdgeGestureRecognizers()
            }
            self.settingsChanged.toggle()
            if self.isVisible {
                self.updateDockFrame()
            }
        }
    }
    
    private func setupDockView() {
        let createView = {
            let dockView = AnyView(MultitaskDockSwiftView()
                .environmentObject(self))
            
            let hc = UIHostingController(rootView: dockView)
            if #available(iOS 16.4, *) {
                hc.safeAreaRegions = []
            }
            hc.view.autoresizingMask = []
            hc.view.backgroundColor = .clear
            hc.view.clipsToBounds = false
            self.hostingController = hc
        }
        if Thread.isMainThread {
            createView()
        } else {
            DispatchQueue.main.async(execute: createView)
        }
    }

    private func ensureOverlayRootVC(in window: UIWindow) -> DockOverlayRootViewController? {
        guard let windowScene = window.windowScene else { return nil }
        if let existingWindow = dockOverlayWindow,
           existingWindow.windowScene === windowScene,
           let rootVC = dockOverlayRootVC {
            existingWindow.isHidden = false
            return rootVC
        }
        dockOverlayWindow?.isHidden = true
        dockOverlayWindow = nil
        dockOverlayRootVC = nil

        let overlayWindow = DockOverlayWindow(windowScene: windowScene)
        overlayWindow.windowLevel = UIWindow.Level.statusBar + 10
        overlayWindow.backgroundColor = .clear
        overlayWindow.isOpaque = false

        let rootVC = DockOverlayRootViewController()
        rootVC.onLayoutChange = { [weak self] in
            DispatchQueue.main.async {
                guard let self, self.isVisible else { return }
                self.updateDockFrame(animated: false)
            }
        }
        overlayWindow.rootViewController = rootVC
        overlayWindow.isHidden = false

        dockOverlayWindow = overlayWindow
        dockOverlayRootVC = rootVC
        return rootVC
    }

    public func switcherPanelSize(for isCollapsedState: Bool) -> CGSize {
        if isCollapsedState {
            return CGSize(width: 26.0, height: 72.0)
        }
        let iconCount = max(apps.count, 1)
        let iconsHeight = CGFloat(iconCount) * 44.0 + CGFloat(max(0, iconCount - 1)) * 8.0
        // top(10) + collapse(30) + 8 + rotate(30) + 8 + pip(30) + 8 + home(44) + 8 + divider(1) + 8 + icons + bottom(10)
        let idealHeight = 195.0 + iconsHeight
        let maxHeight = max(210.0, safeAreaHeight * 0.85)
        return CGSize(width: 64.0, height: min(idealHeight, maxHeight))
    }

    public func switcherTargetX(isOnRightEdge: Bool, width: CGFloat, screenWidth: CGFloat, isCollapsedState: Bool) -> CGFloat {
        let safeInsets = self.safeAreaInsets
        let edgeInset: CGFloat = isCollapsedState ? 0.0 : 8.0
        var ans: CGFloat
        if isOnRightEdge {
            ans = screenWidth - width - edgeInset
            if self.hostingController?.view.window?.windowScene?.interfaceOrientation == .landscapeLeft {
                ans -= safeInsets.right
            }
        } else {
            ans = edgeInset
            if self.hostingController?.view.window?.windowScene?.interfaceOrientation == .landscapeRight {
                ans += safeInsets.left
            }
        }
        return max(0.0, min(max(0.0, screenWidth - width), ans))
    }

    public func clampedSwitcherTargetY(desiredOriginY: CGFloat?, panelHeight: CGFloat, screenHeight: CGFloat) -> CGFloat {
        let safeAreaMinY = self.safeAreaInsets.top + Constants.dockVerticalMargin
        let safeAreaMaxY = max(safeAreaMinY, screenHeight - self.safeAreaInsets.bottom - panelHeight - Constants.dockVerticalMargin)
        if let desiredOriginY {
            return max(safeAreaMinY, min(safeAreaMaxY, desiredOriginY))
        }
        return safeAreaMinY + (safeAreaMaxY - safeAreaMinY) * 0.55
    }

    internal func bringDockHostingViewToFront() {
        guard let keyWindow = self.keyWindow,
              let hc = self.hostingController,
              let hcView = hc.view,
              let rootVC = ensureOverlayRootVC(in: keyWindow) else { return }
        if hc.parent !== rootVC {
            hc.willMove(toParent: nil)
            hcView.removeFromSuperview()
            hc.removeFromParent()
            rootVC.addChild(hc)
            rootVC.view.addSubview(hcView)
            hc.didMove(toParent: rootVC)
        } else if hcView.superview !== rootVC.view {
            rootVC.view.addSubview(hcView)
        }
        rootVC.view.bringSubviewToFront(hcView)
        dockOverlayWindow?.isHidden = false
    }

    private func updateDockFrame(animated: Bool = true) {
        guard let hostingController = hostingController else { return }

        let screenBounds = currentScreenBounds
        let currentFrame = hostingController.view.frame
        let newFrame: CGRect
        
        if Self.isFullscreenSwitcherEnabled && isDockEnabled() {
            let panelSize = switcherPanelSize(for: isCollapsed)
            let targetX = switcherTargetX(isOnRightEdge: isOnRightEdge, width: panelSize.width, screenWidth: screenBounds.width, isCollapsedState: isCollapsed)
            let desiredY: CGFloat? = currentFrame.height > 0 ? (currentFrame.midY - panelSize.height / 2) : nil
            let targetY = clampedSwitcherTargetY(desiredOriginY: desiredY, panelHeight: panelSize.height, screenHeight: screenBounds.height)
            newFrame = CGRect(x: targetX, y: targetY, width: panelSize.width, height: panelSize.height)
        } else {
            let currentDockWidth = self.dockWidth
            let dockHeight = calculateTargetDockHeight(forWidth: currentDockWidth)
            let isOnRightSide = (currentFrame.midX > screenBounds.width / 2) || (currentFrame.isEmpty)
            let targetX = calculateTargetX(isDockHidden: self.isDockHidden,
                                           isOnRightSide: isOnRightSide,
                                           dockWidth: currentDockWidth,
                                           screenWidth: screenBounds.width)
            let targetY = calculateTargetY(for: currentFrame,
                                           dockHeight: dockHeight,
                                           screenHeight: screenBounds.height)
            newFrame = CGRect(x: targetX, y: targetY, width: currentDockWidth, height: dockHeight)
        }
        
        applyNewFrame(newFrame, for: hostingController, animated: animated)
        bringDockHostingViewToFront()
    }

    // MARK: - Frame Calculation Helpers

    private func calculateTargetDockHeight(forWidth width: CGFloat) -> CGFloat {
        if isCollapsed {
            let collapsedHeight = collapsedDockHeight(for: width)
            return max(Constants.minCollapsedHeight, collapsedHeight)
        } else {
            let currentIconSize = calculateIconSize(for: width)
            return expandedDockHeight(for: width, iconSize: currentIconSize)
        }
    }

    func calculateTargetX(isDockHidden: Bool, isOnRightSide: Bool, dockWidth: CGFloat, screenWidth: CGFloat) -> CGFloat {

        let safeInsets = self.safeAreaInsets
        var ans : CGFloat
        if isOnRightSide {
            ans = screenWidth - dockWidth
            if self.hostingController?.view.window?.windowScene?.interfaceOrientation == UIInterfaceOrientation.landscapeLeft {
                ans -= safeInsets.right
            }
            
            if isDockHidden {
                ans += Constants.dockHiddenOffset
            }
        } else {
            ans = 0
            if self.hostingController?.view.window?.windowScene?.interfaceOrientation == UIInterfaceOrientation.landscapeRight {
                ans += safeInsets.left
            }
            if isDockHidden {
                ans -= Constants.dockHiddenOffset
            }
        }
        
        return ans;

    }

    private func calculateTargetY(for currentFrame: CGRect, dockHeight: CGFloat, screenHeight: CGFloat) -> CGFloat {
        let safeAreaMinY = self.safeAreaInsets.top + Constants.dockVerticalMargin
        let safeAreaMaxY = screenHeight - self.safeAreaInsets.bottom - dockHeight - Constants.dockVerticalMargin
        
        if currentFrame.height > 0 {
            let desiredY = currentFrame.midY - dockHeight / 2
            return max(safeAreaMinY, min(safeAreaMaxY, desiredY))
        } else {
            let safeAreaCenterY = safeAreaMinY + (safeAreaMaxY - safeAreaMinY) / 2
            return max(safeAreaMinY, min(safeAreaMaxY, safeAreaCenterY - dockHeight / 2))
        }
    }

    private func applyNewFrame(_ newFrame: CGRect, for hostingController: UIHostingController<AnyView>, animated: Bool) {
        if animated {
            UIView.animate(
                withDuration: Constants.standardAnimationDuration,
                delay: 0,
                usingSpringWithDamping: Constants.standardSpringDamping,
                initialSpringVelocity: Constants.standardSpringVelocity,
                options: .curveEaseOut
            ) {
                hostingController.view.frame = newFrame
            }
        } else {
            hostingController.view.frame = newFrame
        }
    }
    
    @objc public func addRunningApp(_ appName: String, appUUID: String, view: UIView?) {
        let appInfo = AppInfoProvider.shared.findAppInfo(appName: appName, dataUUID: appUUID)
        addRunningAppWithInfo(appInfo, appUUID: appUUID, view: view)
    }
    
    @objc public func removeRunningApp(_ appUUID: String) {
        guard isDockEnabled() else { return }
        
        DispatchQueue.main.async {
            self.apps.removeAll { $0.appUUID == appUUID }
            self.recentAppUUIDs.removeAll { $0 == appUUID }
            if self.activeAppUUID == appUUID {
                self.activeAppUUID = nil
            }
            
            if self.apps.isEmpty {
                self.hideDock()
            } else if self.isVisible {
                self.updateDockFrame()
            }
            self.syncBackgroundKeepAlive()
        }
    }
    
    @objc public func showDock() {
        guard isDockEnabled() else { return }
        guard !isVisible, let hostingController = hostingController else { return }
        
        guard let keyWindow = self.keyWindow else { return }
        
        DispatchQueue.main.async {
            self.isVisible = true
            
            let screenBounds = keyWindow.bounds
            let fullscreenMode = Self.isFullscreenSwitcherEnabled
            
            // Attach into the dedicated pass-through overlay window's rootViewController
            if let rootVC = self.ensureOverlayRootVC(in: keyWindow) {
                let bounds = rootVC.view.bounds.width > 1 ? rootVC.view.bounds : screenBounds
                if hostingController.parent !== rootVC {
                    hostingController.willMove(toParent: nil)
                    hostingController.view.removeFromSuperview()
                    hostingController.removeFromParent()
                    rootVC.addChild(hostingController)
                    rootVC.view.addSubview(hostingController.view)
                    hostingController.didMove(toParent: rootVC)
                    if fullscreenMode {
                        let size = self.switcherPanelSize(for: self.isCollapsed)
                        let initX = self.switcherTargetX(isOnRightEdge: self.isOnRightEdge, width: size.width, screenWidth: bounds.width, isCollapsedState: self.isCollapsed)
                        let initY = self.clampedSwitcherTargetY(desiredOriginY: nil, panelHeight: size.height, screenHeight: bounds.height)
                        hostingController.view.frame = CGRect(x: initX, y: initY, width: size.width, height: size.height)
                    } else {
                        let currentDockWidth = self.dockWidth
                        let initialHeight = Constants.initialDockShowHeight
                        hostingController.view.frame = CGRect(
                            x: bounds.width - currentDockWidth,
                            y: (bounds.height - initialHeight) / 2,
                            width: currentDockWidth,
                            height: initialHeight
                        )
                    }
                }
            }
            
            self.updateDockFrame(animated: false)
            
            self.setupEdgeGestureRecognizers()
            
            hostingController.view.alpha = 0
            let initialScale = fullscreenMode ? 0.95 : Constants.initialScale
            hostingController.view.transform = CGAffineTransform(scaleX: initialScale, y: initialScale)
            
            UIView.animate(
                withDuration: Constants.standardAnimationDuration,
                delay: 0,
                usingSpringWithDamping: Constants.showHideSpringDamping,
                initialSpringVelocity: Constants.showHideSpringVelocity,
                options: .curveEaseOut
            ) {
                hostingController.view.alpha = 1
                hostingController.view.transform = .identity
            }
            self.bringDockHostingViewToFront()
            self.syncBackgroundKeepAlive()
        }
    }
    
    @objc public func hideDock() {
        DispatchQueue.main.async {
            UIApplication.shared.isIdleTimerDisabled = false
            self.bgSilentPlayer?.stop()
            self.bgSilentPlayer = nil
        }
        guard isVisible, let hostingController = hostingController else { return }
        
        DispatchQueue.main.async {
            for gesture in self.activeEdgeGestures {
                gesture.view?.removeGestureRecognizer(gesture)
            }
            self.activeEdgeGestures.removeAll()
            self.activeAppUUID = nil
            
            UIView.animate(
                withDuration: Constants.standardAnimationDuration,
                delay: 0,
                usingSpringWithDamping: Constants.showHideSpringDamping,
                initialSpringVelocity: Constants.showHideSpringVelocity,
                options: .curveEaseOut
            ) {
                hostingController.view.alpha = 0
                let finalScale = Constants.initialScale
                hostingController.view.transform = CGAffineTransform(scaleX: finalScale, y: finalScale)
                // Move off-screen to hide, but keep in view hierarchy
                let screenBounds = self.keyWindow!.bounds
                let currentDockWidth = self.dockWidth
                let targetX = self.calculateTargetX(isDockHidden: true, isOnRightSide: hostingController.view.frame.midX > screenBounds.width / 2, dockWidth: currentDockWidth, screenWidth: screenBounds.width)
                let targetY = hostingController.view.frame.origin.y // Keep current Y
                hostingController.view.frame.origin = CGPoint(x: targetX, y: targetY)
            } completion: { _ in
                self.isVisible = false
                hostingController.view.transform = .identity
            }
        }
    }

    @objc public func animateFrame(to finalFrame: CGRect) {
        guard let hostingController = self.hostingController else { return }
        
        UIView.animate(
            withDuration: Constants.standardAnimationDuration,
            delay: 0,
            usingSpringWithDamping: Constants.standardSpringDamping,
            initialSpringVelocity: Constants.standardSpringVelocity,
            options: .curveEaseOut
        ) {
            hostingController.view.frame = finalFrame
        }
    }

    @objc public func updateFrameAfterAnimation(finalOffset: CGSize) {
        guard let hostingController = self.hostingController else { return }
        
        let newFrame = hostingController.view.frame.offsetBy(dx: finalOffset.width, dy: finalOffset.height)
        
        hostingController.view.frame = newFrame
    }

    func handleSwipeToHideOrShowGesture(for originalFrame: CGRect, translation: CGSize) -> Bool {
        let screenWidth = keyWindow!.bounds.width
        let isOnRightSide = originalFrame.origin.x > screenWidth / 2
        let isSwipingAway = (isOnRightSide && translation.width > 0) || (!isOnRightSide && translation.width < 0)
        
        if isSwipingAway {
            guard !self.isDockHidden else { return false }
            self.hideDockToSide()
            let impactFeedback = UIImpactFeedbackGenerator(style: .medium)
            impactFeedback.impactOccurred()
            return true
        } else {
            guard self.isDockHidden else { return false }
            self.showDockFromHidden()
            let impactFeedback = UIImpactFeedbackGenerator(style: .light)
            impactFeedback.impactOccurred()
            return true
        }
    }
    
    // Check if gesture is for cross-screen movement (left to right or vice versa)
    func isPositionChangeGesture(for originalFrame: CGRect, translation: CGSize) -> Bool {
        let horizontalDistance = abs(translation.width)
        let verticalDistance = abs(translation.height)
        
        guard !self.isDockHidden, horizontalDistance > verticalDistance else {
            return false
        }
        
        let screenWidth = keyWindow!.bounds.width
        let isOnRightSide = originalFrame.origin.x > screenWidth / 2
        
        guard !self.isDockHidden else { return false }
        
        let isMovingToOtherSide = (isOnRightSide && translation.width < 0) || (!isOnRightSide && translation.width > 0)
        guard isMovingToOtherSide else { return false }
        
        let draggedX = originalFrame.origin.x + translation.width
        let screenCenter = screenWidth / 2
        
        if isOnRightSide {
            return draggedX < screenCenter
        } else {
            return (draggedX + originalFrame.width) > screenCenter
        }
    }
    
    // Find and bring corresponding multitask view to front
    func bringMultitaskViewToFront(uuid: String, from center: CGPoint? = nil) -> Bool {
        guard let windowScene = UIApplication.shared.connectedScenes.first as? UIWindowScene else {
            return false
        }

        for window in windowScene.windows {
            if let targetView = findMultitaskView(in: window, withUUID: uuid) {
                passURLSchemeToView(targetView)
                animateViewAppearance(targetView, from: center, in: window)
                return true
            }
        }
        
        return false
    }

    private func passURLSchemeToView(_ view: UIView) {
        if let launchUrl = UserDefaults.standard.string(forKey: "launchAppUrlScheme") {
            UserDefaults.standard.removeObject(forKey: "launchAppUrlScheme")
            if let decoratedVC = view._viewDelegate() as? DecoratedAppSceneViewController {
                decoratedVC.appSceneVC.openURLScheme(launchUrl)
            }
        }
    }

    private func animateViewAppearance(_ view: UIView, from center: CGPoint?, in window: UIWindow) {
        if let matchedApp = apps.first(where: { $0.view === view }) {
            markAppAsActive(uuid: matchedApp.appUUID)
        }
        let isHidden = view.isHidden || view.alpha < 0.1
        let decoratedVC = view._viewDelegate() as? DecoratedAppSceneViewController
        let isMaximized = decoratedVC?.isMaximized ?? false
        let fullscreenMode = Self.isFullscreenSwitcherEnabled && isDockEnabled()
        
        // when a fullscreen multitask app is brought to front, optionally hide other windows
        if fullscreenMode || (UserDefaults.lcShared().bool(forKey: "LCMaxOneAppOnStage") && isMaximized) {
            MultitaskDockManager.shared.minimizeAllWindows(except: decoratedVC)
        }
        
        if fullscreenMode {
            if isHidden {
                view.layer.removeAllAnimations()
                view.transform = .identity
                let pipManager = PiPManager.shared!
                if let decoratedVC = view._viewDelegate(), pipManager.isPiP(withDecoratedVC: decoratedVC) {
                    pipManager.stopPiP()
                }
                view.alpha = 0
                view.isHidden = false
                self.bringViewToFront(view, in: window)
                UIView.animate(withDuration: 0.18, delay: 0, options: .curveEaseOut) {
                    view.alpha = 1.0
                }
            } else {
                self.bringViewToFront(view, in: window)
            }
            if !self.isCollapsed {
                self.collapseSwitcher()
            } else {
                self.bringDockHostingViewToFront()
            }
            return
        }
        
        if isHidden {
            view.layer.removeAllAnimations()
            view.isHidden = true
            view.transform = .identity
            let origFrame = view.frame
            let pipManager = PiPManager.shared!
            if let decoratedVC = view._viewDelegate(), pipManager.isPiP(withDecoratedVC: decoratedVC) {
                pipManager.stopPiP()
            } else {
                view.transform = CGAffineTransform(scaleX: 0.1, y: 0.1)
                view.isHidden = false
                let smaller = min(view.frame.size.width, view.frame.size.height)
                view.frame.size = CGSize(width: smaller, height: smaller)
                if let center { view.center = center }
            }
            
            self.bringViewToFront(view, in: window)
            UIView.animate(
                withDuration: Constants.standardAnimationDuration,
                delay: 0,
                usingSpringWithDamping: 1.0,
                initialSpringVelocity: 0,
                options: .curveEaseInOut,
                animations: {
                    view.alpha = 1.0
                    view.transform = .identity
                    view.frame = origFrame
                }
            )
        } else {
            bringViewToFront(view, in: window)
            
            UIView.animate(withDuration: Constants.shortAnimationDuration1, animations: {
                let scale = Constants.bringToFrontScale
                view.transform = CGAffineTransform(scaleX: scale, y: scale)
            }) { _ in
                UIView.animate(withDuration: Constants.shortAnimationDuration2) {
                    view.transform = .identity
                }
            }
        }
    }

    private func bringViewToFront(_ view: UIView, in window: UIWindow) {
        if let superview = view.superview {
            superview.bringSubviewToFront(view)
        }
        if let windowSuperview = window.superview {
            windowSuperview.bringSubviewToFront(window)
        }
    }
    
    // Recursively find multitask view
    private func findMultitaskView(in view: UIView, withUUID uuid: String) -> UIView? {
        apps.first { $0.appUUID == uuid }?.view
    }
    
    // Get view's dataUUID property through reflection
    private func getDataUUID(from view: UIView) -> String? {
        let mirror = Mirror(reflecting: view)
        
        if let child = (mirror.children.first { $0.label == "dataUUID" })?.value as? String {
            return child
        }
        
        if view.responds(to: NSSelectorFromString("dataUUID")) {
            return view.value(forKey: "dataUUID") as? String
        }
        
        return nil
    }
    
    @objc public func addRunningAppWithInfo(_ appInfo: LCAppInfo?, appUUID: String, view: UIView?) {
        guard isDockEnabled() else { return }
        
        if apps.contains(where: { $0.appUUID == appUUID }) {
            return
        }
        
        let appName = appInfo?.displayName() ?? "Unknown App"
        let appModel = DockAppModel(appName: appName, appUUID: appUUID, appInfo: appInfo, view: view)
        
        DispatchQueue.main.async {
            if !self.apps.contains(where: { $0.appUUID == appUUID }) {
                self.apps.append(appModel)
            }
            self.markAppAsActive(uuid: appUUID)
            
            if Self.isFullscreenSwitcherEnabled {
                let newVC = view?._viewDelegate() as? DecoratedAppSceneViewController
                self.minimizeAllWindows(except: newVC)
                self.isCollapsed = true
                self.isDockHidden = false
            }
            
            if self.apps.count == 1 || !self.isVisible {
                self.showDock()
            } else if self.isVisible {
                self.updateDockFrame()
            }
            self.bringDockHostingViewToFront()
            self.syncBackgroundKeepAlive()
        }
    }
    
    private func markAppAsActive(uuid: String) {
        recentAppUUIDs.removeAll { $0 == uuid }
        recentAppUUIDs.insert(uuid, at: 0)
        activeAppUUID = uuid
    }

    @objc public func quickSwitchPreviousApp() {
        let impactFeedback = UIImpactFeedbackGenerator(style: .light)
        impactFeedback.impactOccurred()
        DispatchQueue.main.async {
            if let cur = self.activeAppUUID {
                if let prevUUID = self.recentAppUUIDs.first(where: { candidate in
                    candidate != cur && self.apps.contains(where: { $0.appUUID == candidate })
                }) {
                    self.switchToApp(uuid: prevUUID)
                } else {
                    self.returnToHomeScreen()
                }
            } else {
                if let targetUUID = self.recentAppUUIDs.first(where: { candidate in
                    self.apps.contains(where: { $0.appUUID == candidate })
                }) ?? self.apps.last?.appUUID {
                    self.switchToApp(uuid: targetUUID)
                }
            }
        }
    }

    @objc public func switchToApp(uuid: String) {
        DispatchQueue.main.async {
            if self.activeAppUUID == uuid,
               let targetApp = self.apps.first(where: { $0.appUUID == uuid }),
               let targetView = targetApp.view,
               !targetView.isHidden {
                self.collapseSwitcher()
                return
            }
            _ = self.bringMultitaskViewToFront(uuid: uuid)
            self.collapseSwitcher()
        }
    }

    @objc public func returnToHomeScreen() {
        let impactFeedback = UIImpactFeedbackGenerator(style: .light)
        impactFeedback.impactOccurred()
        DispatchQueue.main.async {
            self.minimizeAllWindows(except: nil)
            self.activeAppUUID = nil
            self.collapseSwitcher()
        }
    }

    @objc public func expandSwitcher() {
        DispatchQueue.main.async {
            guard !self.apps.isEmpty else { return }
            self.isCollapsed = false
            self.isDockHidden = false
            if !self.isVisible {
                self.showDock()
            } else {
                self.updateDockFrame()
            }
            self.setupEdgeGestureRecognizers()
            self.bringDockHostingViewToFront()
            self.syncBackgroundKeepAlive()
        }
    }

    @objc public func collapseSwitcher() {
        DispatchQueue.main.async {
            self.isCollapsed = true
            self.isDockHidden = false
            if self.isVisible {
                self.updateDockFrame()
            }
            self.setupEdgeGestureRecognizers()
            self.bringDockHostingViewToFront()
            self.syncBackgroundKeepAlive()
        }
    }
    
    @objc public func minimizeAllWindows(except: DecoratedAppSceneViewController? = nil) {
        DispatchQueue.main.async {
            let fullscreenMode = Self.isFullscreenSwitcherEnabled && self.isDockEnabled()
            self.apps.forEach { app in
                if let vc = app.view?._viewDelegate() as? DecoratedAppSceneViewController,
                   vc != except {
                    app.view?.layer.removeAllAnimations()
                    if fullscreenMode {
                        vc.hideForSwitcher()
                    } else {
                        vc.minimizeWindow()
                    }
                }
            }
            if except == nil {
                self.activeAppUUID = nil
            }
        }
    }
    
    @objc public func toggleDockCollapse() {
        DispatchQueue.main.async {
            self.isCollapsed.toggle()
            self.updateDockFrame()
            self.notifyDockCollapseChanged()
        }
    }
    
    @objc public func notifyDockCollapseChanged() {
        self.updateDockFrame()
        // find fullscreen apps and hide its UINavigationBar
        self.apps.forEach { app in
            if let vc = app.view?._viewDelegate() as? DecoratedAppSceneViewController, vc.isMaximized {
                vc.updateVerticalConstraints()
            }
        }
    }
    
    // Toggle dock hide/show state
    @objc public func toggleDockVisibility() {
        DispatchQueue.main.async {
            self.isDockHidden.toggle()
            self.updateDockFrame()
        }
    }
    
    @objc public func showDockFromHidden() {
        DispatchQueue.main.async {
            self.isDockHidden = false
            self.updateDockFrame()
            self.setupEdgeGestureRecognizers()
        }
    }
    
    @objc public func hideDockToSide() {
        DispatchQueue.main.async {
            self.isDockHidden = true
            self.updateDockFrame()
            self.setupEdgeGestureRecognizers()
        }
    }
    
    // Add edge gesture recognition areas when dock is hidden or in fullscreen switcher mode
    internal func setupEdgeGestureRecognizers() {
        for gesture in activeEdgeGestures {
            gesture.view?.removeGestureRecognizer(gesture)
        }
        activeEdgeGestures.removeAll()
        
        guard let windowScene = UIApplication.shared.connectedScenes.first as? UIWindowScene,
              let keyWindow = windowScene.windows.first else { return }
        
        if Self.isFullscreenSwitcherEnabled && isDockEnabled() {
            if !apps.isEmpty {
                let edgeGesture = UIScreenEdgePanGestureRecognizer(target: self, action: #selector(handleEdgeSwipe(_:)))
                edgeGesture.edges = isOnRightEdge ? .right : .left
                edgeGesture.name = "LCFullscreenSwitcherEdgeGesture"
                keyWindow.addGestureRecognizer(edgeGesture)
                activeEdgeGestures.append(edgeGesture)
            }
            return
        }
        
        keyWindow.gestureRecognizers?.removeAll { gesture in
            return gesture is UITapGestureRecognizer || gesture is UIScreenEdgePanGestureRecognizer
        }
        
        if isDockHidden {
            let leftEdgeGesture = UIScreenEdgePanGestureRecognizer(target: self, action: #selector(handleEdgeSwipe(_:)))
            leftEdgeGesture.edges = .left
            keyWindow.addGestureRecognizer(leftEdgeGesture)
            activeEdgeGestures.append(leftEdgeGesture)
            
            let rightEdgeGesture = UIScreenEdgePanGestureRecognizer(target: self, action: #selector(handleEdgeSwipe(_:)))
            rightEdgeGesture.edges = .right
            keyWindow.addGestureRecognizer(rightEdgeGesture)
            activeEdgeGestures.append(rightEdgeGesture)
        }
    }
    
    @objc private func handleEdgeSwipe(_ gesture: UIScreenEdgePanGestureRecognizer) {
        if Self.isFullscreenSwitcherEnabled && isDockEnabled() {
            guard isCollapsed, gesture.state == .began || gesture.state == .changed else {
                return
            }
            let translation = gesture.translation(in: gesture.view)
            let swipeDistance = abs(translation.x)
            let validDirection = isOnRightEdge ? (translation.x < 0) : (translation.x > 0)
            if validDirection && swipeDistance > 20.0 {
                let impactFeedback = UIImpactFeedbackGenerator(style: .medium)
                impactFeedback.impactOccurred()
                expandSwitcher()
            }
            return
        }
        
        guard isDockHidden, gesture.state == .began || gesture.state == .changed else {
            return
        }
        
        let translation = gesture.translation(in: gesture.view)
        let swipeDistance = abs(translation.x)
        
        if swipeDistance > Constants.edgeSwipeThreshold {
            showDockFromHidden()
        }
    }
    
    // MARK: - Multitask Mode Check
    private func isDockEnabled() -> Bool {
        let multitaskMode = MultitaskMode(rawValue: LCUtils.appGroupUserDefault.integer(forKey: "LCMultitaskMode")) ?? .virtualWindow
        return multitaskMode == .virtualWindow
    }
}

// MARK: - SwiftUI Dock View
@available(iOS 16.0, *)
public struct MultitaskDockSwiftView: View {
    @EnvironmentObject var dockManager: MultitaskDockManager
    @State private var dragOffset = CGSize.zero
    @State private var isMoving: Bool = false
    @AppStorage("LCHideCollapsedDock", store: LCUtils.appGroupUserDefault) var hideCollapsedDock: Bool = false
    
    // Calculate dynamic padding based on user settings
    private var dynamicPadding: CGFloat {
        let basePadding: CGFloat = 4
        let extraPadding = (dockManager.dockWidth - MultitaskDockManager.Constants.defaultDockWidth) * 0.2
        return max(basePadding, basePadding + extraPadding)
    }
    
    public var body: some View {
        if dockManager.isFullscreenSwitcherMode {
            fullscreenSwitcherBody
        } else {
            legacyDockBody
        }
    }
    
    @ViewBuilder
    private var fullscreenSwitcherBody: some View {
        Group {
            if dockManager.isCollapsed {
                SlimEdgeCapsuleView(dragOffset: $dragOffset, onSnapEnd: { translation, allowSideSwap in
                    snapSwitcherAfterDrag(translation: translation, allowSideSwap: allowSideSwap, isCollapsedState: true)
                })
            } else {
                FullscreenSwitcherPanelView(dragOffset: $dragOffset, onSnapEnd: { translation, allowSideSwap in
                    snapSwitcherAfterDrag(translation: translation, allowSideSwap: allowSideSwap, isCollapsedState: false)
                })
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .scaleEffect(dockManager.isVisible ? 1.0 : 0.9)
        .offset(dragOffset)
        .ignoresSafeArea()
        .animation(.spring(response: MultitaskDockManager.Constants.standardAnimationDuration, dampingFraction: MultitaskDockManager.Constants.standardSpringDamping), value: dockManager.isCollapsed)
        .animation(.spring(response: MultitaskDockManager.Constants.standardAnimationDuration, dampingFraction: MultitaskDockManager.Constants.standardSpringDamping), value: dockManager.isOnRightEdge)
    }

    private func snapSwitcherAfterDrag(translation: CGSize, allowSideSwap: Bool, isCollapsedState: Bool) {
        let hcFrame = dockManager.hostingController?.view.frame ?? .zero
        guard let screenBounds = dockManager.keyWindow?.bounds else {
            dragOffset = .zero
            return
        }
        if allowSideSwap {
            let draggedMidX = hcFrame.midX + translation.width
            let crossedCenter = dockManager.isOnRightEdge ? (draggedMidX < screenBounds.width / 2) : (draggedMidX > screenBounds.width / 2)
            if crossedCenter {
                dockManager.isOnRightEdge.toggle()
                dockManager.setupEdgeGestureRecognizers()
            }
        }
        let size = dockManager.switcherPanelSize(for: isCollapsedState)
        let targetX = dockManager.switcherTargetX(isOnRightEdge: dockManager.isOnRightEdge, width: size.width, screenWidth: screenBounds.width, isCollapsedState: isCollapsedState)
        let targetY = dockManager.clampedSwitcherTargetY(desiredOriginY: hcFrame.origin.y + translation.height, panelHeight: size.height, screenHeight: screenBounds.height)
        let newOffset = CGSize(width: targetX - hcFrame.origin.x, height: targetY - hcFrame.origin.y)
        let duration = MultitaskDockManager.Constants.standardAnimationDuration
        
        withAnimation(.spring(response: duration, dampingFraction: MultitaskDockManager.Constants.standardSpringDamping)) {
            self.dragOffset = newOffset
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + duration) {
            dockManager.hostingController?.view.frame = CGRect(x: targetX, y: targetY, width: size.width, height: size.height)
            self.dragOffset = .zero
            dockManager.bringDockHostingViewToFront()
        }
    }
    
    private var legacyDockBody: some View {
        GeometryReader { g in
            VStack(spacing: 8) {
                if dockManager.isCollapsed {
                    CollapsedDockView(isHidden: dockManager.isDockHidden)
                        .onTapGesture {
                            dockManager.toggleDockCollapse()
                        }
                } else {
                    VStack(spacing: 8) {
                        CollapseButtonView()
                            .onTapGesture {
                                dockManager.toggleDockCollapse()
                            }
                        
                        MinimizeAllButtonView()
                            .onTapGesture {
                                dockManager.minimizeAllWindows()
                            }
                        
                        ForEach(dockManager.apps) { app in
                            AppIconView(app: app)
                        }
                    }
                }
            }
            .padding(dynamicPadding)
            .modifier { content in
                if #available(iOS 26.0, *), SharedModel.isLiquidGlassEnabled {
                    content.glassEffect(.regular, in: .rect(cornerRadius: 15))
                } else {
                    content.background(
                        RoundedRectangle(cornerRadius: 15)
                            .fill(Color.black.opacity(dockManager.isDockHidden ? 0.3 : 0.7))
                            .overlay(
                                RoundedRectangle(cornerRadius: 15)
                                    .stroke(Color.white.opacity(dockManager.isDockHidden ? 0.1 : 0.3), lineWidth: 1)
                            )
                    )
                }
            }
            .scaleEffect(dockManager.isVisible ? 1.0 : 0.8)
            .opacity(dockManager.isDockHidden ? (hideCollapsedDock && dockManager.isCollapsed ? 0.01 : 0.4) : 1.0)
            .offset(dragOffset)
            .position(x: g.size.width / 2, y: g.size.height / 2)
        }



        .ignoresSafeArea()
        .gesture(
            DragGesture(minimumDistance: 5)
            .onChanged { value in
                self.isMoving = true
                self.dragOffset = value.translation
            }
            .onEnded { value in
                self.isMoving = true

                let hcFrame = dockManager.hostingController?.view.frame ?? .zero
                
                let currentPhysicalFrame = hcFrame.offsetBy(dx: self.dragOffset.width, dy: self.dragOffset.height)
                
                if dockManager.isPositionChangeGesture(for: hcFrame, translation: value.translation) {
                    let screenBounds = dockManager.keyWindow!.bounds
                    let targetX = dockManager.calculateTargetX(isDockHidden: false, isOnRightSide: currentPhysicalFrame.midX > screenBounds.width / 2, dockWidth: dockManager.dockWidth, screenWidth: screenBounds.width)
                    
                    let safeAreaInsets = dockManager.safeAreaInsets
                    let dockVerticalMargin = MultitaskDockManager.Constants.dockVerticalMargin
                    let minY = safeAreaInsets.top + dockVerticalMargin
                    let maxY = screenBounds.height - safeAreaInsets.bottom - currentPhysicalFrame.height - dockVerticalMargin
                    let targetY = max(minY, min(maxY, currentPhysicalFrame.origin.y))
                    
                    let finalPhysicalPosition = CGPoint(x: targetX, y: targetY)
                    
                    let newOffset = CGSize(
                        width: finalPhysicalPosition.x - hcFrame.origin.x,
                        height: finalPhysicalPosition.y - hcFrame.origin.y
                    )
                    
                    let animationDuration = MultitaskDockManager.Constants.longAnimationDuration
                    
                    withAnimation(.spring(response: animationDuration, dampingFraction: MultitaskDockManager.Constants.standardSpringDamping)) {
                        self.dragOffset = newOffset
                    }
                    
                    DispatchQueue.main.asyncAfter(deadline: .now() + animationDuration) {
                        dockManager.updateFrameAfterAnimation(finalOffset: newOffset)
                        
                        self.dragOffset = .zero
                        
                        self.isMoving = false
                    }
                    return
                }
                
                if dockManager.handleSwipeToHideOrShowGesture(for: hcFrame, translation: value.translation) {
                    withAnimation(.spring(response: MultitaskDockManager.Constants.longAnimationDuration, dampingFraction: MultitaskDockManager.Constants.standardSpringDamping)) {
                        self.dragOffset = .zero
                    }
                    DispatchQueue.main.asyncAfter(deadline: .now() + MultitaskDockManager.Constants.longAnimationDuration) {
                        self.isMoving = false
                    }
                    return
                }
                
                let screenBounds = dockManager.keyWindow!.bounds
                let safeAreaInsets = dockManager.safeAreaInsets
                let dockVerticalMargin = MultitaskDockManager.Constants.dockVerticalMargin
                let minY = safeAreaInsets.top + dockVerticalMargin
                let maxY = screenBounds.height - safeAreaInsets.bottom - currentPhysicalFrame.height - dockVerticalMargin
                let targetY = max(minY, min(maxY, currentPhysicalFrame.origin.y))
                
                let targetX: CGFloat

                let isOnRightSide = hcFrame.origin.x > screenBounds.width / 2
                targetX = dockManager.calculateTargetX(isDockHidden: dockManager.isDockHidden, isOnRightSide: isOnRightSide, dockWidth: currentPhysicalFrame.width, screenWidth: screenBounds.width)
                
                let finalPhysicalPosition = CGPoint(x: targetX, y: targetY)
                
                let newOffset = CGSize(
                    width: finalPhysicalPosition.x - hcFrame.origin.x,
                    height: finalPhysicalPosition.y - hcFrame.origin.y
                )
                
                let animationDuration = MultitaskDockManager.Constants.longAnimationDuration
                
                withAnimation(.spring(response: animationDuration, dampingFraction: MultitaskDockManager.Constants.standardSpringDamping)) {
                    self.dragOffset = newOffset
                }
                
                DispatchQueue.main.asyncAfter(deadline: .now() + animationDuration) {
                    dockManager.updateFrameAfterAnimation(finalOffset: newOffset)
                    
                    self.dragOffset = .zero
                    
                    self.isMoving = false
                }
            }
        )
        .animation(.spring(response: MultitaskDockManager.Constants.standardAnimationDuration, dampingFraction: MultitaskDockManager.Constants.standardSpringDamping), value: dockManager.isCollapsed)
        .animation(.spring(response: MultitaskDockManager.Constants.standardAnimationDuration, dampingFraction: MultitaskDockManager.Constants.standardSpringDamping), value: dockManager.isDockHidden)
        .animation(.spring(response: MultitaskDockManager.Constants.longAnimationDuration, dampingFraction: MultitaskDockManager.Constants.standardSpringDamping), value: dockManager.dockWidth)
        .animation(.spring(response: MultitaskDockManager.Constants.longAnimationDuration, dampingFraction: MultitaskDockManager.Constants.standardSpringDamping), value: dockManager.settingsChanged)
    }
    
    public init() {}
}

// MARK: - Collapsed Dock View
@available(iOS 16.0, *)
struct CollapsedDockView: View {
    let isHidden: Bool
    @EnvironmentObject var dockManager: MultitaskDockManager
    
    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 8)
                .fill(
                    LinearGradient(
                        gradient: Gradient(colors: [
                            Color.blue.opacity(isHidden ? 0.4 : 0.8),
                            Color.blue.opacity(isHidden ? 0.3 : 0.6)
                        ]),
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
                .frame(width: dockManager.adaptiveIconSize, height: dockManager.adaptiveIconSize)
            
            Group {
                if isHidden {
                    Image(systemName: "eye.slash")
                        .foregroundColor(.white.opacity(0.8))
                        .font(.system(size: dockManager.adaptiveIconSize * 0.35, weight: .bold))
                } else {
                    Image(systemName: "chevron.up")
                        .foregroundColor(.white)
                        .font(.system(size: dockManager.adaptiveIconSize * 0.4, weight: .bold))
                }
            }
            .shadow(color: .black.opacity(0.3), radius: 1, x: 0, y: 1)
        }
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .stroke(Color.white.opacity(isHidden ? 0.2 : 0.3), lineWidth: 1)
        )
        .shadow(color: .black.opacity(0.3), radius: 3, x: 0, y: 2)
        .scaleEffect(isHidden ? 0.9 : 1.0)
        .animation(.easeInOut(duration: 0.2), value: isHidden)
        .animation(.spring(response: MultitaskDockManager.Constants.longAnimationDuration, dampingFraction: MultitaskDockManager.Constants.standardSpringDamping), value: dockManager.adaptiveIconSize)
    }
}

// MARK: - Collapse Button View
@available(iOS 16.0, *)
struct CollapseButtonView: View {
    @EnvironmentObject var dockManager: MultitaskDockManager
    
    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 8)  
                .fill(Color.gray.opacity(0.8))
                .frame(width: dockManager.adaptiveIconSize, height: dockManager.adaptiveIconSize)
            
            Image(systemName: "chevron.down")
                .foregroundColor(.white)
                .font(.system(size: dockManager.adaptiveIconSize * 0.4, weight: .semibold))
        }
        .overlay(
            RoundedRectangle(cornerRadius: 8)  
                .stroke(Color.white.opacity(0.2), lineWidth: 1)
        )
        .animation(.spring(response: MultitaskDockManager.Constants.longAnimationDuration, dampingFraction: MultitaskDockManager.Constants.standardSpringDamping), value: dockManager.adaptiveIconSize)
    }
}

// MARK: - Minimize All Button View
@available(iOS 16.0, *)
struct MinimizeAllButtonView: View {
    @EnvironmentObject var dockManager: MultitaskDockManager
    
    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 8)
                .fill(Color.gray.opacity(0.8))
                .frame(width: dockManager.adaptiveIconSize, height: dockManager.adaptiveIconSize)
            
            Image(systemName: "rectangle.stack.badge.minus")
                .foregroundColor(.white)
                .font(.system(size: dockManager.adaptiveIconSize * 0.4, weight: .semibold))
        }
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .stroke(Color.white.opacity(0.2), lineWidth: 1)
        )
    }
}

// MARK: - Icon Cache Manager
class IconCacheManager {
    static let shared = IconCacheManager()
    private var cache: [String: UIImage] = [:]
    private let cacheQueue = DispatchQueue(label: "icon.cache.queue", attributes: .concurrent)
    
    private init() {}
    
    func getIcon(for key: String) -> UIImage? {
        return cacheQueue.sync {
            return cache[key]
        }
    }
    
    func setIcon(_ icon: UIImage, for key: String) {
        cacheQueue.async(flags: .barrier) {
            self.cache[key] = icon
        }
    }
    
    func clearCache() {
        cacheQueue.async(flags: .barrier) {
            self.cache.removeAll()
        }
    }
}
// MARK: - App Icon View
@available(iOS 16.0, *)
struct AppIconView: View {
    let app: DockAppModel
    @State private var isPressed = false
    @State private var appIcon: UIImage?
    @State private var isLoading = true
    @EnvironmentObject var dockManager: MultitaskDockManager
    @AppStorage("darkModeIcon", store: LCUtils.appGroupUserDefault) var darkModeIcon = false
    
    private var iconSize: CGFloat {
        return dockManager.adaptiveIconSize
    }
    
    var body: some View {
        Group {
            if isLoading && appIcon == nil {
                LoadingIconView()
            } else if let icon = appIcon {
                IconImageView(icon: icon)
            } else {
                RoundedRectangle(cornerRadius: 16)
                .fill(Color.gray.opacity(0.3))
            }
        }
        .frame(width: iconSize, height: iconSize)
        .shadow(color: .black.opacity(0.3), radius: 4, x: 0, y: 3)
        .scaleEffect(isPressed ? 1.15 : 1.0)
        .animation(.easeInOut(duration: 0.1), value: isPressed)
        .animation(.easeInOut(duration: MultitaskDockManager.Constants.standardAnimationDuration), value: dockManager.settingsChanged)
        .onAppear {
            loadAppIcon()
        }
        .onPressGesture(
            onPress: { 
                isPressed = true
            },
            onRelease: { location in 
                isPressed = false
                let impactFeedback = UIImpactFeedbackGenerator(style: .medium)
                impactFeedback.impactOccurred()
                let _ = dockManager.bringMultitaskViewToFront(uuid: app.appUUID, from: location)
            }
        )
        .contentShape(Rectangle())
    }
    
    private func loadAppIcon() {
        let cacheKey = "\(app.appName)_\(app.appUUID)"
        
        if let cachedIcon = IconCacheManager.shared.getIcon(for: cacheKey) {
            self.appIcon = cachedIcon
            self.isLoading = false
            return
        }
        
        DispatchQueue.global(qos: .userInitiated).async {
            var finalIcon: UIImage?
            
            if let appInfo = self.app.appInfo {
                finalIcon = appInfo.iconIsDarkIcon(darkModeIcon)
            } else {
                if let foundAppInfo = AppInfoProvider.shared.findAppInfo(appName: self.app.appName, dataUUID: self.app.appUUID) {
                    finalIcon = foundAppInfo.iconIsDarkIcon(darkModeIcon)
                }
            }
            
            DispatchQueue.main.async {
                self.isLoading = false
                if let icon = finalIcon {
                    self.appIcon = icon
                    IconCacheManager.shared.setIcon(icon, for: cacheKey)
                }
            }
        }
    }
}

// MARK: - Press Gesture Helper
extension View {
    func onPressGesture(onPress: @escaping () -> Void, onRelease: @escaping (_ location: CGPoint) -> Void) -> some View {
        self.simultaneousGesture(
            DragGesture(minimumDistance: 0, coordinateSpace: .global)
                .onChanged { value in
                    if value.translation == CGSize.zero {
                        onPress()
                    }
                }
                .onEnded { value in
                    onRelease(value.startLocation)
                }
        )
    }
}

// MARK: - Fullscreen Switcher Edge Capsule & Panel Views
@available(iOS 16.0, *)
struct SlimEdgeCapsuleView: View {
    @EnvironmentObject var dockManager: MultitaskDockManager
    @Binding var dragOffset: CGSize
    let onSnapEnd: (_ translation: CGSize, _ allowSideSwap: Bool) -> Void
    @State private var isPressed = false

    var body: some View {
        ZStack(alignment: dockManager.isOnRightEdge ? .trailing : .leading) {
            Color.clear
            Capsule()
                .fill(Color.white.opacity(isPressed ? 0.85 : 0.55))
                .frame(width: 6, height: 48)
                .modifier { content in
                    if #available(iOS 26.0, *), SharedModel.isLiquidGlassEnabled {
                        content.glassEffect(.regular, in: Capsule())
                    } else {
                        content
                    }
                }
                .overlay(
                    Capsule()
                        .stroke(Color.black.opacity(isPressed ? 0.55 : 0.35), lineWidth: 1.0)
                )
                .shadow(color: .black.opacity(0.45), radius: 3, x: 0, y: 1)
                .scaleEffect(isPressed ? 1.08 : 1.0)
                .padding(dockManager.isOnRightEdge ? .trailing : .leading, 3)
        }
        .frame(width: 26, height: 72)
        .contentShape(Rectangle())
        .gesture(
            DragGesture(minimumDistance: 0)
                .onChanged { value in
                    isPressed = true
                    if abs(value.translation.width) > 4 || abs(value.translation.height) > 4 {
                        dragOffset = value.translation
                    }
                }
                .onEnded { value in
                    isPressed = false
                    let dx = value.translation.width
                    let dy = value.translation.height
                    if abs(dx) < 8 && abs(dy) < 8 {
                        dragOffset = .zero
                        dockManager.quickSwitchPreviousApp()
                        return
                    }
                    let hcFrame = dockManager.hostingController?.view.frame ?? .zero
                    let screenWidth = dockManager.keyWindow?.bounds.width ?? 390
                    let draggedMidX = hcFrame.midX + dx
                    let crossedCenter = dockManager.isOnRightEdge ? (draggedMidX < screenWidth / 2) : (draggedMidX > screenWidth / 2)
                    let isInward = dockManager.isOnRightEdge ? (dx < 0) : (dx > 0)
                    if !crossedCenter && isInward && abs(dx) > 16 && abs(dx) > abs(dy) {
                        dragOffset = .zero
                        let impact = UIImpactFeedbackGenerator(style: .medium)
                        impact.impactOccurred()
                        dockManager.expandSwitcher()
                        return
                    }
                    onSnapEnd(value.translation, true)
                }
        )
        .animation(.easeInOut(duration: 0.12), value: isPressed)
    }
}

@available(iOS 16.0, *)
struct FullscreenSwitcherPanelView: View {
    @EnvironmentObject var dockManager: MultitaskDockManager
    @Binding var dragOffset: CGSize
    let onSnapEnd: (_ translation: CGSize, _ allowSideSwap: Bool) -> Void

    var body: some View {
        VStack(spacing: 8) {
            Button(action: {
                dockManager.collapseSwitcher()
            }) {
                Image(systemName: dockManager.isOnRightEdge ? "chevron.right" : "chevron.left")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundColor(.primary)
                    .frame(width: 44, height: 30)
                    .background(
                        RoundedRectangle(cornerRadius: 10)
                            .fill(Color.primary.opacity(0.12))
                    )
            }
            .buttonStyle(.plain)

            Button(action: {
                dockManager.toggleHostOrientation()
                dockManager.collapseSwitcher()
            }) {
                Image(systemName: "rotate.right")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundColor(.primary)
                    .frame(width: 44, height: 30)
                    .background(
                        RoundedRectangle(cornerRadius: 10)
                            .fill(Color.primary.opacity(0.12))
                    )
            }
            .buttonStyle(.plain)

            Button(action: {
                dockManager.toggleActiveAppVideoPiP()
            }) {
                Image(systemName: "pip.enter")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundColor(.primary)
                    .frame(width: 44, height: 30)
                    .background(
                        RoundedRectangle(cornerRadius: 10)
                            .fill(Color.primary.opacity(0.12))
                    )
            }
            .buttonStyle(.plain)

            Button(action: {
                dockManager.returnToHomeScreen()
            }) {
                ZStack {
                    RoundedRectangle(cornerRadius: 12)
                        .fill(dockManager.activeAppUUID == nil ? Color.accentColor.opacity(0.28) : Color.primary.opacity(0.12))
                        .frame(width: 44, height: 44)
                    Image(systemName: "house.fill")
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundColor(dockManager.activeAppUUID == nil ? .accentColor : .primary)
                }
                .overlay(
                    RoundedRectangle(cornerRadius: 12)
                        .stroke(dockManager.activeAppUUID == nil ? Color.accentColor : Color.white.opacity(0.2), lineWidth: dockManager.activeAppUUID == nil ? 2 : 0.75)
                )
            }
            .buttonStyle(.plain)

            if !dockManager.apps.isEmpty {
                Divider()
                    .opacity(0.3)
                    .padding(.horizontal, 6)

                ScrollView(.vertical, showsIndicators: false) {
                    VStack(spacing: 8) {
                        ForEach(dockManager.apps) { app in
                            SwitcherAppIconView(app: app)
                        }
                    }
                }
            }
        }
        .padding(.vertical, 10)
        .padding(.horizontal, 10)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .modifier { content in
            if #available(iOS 26.0, *), SharedModel.isLiquidGlassEnabled {
                content.glassEffect(.regular, in: .rect(cornerRadius: 18))
            } else {
                content.background(
                    RoundedRectangle(cornerRadius: 18)
                        .fill(.ultraThinMaterial)
                        .overlay(
                            RoundedRectangle(cornerRadius: 18)
                                .stroke(Color.white.opacity(0.28), lineWidth: 1)
                        )
                )
            }
        }
        .shadow(color: .black.opacity(0.25), radius: 10, x: 0, y: 4)
        .gesture(
            DragGesture(minimumDistance: 12)
                .onChanged { value in
                    dragOffset = value.translation
                }
                .onEnded { value in
                    let dx = value.translation.width
                    let dy = value.translation.height
                    let isOutward = dockManager.isOnRightEdge ? (dx > 20) : (dx < -20)
                    if isOutward && abs(dx) > abs(dy) {
                        dragOffset = .zero
                        dockManager.collapseSwitcher()
                        return
                    }
                    onSnapEnd(value.translation, true)
                }
        )
    }
}

@available(iOS 16.0, *)
struct SwitcherAppIconView: View {
    let app: DockAppModel
    @EnvironmentObject var dockManager: MultitaskDockManager
    @AppStorage("darkModeIcon", store: LCUtils.appGroupUserDefault) var darkModeIcon = false
    @State private var appIcon: UIImage?
    @State private var isLoading = true

    private var isActive: Bool {
        dockManager.activeAppUUID == app.appUUID
    }

    var body: some View {
        Group {
            if isLoading && appIcon == nil {
                LoadingIconView()
            } else if let icon = appIcon {
                IconImageView(icon: icon)
            } else {
                RoundedRectangle(cornerRadius: 12)
                    .fill(Color.gray.opacity(0.3))
            }
        }
        .frame(width: 44, height: 44)
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .overlay(
            RoundedRectangle(cornerRadius: 12)
                .stroke(isActive ? Color.accentColor : Color.clear, lineWidth: 2.2)
        )
        .shadow(color: .black.opacity(0.22), radius: 3, x: 0, y: 2)
        .contentShape(RoundedRectangle(cornerRadius: 12))
        .onAppear {
            loadAppIcon()
        }
        .onTapGesture {
            let impact = UIImpactFeedbackGenerator(style: .medium)
            impact.impactOccurred()
            dockManager.switchToApp(uuid: app.appUUID)
        }
        .contextMenu {
            Button {
                let vc = app.view?._viewDelegate() as? DecoratedAppSceneViewController
                vc?.toggleVideoPiP()
                dockManager.collapseSwitcher()
            } label: {
                Label("视频画中画 (16:9)", systemImage: "pip.enter")
            }

            Button {
                let vc = app.view?._viewDelegate() as? DecoratedAppSceneViewController
                vc?.togglePiP()
                dockManager.collapseSwitcher()
            } label: {
                Label("整屏画中画 (PiP)", systemImage: "rectangle.inset.bottomright.filled")
            }

            Button {
                dockManager.toggleHostOrientation()
                dockManager.collapseSwitcher()
            } label: {
                Label("切换横 / 竖屏", systemImage: "rotate.right")
            }

            Button {
                let vc = app.view?._viewDelegate() as? DecoratedAppSceneViewController
                vc?.maximizeWindow()
                dockManager.collapseSwitcher()
            } label: {
                Label("切换小窗 / 全屏", systemImage: "arrow.up.left.and.arrow.down.right")
            }

            Button(role: .destructive) {
                let vc = app.view?._viewDelegate() as? DecoratedAppSceneViewController
                vc?.closeWindow()
                dockManager.collapseSwitcher()
            } label: {
                Label("关闭此应用", systemImage: "xmark.circle")
            }
        }
    }

    private func loadAppIcon() {
        let cacheKey = "\(app.appName)_\(app.appUUID)_\(darkModeIcon ? "dark" : "light")"
        if let cached = IconCacheManager.shared.getIcon(for: cacheKey) {
            self.appIcon = cached
            self.isLoading = false
            return
        }
        DispatchQueue.global(qos: .userInitiated).async {
            var finalIcon: UIImage?
            if let appInfo = self.app.appInfo {
                finalIcon = appInfo.iconIsDarkIcon(darkModeIcon)
            } else if let foundInfo = AppInfoProvider.shared.findAppInfo(appName: self.app.appName, dataUUID: self.app.appUUID) {
                finalIcon = foundInfo.iconIsDarkIcon(darkModeIcon)
            }
            DispatchQueue.main.async {
                self.isLoading = false
                if let icon = finalIcon {
                    self.appIcon = icon
                    IconCacheManager.shared.setIcon(icon, for: cacheKey)
                }
            }
        }
    }
}

// MARK: - Loading Icon View
struct LoadingIconView: View {
    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 8)
                .fill(Color.gray.opacity(0.3))
            
            ProgressView()
                .progressViewStyle(CircularProgressViewStyle(tint: .white))
                .scaleEffect(1.2)
        }
    }
}
