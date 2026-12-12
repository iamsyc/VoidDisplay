import VoidDisplayVirtualDisplay
import VoidDisplayCGVirtualDisplay
import VoidDisplayCapture
import VoidDisplayDesignSystem
import VoidDisplaySharing
import VoidDisplaySupport
import VoidDisplayObservability
import VoidDisplayRuntime
import VoidDisplayFoundation
//
//  VoidDisplayApp.swift
//  VoidDisplay
//
//

import AppKit
import Darwin
import Foundation
import SwiftUI

public struct VoidDisplayApplication: App {
    @NSApplicationDelegateAdaptor(VoidDisplayApplicationDelegate.self) private var appDelegate
    @State private var capture: CaptureController
    @State private var sharing: SharingController
    @State private var virtualDisplay: VirtualDisplayController
    @State private var capturePerformancePreferences: CapturePerformancePreferences
    @State private var navigation: AppNavigationController
    @State private var feedbackController: AppSettingsFeedbackController
    private let observability: ObservabilityCenter
    private let displayRuntime: DisplayRuntime
    private let sharingAdapter: DisplayRuntimeSharingAdapter
    private let launchAtLogin: any LaunchAtLoginServing
    private let wallpaperProvider: any DisplayWallpaperProviding
    private let physicalCatalogProvider: any PhysicalDisplayCatalogProviding
    private let openScreenCapturePrivacySettings: @MainActor (@escaping (URL) -> Void) -> Void

    public init() {
        AppSingleInstanceGuard.acquireSingleInstanceLockOrExit()
        let env = AppBootstrap.makeEnvironment()
        _capture = State(initialValue: env.capture)
        _sharing = State(initialValue: env.sharing)
        _virtualDisplay = State(initialValue: env.virtualDisplay)
        _capturePerformancePreferences = State(initialValue: env.capturePerformancePreferences)
        _navigation = State(initialValue: AppNavigationController())
        _feedbackController = State(initialValue: env.feedbackController)
        observability = env.observability
        displayRuntime = env.displayRuntime
        sharingAdapter = env.sharingAdapter
        launchAtLogin = env.launchAtLogin
        wallpaperProvider = env.wallpaperProvider
        physicalCatalogProvider = env.physicalCatalogProvider
        openScreenCapturePrivacySettings = env.openScreenCapturePrivacySettings
        AppTerminationCleanup.shared.install {
            await env.prepareForTermination()
        }
    }

