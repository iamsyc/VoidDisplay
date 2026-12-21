import AppKit
import VoidDisplayFoundation
import VoidDisplayVirtualDisplay

struct SerialPlan {
    let online: Set<UInt32>
    let protected: Set<UInt32>
    let assigned: Set<UInt32>

    init(displays: DisplayList, protected: Set<UInt32>, assigned: Set<UInt32>) throws {
        guard !displays.outputs.contains(where: { $0.managed && $0.serial == 0 }) else {
            throw AcceptanceFailure(.blocked, "managed_serial_unknown")
        }
        online = Set(displays.outputs.map(\.serial))
        self.protected = protected
        self.assigned = assigned
    }

    /// The app proposes the first number free in its own store. A different process
    /// may already own that number, including a currently offline auto-restore entry.
    var proposal: UInt32 { firstFree(excluding: assigned) }
    var target: UInt32 { firstFree(excluding: assigned.union(online).union(protected)) }
    var canCreateEnabled: Bool { proposal == target }

    func requireFree(_ serial: UInt32) throws {
        guard serial > 0, !ExternalHiDPICompanionCoordinator.reservedSerials.contains(serial),
              !online.contains(serial), !protected.contains(serial), !assigned.contains(serial) else {
            throw AcceptanceFailure(.blocked, "serial_no_longer_available")
        }
    }

    private func firstFree(excluding used: Set<UInt32>) -> UInt32 {
        var serial: UInt32 = 1
        while used.contains(serial) || ExternalHiDPICompanionCoordinator.reservedSerials.contains(serial) {
            serial += 1
        }
        return serial
    }
}

struct LiveMode: Equatable {
    let width, height, pixelsWide, pixelsHigh: Int

    init(_ id: UInt32) throws {
        guard let mode = CGDisplayCopyDisplayMode(id), mode.width > 0, mode.height > 0,
              mode.pixelWidth >= mode.width, mode.pixelHeight >= mode.height else {
            throw AcceptanceFailure(.unknown, "mode_readback_unavailable")
        }
        width = mode.width
        height = mode.height
        pixelsWide = mode.pixelWidth
        pixelsHigh = mode.pixelHeight
    }
}

@MainActor
final class DisplayJourney {
    let app: CandidateProcess
    private let initial: DisplayList
    private let daily: URL
    private(set) var serials = Set<UInt32>()
    private(set) var observations: [String] = []

    init(app: CandidateProcess, daily: URL) throws {
        self.app = app
        self.daily = daily
        initial = try DisplayList.read()
    }

    func record(_ event: String) { observations.append(event) }

