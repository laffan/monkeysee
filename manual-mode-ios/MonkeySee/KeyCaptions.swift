import GameController
import SwiftUI
import UIKit

/// Listens to a hardware keyboard (iPad keyboard, Magic Keyboard,
/// Bluetooth) while the editor is open and reports the keys the way the
/// Mac app's overlay and agent mode's HUD show them: shortcuts (any key
/// with ⌘, ⌃ or ⌥), keys such as ↩ ⇥ esc ⌫ and the arrows, and a modifier
/// tapped on its own, spelled out ("Shift", then "Shift × 2" for quick
/// repeats). Plain typing isn't reported.
///
/// It reads the keyboard through GameController, which sees the keys
/// whatever has focus on screen. Shortcuts iPadOS keeps for itself (⌘H,
/// ⌘Tab, ⌘Space and the like) never reach the app.
final class KeyListener: ObservableObject {
    @Published private(set) var keyboardConnected = false
    /// Called on the main queue with the caps and the repeat count (0, or
    /// 2 and up for a modifier tapped again).
    var onKeys: (([String], Int) -> Void)?
    /// While true, keys are ignored (for example while typing in a field).
    var paused = false

    private enum Modifier: CaseIterable {
        case control, option, shift, command

        var symbol: String {
            switch self {
            case .control: return "⌃"
            case .option: return "⌥"
            case .shift: return "⇧"
            case .command: return "⌘"
            }
        }

        var name: String {
            switch self {
            case .control: return "Control"
            case .option: return "Option"
            case .shift: return "Shift"
            case .command: return "Command"
            }
        }
    }

    /// HID usages of the modifier keys, left and right.
    private static let modifiers: [Int: Modifier] = [
        0xE0: .control, 0xE4: .control,
        0xE1: .shift, 0xE5: .shift,
        0xE2: .option, 0xE6: .option,
        0xE3: .command, 0xE7: .command,
    ]

    /// Keys shown with or without a modifier, as the Mac app labels them.
    private static let special: [Int: String] = {
        var map: [Int: String] = [
            0x28: "↩", 0x58: "↩", 0x2B: "⇥", 0x2C: "space", 0x2A: "⌫", 0x4C: "⌦", 0x29: "esc",
            0x50: "←", 0x4F: "→", 0x51: "↓", 0x52: "↑",
            0x4B: "⇞", 0x4E: "⇟", 0x4A: "↖", 0x4D: "↘",
        ]
        for i in 0..<12 { map[0x3A + i] = "F\(i + 1)" }
        return map
    }()

    /// The other keys, as on a US keyboard, shown only with ⌘, ⌃ or ⌥.
    private static let characters: [Int: String] = {
        var map: [Int: String] = [:]
        for (i, letter) in "abcdefghijklmnopqrstuvwxyz".enumerated() { map[0x04 + i] = String(letter) }
        for (i, digit) in "1234567890".enumerated() { map[0x1E + i] = String(digit) }
        let punctuation: [Int: String] = [
            0x2D: "-", 0x2E: "=", 0x2F: "[", 0x30: "]", 0x31: "\\", 0x33: ";",
            0x34: "'", 0x35: "`", 0x36: ",", 0x37: ".", 0x38: "/",
        ]
        map.merge(punctuation) { a, _ in a }
        return map
    }()

    private static let tapMaxSeconds: TimeInterval = 0.6
    private static let repeatGapSeconds: TimeInterval = 0.7

    private var heldModifierKeys: Set<Int> = []
    private var pendingModifier: (modifier: Modifier, at: Date)?
    private var lastTap: (modifier: Modifier, at: Date, count: Int)?
    private var tokens: [NSObjectProtocol] = []