    public var body: some Scene {
        Window("VoidDisplay", id: AppWindowID.main) {
            Group {
                if UITestRuntime.isEnabled && [.previewActive, .previewRecovery].contains(UITestRuntime.scenario) {
                    PreviewUITestHost(capture: capture, displayRuntime: displayRuntime) {
                        HomeView(
                            observability: observability,
                            feedbackController: feedbackController,
                            displayRuntime: displayRuntime,
                            sharingAdapter: sharingAdapter,
                            launchAtLogin: launchAtLogin,
                            wallpaperProvider: wallpaperProvider,
                            physicalCatalogProvider: physicalCatalogProvider,
                            openScreenCapturePrivacySettings: openScreenCapturePrivacySettings
                        )
                    }
                } else if UITestRuntime.isEnabled && UITestRuntime.scenario == .previewWindowPayload {
                    CaptureDisplayWindowRoot(
                        previewID: nil,
                        previewActions: CaptureUIComposition.previewActions(
                            capture: capture,
                            displayRuntime: displayRuntime,
                            capturePerformancePreferences: capturePerformancePreferences
                        ),
                        sharingStatusProvider: CaptureUIComposition.sharingStatusProvider(sharing: sharing)
                    )
                } else {
                    HomeView(
                        observability: observability,
                        feedbackController: feedbackController,
                        displayRuntime: displayRuntime,
                        sharingAdapter: sharingAdapter,
                        launchAtLogin: launchAtLogin,
                        wallpaperProvider: wallpaperProvider,
                        physicalCatalogProvider: physicalCatalogProvider,
                        openScreenCapturePrivacySettings: openScreenCapturePrivacySettings
                    )
                }
            }
            .environment(capture)
            .environment(sharing)
            .environment(virtualDisplay)
            .environment(capturePerformancePreferences)
            .environment(navigation)
            .background {
                if UITestRuntime.isEnabled {
                    UITestWindowSizeHost(
                        size: UITestRuntime.windowSize
                            ?? UITestWindowSize(width: 600, height: 640)
                    )
                        .frame(width: 0, height: 0)
                        .accessibilityHidden(true)
                }
            }
            .overlay {
                if UITestRuntime.shouldAdvanceFocus {
                    UITestFocusTraversalHost()
                        .frame(width: 0, height: 0)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
        }
        .windowToolbarStyle(.unifiedCompact(showsTitle: false))
        .defaultSize(
            width: UITestRuntime.windowSize?.width ?? 600,
            height: UITestRuntime.windowSize?.height ?? 508
        )

        MenuBarExtra("VoidDisplay", systemImage: "display.2") {
            MenuBarQuickActionsView(
                capture: capture,
                sharing: sharing,
                virtualDisplay: virtualDisplay,
                capturePerformancePreferences: capturePerformancePreferences,
                displayRuntime: displayRuntime,
                sharingAdapter: sharingAdapter
            )
            .environment(navigation)
        }
        .menuBarExtraStyle(.window)

        WindowGroup(for: CapturePreviewID.self) { $previewID in
            CaptureDisplayWindowRoot(
                previewID: previewID,
                previewActions: CaptureUIComposition.previewActions(
                    capture: capture,
                    displayRuntime: displayRuntime,
                    capturePerformancePreferences: capturePerformancePreferences
                ),
                sharingStatusProvider: CaptureUIComposition.sharingStatusProvider(sharing: sharing)
            )
                .environment(capture)
                .environment(sharing)
                .environment(virtualDisplay)
        }
        .windowToolbarStyle(.unifiedCompact(showsTitle: true))
        .commands {
            MainWindowCommands(navigation: navigation)
        }

        Settings {
            AppSettingsView(
                observability: observability,
                feedbackController: feedbackController,
                displayRuntime: displayRuntime,
                launchAtLogin: launchAtLogin
            )
                .environment(capture)
                .environment(sharing)
                .environment(virtualDisplay)
                .environment(capturePerformancePreferences)
                .environment(navigation)
        }
    }
}

private struct UITestFocusTraversalHost: NSViewRepresentable {
    func makeNSView(context _: Context) -> NSView {
        UITestFocusTraversalView()
    }

    func updateNSView(_: NSView, context _: Context) {}
}

private struct UITestWindowSizeHost: NSViewRepresentable {
    let size: UITestWindowSize

    func makeNSView(context _: Context) -> NSView {
        UITestWindowSizeView(size: size)
    }

    func updateNSView(_ nsView: NSView, context _: Context) {
        guard let sizeView = nsView as? UITestWindowSizeView else { return }
        sizeView.apply(size: size)
    }
}

private final class UITestWindowSizeView: NSView {
    private var size: UITestWindowSize

    init(size: UITestWindowSize) {
        self.size = size
        super.init(frame: .zero)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        nil
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        applyWindowSize()
    }

    func apply(size: UITestWindowSize) {
        guard self.size != size else { return }
        self.size = size
        applyWindowSize()
    }

    private func applyWindowSize() {
        guard window != nil else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            window?.setContentSize(NSSize(width: size.width, height: size.height))
        }
    }
}

private final class UITestFocusTraversalView: NSView {
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard window != nil else { return }
        DispatchQueue.main.async { [weak self] in
            self?.window?.selectNextKeyView(nil)
        }
    }
}

@MainActor
package final class AppTerminationCleanup {
    static let shared = AppTerminationCleanup()
    private var handler: (@MainActor () async -> Void)?
    private var task: Task<Void, Never>?

    package func install(_ handler: @escaping @MainActor () async -> Void) {
        self.handler = handler
    }

    package func requestTermination(reply: @escaping @MainActor () -> Void) -> NSApplication.TerminateReply {
        guard task == nil else { return .terminateLater }
        guard let handler else { return .terminateNow }
        self.handler = nil
        task = Task {
            await handler()
            self.task = nil
            reply()
        }
        return .terminateLater
    }
}

@MainActor
private final class VoidDisplayApplicationDelegate: NSObject, NSApplicationDelegate {
    func applicationDidBecomeActive(_ notification: Notification) {
        guard UITestRuntime.isEnabled, UITestRuntime.scenario == .menuBarQuickActions else { return }
        // Leave room for the real status item when other apps fill the menu bar on small displays.
        NSApp.mainMenu?.items.dropFirst().forEach { $0.isHidden = true }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        AppTerminationCleanup.shared.requestTermination {
            sender.reply(toApplicationShouldTerminate: true)
        }
    }
}

