import AppKit
import ApplicationServices

/// Resolve controls in the launched application. A menu extra must also win the system hit test.
@MainActor
extension AXUIElement {
    func attribute(_ name: String) -> CFTypeRef? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(self, name as CFString, &value) == .success else { return nil }
        return value
    }

    func bounds() throws -> CGRect {
        guard let position = attribute(kAXPositionAttribute), CFGetTypeID(position) == AXValueGetTypeID(),
              let size = attribute(kAXSizeAttribute), CFGetTypeID(size) == AXValueGetTypeID() else {
            throw AcceptanceFailure(.unknown, "control_bounds_missing")
        }
        var result = CGRect.zero
        guard AXValueGetValue(position as! AXValue, .cgPoint, &result.origin),
              AXValueGetValue(size as! AXValue, .cgSize, &result.size), !result.isEmpty else {
            throw AcceptanceFailure(.unknown, "control_bounds_invalid")
        }
        return result
    }

    var windows: [AXUIElement] { attribute(kAXWindowsAttribute) as? [AXUIElement] ?? [] }
    var children: [AXUIElement] { attribute(kAXChildrenAttribute) as? [AXUIElement] ?? [] }
    var text: String? {
        (attribute(kAXValueAttribute) as? String) ?? (attribute(kAXTitleAttribute) as? String)
            ?? (attribute(kAXDescriptionAttribute) as? String)
    }
    var enabled: Bool { (attribute(kAXEnabledAttribute) as? Bool) == true }

    func find(depth: Int = 24, _ predicate: (AXUIElement) -> Bool) -> AXUIElement? {
        if predicate(self) { return self }
        guard depth > 0 else { return nil }
        for child in children {
            if let found = child.find(depth: depth - 1, predicate) { return found }
        }
        return nil
    }

    func match(_ id: String) -> AXUIElement? {
        find { ($0.attribute(kAXIdentifierAttribute) as? String) == id }
    }

    func child(_ name: String) -> AXUIElement? {
        guard let value = attribute(name), CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return (value as! AXUIElement)
    }
}

@MainActor
extension CandidateProcess {
    func checkRunning() throws {
        guard process?.isRunning == true else { throw AcceptanceFailure(.failed, "candidate_terminated") }
        guard AXIsProcessTrusted() else { throw AcceptanceFailure(.blocked, "accessibility_denied") }
        if CaptureConsent.pending(in: ax) { throw AcceptanceFailure(.blocked, "system_confirmation_required") }
    }

    func lookup(_ id: String) -> AXUIElement? {
        let element = ax
        for window in element.windows {
            if let found = window.match(id) { return found }
        }
        // The full specifications menu and status popover can be separate AX children.
        return element.match(id)
    }

    @discardableResult
    func node(_ id: String, actionable: Bool = false) async throws -> AXUIElement {
        try await observe("control_\(id)") {
            try self.checkRunning()
            guard let element = self.lookup(id), !actionable || element.enabled else { return nil }
            try self.verify(element)
            return element
        }
    }

    func waitGone(_ id: String) async throws {
        try await observe("close_\(id)") {
            try self.checkRunning()
            guard self.lookup(id) == nil, let root = self.lookup("detail_home") else { return nil }
            try self.verify(root)
            return ()
        } as Void
    }

    func press(_ element: AXUIElement) throws {
        try Task.checkCancellation()
        try verify(element)
        guard element.enabled, AXUIElementPerformAction(element, kAXPressAction as CFString) == .success else {
            throw AcceptanceFailure(.unknown, "control_press_failed")
        }
    }

    func press(_ id: String) async throws {
        try await press(node(id, actionable: true))
    }

    func assign(_ text: String, to id: String) async throws {
        let field = try await node(id, actionable: true)
        // Changing AXValue alone updates the displayed text but need not send
        // AppKit's field-editor change to the SwiftUI binding.
        guard AXUIElementSetAttributeValue(field, kAXFocusedAttribute as CFString, kCFBooleanTrue) == .success else {
            throw AcceptanceFailure(.unknown, "field_focus_failed")
        }
        let length: Int = try await observe("focus_\(id)") {
            try self.verify(field)
            guard field.attribute(kAXFocusedAttribute) as? Bool == true else { return nil }
            return field.text?.utf16.count
        }
        var range = CFRange(location: 0, length: length)
        guard let selection = AXValueCreate(.cfRange, &range),
              AXUIElementSetAttributeValue(field, kAXSelectedTextRangeAttribute as CFString, selection) == .success,
              AXUIElementSetAttributeValue(field, kAXSelectedTextAttribute as CFString, text as CFString) == .success else {
            throw AcceptanceFailure(.unknown, "field_edit_failed")
        }
        try await observe("field_\(id)") { field.text == text ? () : nil } as Void
        let next = try await node("studio_target_width", actionable: true)
        guard AXUIElementSetAttributeValue(next, kAXFocusedAttribute as CFString, kCFBooleanTrue) == .success else {
            throw AcceptanceFailure(.unknown, "field_commit_failed")
        }
        try await observe("committed_\(id)") {
            try self.verify(field)
            return next.attribute(kAXFocusedAttribute) as? Bool == true && field.text == text ? () : nil
        } as Void
    }