    init() {
        tokens = [Notification.Name.GCKeyboardDidConnect, .GCKeyboardDidDisconnect].map { name in
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                self?.attach()
            }
        }
        attach()
    }

    deinit {
        for token in tokens { NotificationCenter.default.removeObserver(token) }
        GCKeyboard.coalesced?.keyboardInput?.keyChangedHandler = nil
    }

    private func attach() {
        let keyboard = GCKeyboard.coalesced
        keyboardConnected = keyboard != nil
        heldModifierKeys = []
        pendingModifier = nil
        keyboard?.keyboardInput?.keyChangedHandler = { [weak self] _, _, keyCode, pressed in
            let usage = keyCode.rawValue
            if Thread.isMainThread {
                self?.handle(usage, pressed: pressed)
            } else {
                DispatchQueue.main.async { self?.handle(usage, pressed: pressed) }
            }
        }
    }

    private var heldModifiers: Set<Modifier> {
        Set(heldModifierKeys.compactMap { Self.modifiers[$0] })
    }

    private func handle(_ usage: Int, pressed: Bool) {
        if let modifier = Self.modifiers[usage] {
            if pressed {
                heldModifierKeys.insert(usage)
                // Only a modifier pressed on its own can become a tap.
                pendingModifier = heldModifiers == [modifier] ? (modifier, Date()) : nil
            } else {
                heldModifierKeys.remove(usage)
                released(modifier)
            }
            return
        }
        guard pressed else { return }
        pendingModifier = nil
        lastTap = nil

        let held = heldModifiers
        let shortcut = held.contains(.command) || held.contains(.control) || held.contains(.option)
        let key: String
        if let label = Self.special[usage] {
            if usage == 0x2C && !shortcut { return }   // space is typing
            key = label
        } else {
            guard shortcut, let character = Self.characters[usage] else { return }
            key = character.uppercased()
        }
        let caps = Modifier.allCases.filter { held.contains($0) }.map(\.symbol) + [key]
        emit(caps, count: 0)
    }

    private func released(_ modifier: Modifier) {
        guard let pending = pendingModifier, pending.modifier == modifier, heldModifiers.isEmpty else {
            pendingModifier = nil
            return
        }
        pendingModifier = nil
        let now = Date()
        guard now.timeIntervalSince(pending.at) <= Self.tapMaxSeconds else { return }
        var count = 1
        if let last = lastTap, last.modifier == modifier, now.timeIntervalSince(last.at) <= Self.repeatGapSeconds {
            count = last.count + 1
        }
        lastTap = (modifier, now, count)
        emit([modifier.name], count: count > 1 ? count : 0)
    }

    private func emit(_ caps: [String], count: Int) {
        guard !paused else { return }
        onKeys?(caps, count)
    }
}

/// The pill the keys are shown in: the same sizes, colours and layout as
/// agent mode's `.hud` and the Mac app's overlay, in points. The editor
/// shows it over the player, and the export draws it into the clip.
struct KeyCaptionPill: View {
    let caps: [String]
    var count: Int = 0

    /// Points between the bottom of the screen and the bottom of the pill.
    static let bottomInset: CGFloat = 48
    /// Room around the pill in the exported image, for its shadow.
    static let renderPadding: CGFloat = 32

    var body: some View {
        HStack(spacing: 14) {
            HStack(spacing: 6) {
                ForEach(Array(caps.enumerated()), id: \.offset) { _, cap in
                    KeyCapLabel(text: cap)
                }
            }
            if count > 1 {
                Text("× \(count)")
                    .font(.system(size: 20, weight: .semibold))
                    .opacity(0.85)
                    .frame(minWidth: 48, alignment: .leading)
            }
        }
        .foregroundStyle(.white)
        .padding(.vertical, 12)
        .padding(.horizontal, 18)
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(Color(red: 22 / 255, green: 22 / 255, blue: 28 / 255).opacity(0.86))
        )
        .shadow(color: .black.opacity(0.28), radius: 20, x: 0, y: 12)
    }

    /// The pill with `renderPadding` around it, at `scale` pixels per point.
    @MainActor
    static func image(caps: [String], count: Int, scale: CGFloat) -> CGImage? {
        let renderer = ImageRenderer(content: KeyCaptionPill(caps: caps, count: count).padding(renderPadding))
        renderer.scale = scale
        return renderer.cgImage
    }
}