    private func settings(_ file: URL) throws -> VirtualDisplaySettings {
        do {
            return try JSONDecoder().decode(VirtualDisplaySettings.self, from: Data(contentsOf: file))
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile { return .init() }
        catch { throw AcceptanceFailure(.blocked, "serial_store_unreadable") }
    }

    func configurations() throws -> [VirtualDisplayConfig] {
        try settings(app.context.virtualDisplayConfigsURL).configs
    }

    private func allocation(except id: UUID? = nil) throws -> SerialPlan {
        let current = try safeOutputs()
        return try SerialPlan(displays: current, protected: settings(daily).reservedSerialNumbers,
                              assigned: Set(configurations().filter { $0.id != id }.map(\.serialNum)))
    }

    private func safeOutputs() throws -> DisplayList {
        let list = try DisplayList.read()
        guard list.primary == initial.primary,
              initial.outputs.allSatisfy(list.outputs.contains),
              CGDisplayIsActive(list.primary.id) != 0 else {
            throw AcceptanceFailure(.blocked, "original_desktop_changed")
        }
        return list
    }

    func liveID(_ config: VirtualDisplayConfig) throws -> UInt32? {
        let matching = try safeOutputs().outputs.filter { $0.serial == config.serialNum }
        if matching.isEmpty { return nil }
        guard serials.contains(config.serialNum), matching.count == 1, let output = matching.first,
              output.managed, !output.main, !initial.outputs.contains(where: { $0.id == output.id }),
              CGDisplayIsInMirrorSet(output.id) == 0 else { throw AcceptanceFailure(.failed, "unsafe_output_identity") }
        return CGDisplayIsActive(output.id) != 0 ? output.id : nil
    }

    @discardableResult
    func online(_ config: VirtualDisplayConfig) async throws -> UInt32 {
        try await observe("temporary_display_online", timeout: .seconds(20)) {
            try self.app.checkRunning()
            guard let id = try self.liveID(config), CGDisplayCopyDisplayMode(id) != nil else { return nil }
            _ = try LiveMode(id)
            guard try self.app.readHelpers().contains(where: { $0.executable == self.app.pinned.build.displayHostPath })
            else { return nil }
            return id
        }
    }

    func waitOffline() async throws {
        guard !serials.isEmpty else { return }
        try await observe("temporary_displays_offline", timeout: .seconds(15)) {
            let all = try DisplayList.read()
            return all.outputs.contains(where: { $0.managed && (self.serials.contains($0.serial) || $0.serial == 0) })
                ? nil : ()
        } as Void
    }

    private func readSaved(_ name: String, phase: String, matching: (VirtualDisplayConfig) -> Bool) async throws -> VirtualDisplayConfig {
        try await observe("saved_\(phase)") {
            try self.app.checkRunning()
            return try self.configurations().first(where: { $0.displayName == name && matching($0) })
        }
    }

    func select(_ config: VirtualDisplayConfig) async throws {
        try await app.press("studio_rail_pill_virtual-\(config.id.uuidString)")
        try await observe("selected_target") {
            try self.app.checkRunning()
            return self.app.lookup("studio_selected_display_title")?.text == config.displayName ? () : nil
        } as Void
    }

    private func openEditor(_ config: VirtualDisplayConfig) async throws {
        try await select(config)
        try await app.press("home_virtual_display_more_button")
        try await app.press("virtual_display_edit_button")
        let name = try await app.node("studio_edit_name_field")
        guard name.text == config.displayName else { throw AcceptanceFailure(.failed, "wrong_edit_target") }
    }

    func create(_ index: Int, restore: Bool = false) async throws -> VirtualDisplayConfig {
        let name = "VD-\(app.isolation.prefix(8))-\(index)"
        try await app.press("home_add_virtual_display_button")
        try await app.assign(name, to: "studio_create_name_field")
        let auto = try await app.node("studio_create_restore_on_login")
        guard auto.attribute(kAXValueAttribute) as? Bool == false else {
            throw AcceptanceFailure(.failed, "unexpected_login_restore")
        }
        let plan = try allocation()
        if plan.canCreateEnabled && restore { try app.press(auto) }
        let action = plan.canCreateEnabled ? "studio_create_enable_button" : "studio_create_only_button"
        let button = try await app.node(action, actionable: true)
        let latest = try allocation()
        guard latest.proposal == plan.proposal else { throw AcceptanceFailure(.failed, "allocation_changed") }
        try latest.requireFree(plan.target)
        serials.insert(plan.target)
        try app.press(button)
        var config = try await readSaved(name, phase: "creation") { $0.serialNum == plan.proposal }
        guard config.restoreOnLogin == (plan.canCreateEnabled && restore) else {
            throw AcceptanceFailure(.failed, "unexpected_restore_setting")
        }
        try await app.waitGone("virtual_display_create_form")
        if plan.canCreateEnabled {
            record("created_enabled")
        } else {
            // The conflicting serial is only ever present in a disabled draft.
            try await openEditor(config)
            try await app.assign(String(plan.target), to: "studio_edit_serial_field")
            try await app.press("virtual_display_edit_save_only_button")
            config = try await readSaved(name, phase: "reassignment") { $0.serialNum == plan.target && !$0.restoreOnLogin }
            try await app.waitGone("edit_virtual_display_form")
            try await select(config)
            // Save the preference while the edited display is still offline.
            // WindowServer may report it online before the enable transaction is settled.
            try allocation(except: config.id).requireFree(config.serialNum)
            if restore {
                try await app.enableLoginRestore(for: name)
                config = try await readSaved(name, phase: "restore_preference") { $0.serialNum == plan.target && $0.restoreOnLogin }
            }
            let toggle = try await app.node("home_virtual_display_toggle_button", actionable: true)
            try allocation(except: config.id).requireFree(config.serialNum)
            try app.press(toggle)
            record("created_offline_reassigned")
        }
        try await online(config)
        try await select(config)
        return config
    }

    func single() async throws {
        let first = try await create(1, restore: true)
        record("display_online")
        let original = try await LiveMode(online(first))
        let reverted = try await trial(first, original: original, keep: false)
        guard reverted == first else { throw AcceptanceFailure(.failed, "trial_did_not_revert") }
        record("trial_reverted")
        let saved = try await trial(first, original: original, keep: true)
        let mode = try await LiveMode(online(saved))
        guard saved.id == first.id, saved.restoreOnLogin, saved != first else {
            throw AcceptanceFailure(.failed, "trial_not_saved")
        }
        record("trial_confirmed")
        guard await app.exitApplication() else { throw AcceptanceFailure(.failed, "restart_exit_failed") }
        try await waitOffline()
        try await app.waitForHelpers()
        try await app.launch {
            guard try self.configurations() == [saved] else { throw AcceptanceFailure(.failed, "wrong_restart_inputs") }
            try self.allocation(except: saved.id).requireFree(saved.serialNum)
        }
        let restored = try await LiveMode(online(saved))
        guard restored == mode, try configurations() == [saved] else { throw AcceptanceFailure(.failed, "restore_mismatch") }
        try await select(saved)
        record("restart_restored")
    }

    private func trial(_ config: VirtualDisplayConfig, original: LiveMode,
                       keep: Bool) async throws -> VirtualDisplayConfig {
        try await openEditor(config)
        try await app.press("studio_orientation_button")
        _ = try await online(config)
        try await app.press("virtual_display_edit_save_and_rebuild_button")
        let target = try await app.node("studio_trial_target")
        guard target.text == config.displayName else { throw AcceptanceFailure(.failed, "wrong_trial_target") }
        let applied = try await LiveMode(online(config))
        guard applied.width == original.height, applied.height == original.width, applied != original else {
            throw AcceptanceFailure(.failed, "trial_mode_not_applied")
        }
        try await app.press(keep ? "safety_net_keep_button" : "safety_net_revert_button")
        try await app.waitGone("studio_safety_net_overlay")
        let expected = keep ? applied : original
        try await observe("trial_mode_readback", timeout: .seconds(20)) {
            try self.app.checkRunning()
            guard let id = try self.liveID(config), try LiveMode(id) == expected,
                  self.app.lookup("home_virtual_display_toggle_button")?.enabled == true else { return nil }
            return ()
        } as Void
        return try await readSaved(config.displayName, phase: keep ? "confirm" : "revert") { keep ? $0 != config : $0 == config }
    }

    func pair() async throws -> [VirtualDisplayConfig] {
        let first = try await create(1)
        let second = try await create(2)
        let a = try await online(first)
        let b = try await online(second)
        guard a != b, CGDisplayBounds(a).intersection(CGDisplayBounds(b)).isEmpty else {
            throw AcceptanceFailure(.failed, "duplicate_or_overlapping_outputs")
        }
        record("two_displays")
        return [first, second]
    }

    /// Exercise the off switch only after observing both temporary displays and the user's original output.
    func dual() async throws {
        let pair = try await pair()
        let first = pair[0], second = pair[1]
        let peer = try await online(first)
        try await select(second)
        try await app.toggleFromMenu(named: second.displayName)
        try await observe("selected_display_offline") {
            try self.app.checkRunning()
            guard try self.liveID(first) == peer else { throw AcceptanceFailure(.failed, "other_display_changed") }
            guard try !self.safeOutputs().outputs.contains(where: { $0.serial == second.serialNum }) else {
                if self.app.lookup("studio_removal_warning") != nil {
                    throw AcceptanceFailure(.blocked, "unexpected_last_screen_warning")
                }
                return nil
            }
            return ()
        } as Void
        record("disabled")
        try await app.press("menu_bar_open_main_window_button")
        try await select(second)
        let toggle = try await app.node("home_virtual_display_toggle_button", actionable: true)
        guard toggle.text == "Off" else { throw AcceptanceFailure(.failed, "menu_target_mismatch") }
        record("menu_target")
        try allocation(except: second.id).requireFree(second.serialNum)
        try app.press(toggle)
        try await online(second)
        guard try liveID(first) == peer else { throw AcceptanceFailure(.failed, "other_display_changed") }
        record("enabled")
    }
}