    func enableLoginRestore(for name: String) async throws {
        try await press("home_virtual_display_more_button")
        let edit = try await node("virtual_display_edit_button")
        // AppKit bridges this SwiftUI Toggle to an unlabelled AX identifier.
        // Scope its English title to the verified display's specifications menu.
        guard lookup("studio_selected_display_title")?.text == name,
              let menu = edit.child(kAXParentAttribute),
              let toggle = menu.children.first(where: {
                  $0.attribute(kAXRoleAttribute) as? String == kAXMenuItemRole &&
                      $0.attribute(kAXTitleAttribute) as? String == "Auto-Restore on Login"
              }), (toggle.attribute(kAXMenuItemMarkCharAttribute) as? String ?? "").isEmpty else {
            throw AcceptanceFailure(.failed, "unexpected_login_action")
        }
        try press(toggle)
    }

    func showMenuPanel() async throws {
        if lookup("menu_bar_quick_actions_panel") != nil { return }
        // On small desktops a long foreground menu can push the extra out of
        // the menu bar and the AX tree. A key window lets this runner present
        // its own short menu without changing any menus in the app under test.
        let menu = NSMenu()
        menu.setSubmenu(NSMenu(), for: menu.addItem(withTitle: "Test", action: nil, keyEquivalent: ""))
        NSApp.mainMenu = menu
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 240, height: 1),
                              styleMask: .titled, backing: .buffered, defer: false)
        window.title = "VoidDisplay · Menu Bar Test"
        window.center()
        window.makeKeyAndOrderFront(nil)
        NSApp.activate()
        defer { window.orderOut(nil) }

        // SwiftUI's .window status item acknowledges AXPress even when it does
        // not open. The menu bar is hosted by the system, so clicks sent to
        // the app's own event queue cannot reach it. Resolve the status item
        // and recheck the system hit and owner immediately before clicking.
        let (item, point): (AXUIElement, CGPoint) = try await observe("status_item") {
            try self.checkRunning()
            guard let extras = self.ax.child(kAXExtrasMenuBarAttribute) else { return nil }
            let items = extras.children.filter { ($0.attribute(kAXRoleAttribute) as? String) == kAXMenuBarItemRole }
            guard items.count == 1, let item = items.first, item.enabled else { return nil }
            let frame = try item.bounds()
            var hit: AXUIElement?
            guard AXUIElementCopyElementAtPosition(AXUIElementCreateSystemWide(), Float(frame.midX), Float(frame.midY),
                                                   &hit) == .success, hit == item else { return nil }
            return (item, CGPoint(x: frame.midX, y: frame.midY))
        }
        guard let down = CGEvent(mouseEventSource: nil, mouseType: .leftMouseDown, mouseCursorPosition: point, mouseButton: .left),
              let up = CGEvent(mouseEventSource: nil, mouseType: .leftMouseUp, mouseCursorPosition: point, mouseButton: .left)
        else { throw AcceptanceFailure(.blocked, "status_item_input_unavailable") }
        try Task.checkCancellation()
        try verify(item)
        var hit: AXUIElement?
        guard NSEvent.pressedMouseButtons == 0,
              AXUIElementCopyElementAtPosition(AXUIElementCreateSystemWide(), Float(point.x), Float(point.y),
                                               &hit) == .success, hit == item else {
            throw AcceptanceFailure(.blocked, "status_item_not_hittable")
        }
        for event in [down, up] {
            event.setIntegerValueField(.mouseEventClickState, value: 1)
            event.post(tap: .cgSessionEventTap)
        }
        try await node("menu_bar_quick_actions_panel")
    }

    func toggleFromMenu(named name: String) async throws {
        try await showMenuPanel()
        let toggle: AXUIElement = try await observe("menu_target") {
            try self.checkRunning()
            let row = self.lookup("menu_bar_quick_actions_panel")?.find { candidate in
                candidate.attribute(kAXIdentifierAttribute) as? String == "menu_bar_virtual_display_row" &&
                    candidate.find { $0.text?.hasPrefix(name + ",") == true } != nil
            }
            guard let button = row?.match("menu_bar_virtual_display_toggle_button"), button.enabled else { return nil }
            return button
        }
        try press(toggle)
    }
}

/// Inspect only consent surfaces. Never dismiss a system sheet or infer permission denial from a timeout.
enum CaptureConsent {
    static func matches(_ text: String, ownSheet: Bool) -> Bool {
        let lower = text.lowercased()
        guard ownSheet || lower.contains("voiddisplay") || lower.contains("desktopacceptance") else { return false }
        return ["screen recording", "screen capture", "access your screen", "screen & system audio",
                "screen and system audio", "屏幕录制", "录制屏幕", "录屏", "访问你的屏幕", "屏幕与系统音频"]
            .contains(where: lower.contains)
    }

    @MainActor static func pending(in app: AXUIElement) -> Bool {
        func containsPrompt(_ root: AXUIElement, ownSheet: Bool) -> Bool {
            var fragments = [String]()
            _ = root.find(depth: 6) { child in
                if let text = child.text { fragments.append(text) }
                return false
            }
            return matches(fragments.joined(separator: " "), ownSheet: ownSheet)
        }
        for window in app.windows {
            if let sheet = window.children.first(where: { $0.attribute(kAXRoleAttribute) as? String == kAXSheetRole }),
               containsPrompt(sheet, ownSheet: true) { return true }
        }
        guard let front = NSWorkspace.shared.frontmostApplication, let identifier = front.bundleIdentifier,
              identifier.hasPrefix("com.apple."),
              ["notificationcenter", "securityagent", "screencapture", "replaykit", "privacy"].contains(
                where: identifier.lowercased().contains
              ) else { return false }
        let owner = AXUIElementCreateApplication(front.processIdentifier)
        return owner.windows.contains { containsPrompt($0, ownSheet: false) }
    }
}