/// One key in the pill.
struct KeyCapLabel: View {
    let text: String

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 9, style: .continuous)
        Text(text)
            .font(.system(size: 20, weight: .semibold))
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, 10)
            .frame(minWidth: 34, minHeight: 38, maxHeight: 38)
            .background(shape.fill(Color.white.opacity(0.12)))
            // The 2px darker lip along the bottom.
            .overlay(
                shape.fill(Color.black.opacity(0.35))
                    .mask(VStack(spacing: 0) { Spacer(minLength: 0); Rectangle().frame(height: 2) })
            )
            .overlay(shape.strokeBorder(Color.white.opacity(0.14), lineWidth: 1))
    }
}

/// Picks keys by tapping, for a device without a keyboard or to change
/// the keys of a caption.
struct KeyEntrySheet: View {
    let title: String
    var onDone: ([String]) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var modifiers: Set<String>
    @State private var key: String

    private static let modifierSymbols = ["⌃", "⌥", "⇧", "⌘"]
    private static let modifierNames = ["⌃": "Control", "⌥": "Option", "⇧": "Shift", "⌘": "Command"]
    private static let quickKeys = ["↩", "⇥", "esc", "⌫", "space", "←", "→", "↑", "↓"]

    init(title: String, initial: [String], onDone: @escaping ([String]) -> Void) {
        self.title = title
        self.onDone = onDone
        let mods = initial.filter { Self.modifierSymbols.contains($0) }
        var key = initial.last(where: { !Self.modifierSymbols.contains($0) }) ?? ""
        var modifierSet = Set(mods)
        // A modifier tapped on its own is spelled out; show it as that modifier.
        if mods.isEmpty, let symbol = Self.modifierNames.first(where: { $0.value == key })?.key {
            modifierSet = [symbol]
            key = ""
        }
        _modifiers = State(initialValue: modifierSet)
        _key = State(initialValue: key)
    }

    private var caps: [String] {
        let mods = Self.modifierSymbols.filter { modifiers.contains($0) }
        let trimmed = key.trimmingCharacters(in: .whitespaces)
        if trimmed.isEmpty {
            // One modifier alone reads as a tap of it, like the overlay.
            if mods.count == 1, let name = Self.modifierNames[mods[0]] { return [name] }
            return []
        }
        return mods + [trimmed.count == 1 ? trimmed.uppercased() : trimmed]
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Modifiers") {
                    HStack {
                        ForEach(Self.modifierSymbols, id: \.self) { symbol in
                            let on = modifiers.contains(symbol)
                            Button {
                                if on { modifiers.remove(symbol) } else { modifiers.insert(symbol) }
                            } label: {
                                Text(symbol)
                                    .font(.title3.weight(.semibold))
                                    .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.bordered)
                            .tint(on ? .accentColor : .secondary)
                            .accessibilityLabel(Self.modifierNames[symbol] ?? symbol)
                            .accessibilityAddTraits(on ? .isSelected : [])
                        }
                    }
                }
                Section("Key") {
                    TextField("A letter, or a key like esc", text: $key)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack {
                            ForEach(Self.quickKeys, id: \.self) { quick in
                                Button(quick) { key = quick }
                                    .buttonStyle(.bordered)
                            }
                        }
                    }
                }
                Section {
                    HStack {
                        Spacer()
                        if caps.isEmpty {
                            Text("Pick a modifier or type a key.").foregroundStyle(.secondary)
                        } else {
                            KeyCaptionPill(caps: caps).scaleEffect(0.8)
                        }
                        Spacer()
                    }
                    .listRowBackground(Color.clear)
                }
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") {
                        onDone(caps)
                        dismiss()
                    }
                    .disabled(caps.isEmpty)
                }
            }
        }
        .presentationDetents([.medium, .large])
    }
}