@MainActor
package enum AppSingleInstanceGuard {
    package enum LockAcquisitionResult: Equatable, Sendable {
        case acquired
        case heldByOtherInstance
        case failed(errorCode: Int32)
    }

    private static var lockFileDescriptor: Int32 = -1

    static func acquireSingleInstanceLockOrExit() {
        switch acquireSingleInstanceLock(bundleIdentifier: Bundle.main.bundleIdentifier) {
        case .acquired:
            return
        case .heldByOtherInstance:
            activateExistingApplication(
                currentProcessIdentifier: ProcessInfo.processInfo.processIdentifier,
                bundleIdentifier: Bundle.main.bundleIdentifier
            )
            exit(EXIT_SUCCESS)
        case let .failed(errorCode):
            AppLog.general.error(
                "Single-instance lock failed with errno \(errorCode, privacy: .public); continuing startup."
            )
        }
    }

    package static func lockFileName(bundleIdentifier: String?) -> String {
        let rawName = bundleIdentifier.flatMap { $0.isEmpty ? nil : $0 } ?? "voiddisplay"
        let allowedCharacters = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: ".-_"))
        let sanitizedName = String(rawName.unicodeScalars.map { scalar in
            allowedCharacters.contains(scalar) ? Character(scalar) : "_"
        })
        return "\(sanitizedName).single-instance.lock"
    }

    private static func acquireSingleInstanceLock(bundleIdentifier: String?) -> LockAcquisitionResult {
        if lockFileDescriptor >= 0 {
            return .acquired
        }

        guard let lockFileURL = lockFileURL(bundleIdentifier: bundleIdentifier) else {
            return .failed(errorCode: EIO)
        }
        let descriptor = open(lockFileURL.path, O_CREAT | O_RDWR | O_CLOEXEC, S_IRUSR | S_IWUSR)
        guard descriptor >= 0 else {
            return classifyLockAttempt(
                openedDescriptor: descriptor,
                flockResult: nil,
                errorCode: errno
            )
        }
        _ = fcntl(descriptor, F_SETFD, FD_CLOEXEC)

        let flockResult = flock(descriptor, LOCK_EX | LOCK_NB)
        guard flockResult == 0 else {
            let errorCode = errno
            close(descriptor)
            return classifyLockAttempt(
                openedDescriptor: descriptor,
                flockResult: flockResult,
                errorCode: errorCode
            )
        }

        lockFileDescriptor = descriptor
        writeCurrentProcessIdentifier(to: descriptor)
        return .acquired
    }

    package static func classifyLockAttempt(
        openedDescriptor: Int32,
        flockResult: Int32?,
        errorCode: Int32
    ) -> LockAcquisitionResult {
        guard openedDescriptor >= 0 else {
            return .failed(errorCode: errorCode)
        }
        guard let flockResult else {
            return .failed(errorCode: EINVAL)
        }
        guard flockResult != 0 else {
            return .acquired
        }
        return classifyFlockFailure(errorCode: errorCode)
    }

    private static func classifyFlockFailure(errorCode: Int32) -> LockAcquisitionResult {
        if errorCode == EWOULDBLOCK {
            return .heldByOtherInstance
        }
        return .failed(errorCode: errorCode)
    }

    private static func lockFileURL(bundleIdentifier: String?) -> URL? {
        guard let applicationSupportURL = FileManager.default.urls(
            for: .applicationSupportDirectory,
            in: .userDomainMask
        ).first else {
            return nil
        }

        let lockDirectoryURL = applicationSupportURL.appendingPathComponent("VoidDisplay", isDirectory: true)
        do {
            try FileManager.default.createDirectory(
                at: lockDirectoryURL,
                withIntermediateDirectories: true
            )
        } catch {
            return nil
        }

        return lockDirectoryURL.appendingPathComponent(
            lockFileName(bundleIdentifier: bundleIdentifier),
            isDirectory: false
        )
    }

    private static func writeCurrentProcessIdentifier(to descriptor: Int32) {
        _ = ftruncate(descriptor, 0)
        _ = lseek(descriptor, 0, SEEK_SET)
        let pidText = "\(ProcessInfo.processInfo.processIdentifier)\n"
        pidText.withCString { pointer in
            _ = write(descriptor, pointer, strlen(pointer))
        }
    }

    private static func activateExistingApplication(currentProcessIdentifier: pid_t, bundleIdentifier: String?) {
        guard let bundleIdentifier else {
            return
        }

        NSWorkspace.shared.runningApplications
            .first {
                $0.processIdentifier != currentProcessIdentifier
                    && $0.bundleIdentifier == bundleIdentifier
            }?
            .activate(options: [.activateAllWindows])
    }

}
