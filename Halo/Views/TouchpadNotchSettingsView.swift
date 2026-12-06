import AppKit
import SwiftUI

struct TouchpadNotchSettingsView: View {
    @ObservedObject private var service = TouchpadNotchService.shared
    @ObservedObject private var ci = HaloCustomCIRuntimeStore.shared
    @ObservedObject private var access = HaloFeatureAccess.shared

    var body: some View {
        Section("Touchpad Notch") {
            Text("Use your saved touchpad spot to open Halo or control media and volume.")
            if HaloDistribution.current == .appStore {
                Text("System-wide touchpad spots are available in Halo’s direct-download edition.")
            } else {
                Toggle("Enable Touchpad Notch", isOn: $service.settings.enabled)
                Text(service.status).font(.caption).foregroundStyle(.secondary)
                if service.settings.enabled {
                    spotControls
                    Picker("Spot control", selection: Binding(
                        get: {
                            if service.settings.usesQuickGestures {
                                if service.settings.destination == .previousTrack { return .nextTrack }
                                if service.settings.destination == .volumeDown { return .volumeUp }
                            }
                            return service.settings.destination
                        }, set: { service.settings.destination = $0 })) {
                        ForEach(TouchpadNotchSettings.Destination.allCases.filter {
                            !service.settings.usesQuickGestures || ($0 != .previousTrack && $0 != .volumeDown)
                        }, id: \.self) { action in
                            Text(service.settings.usesQuickGestures && action == .nextTrack ? "Track skipping (swipe)"
                                 : service.settings.usesQuickGestures && action == .volumeUp ? "Volume (slide)" : action.title).tag(action)
                        }
                    }
                    if service.settings.destination == .touchpadCI { ciControls }
                    if !service.settings.destination.togglesSurface {
                        Toggle("Use taps and slides", isOn: Binding(
                            get: { service.settings.usesQuickGestures },
                            set: { service.settings.quickGestures = $0 }))
                        if service.settings.usesQuickGestures {
                            Text(service.settings.destination == .playPause || service.settings.destination == .mute
                                 ? "Tap and release your saved spot to activate. Long presses are ignored."
                                 : service.settings.destination == .nextTrack || service.settings.destination == .previousTrack
                                 ? "Start at your saved spot. Swipe right for next track, left for previous. Lift to skip again."
                                 : "Start at your saved spot. Slide up to raise volume, down to lower it. Keep sliding for more steps.")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        Button("Test selected action") { service.testQuickAction() }
                        Text("Test runs the action without a touchpad gesture. If it works, check the saved spot and required pressure below. Mute controls audio output.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    if service.settings.destination.togglesSurface || !service.settings.usesQuickGestures {
                        duration(service.settings.destination.togglesSurface ? "Hold to open" : "Hold to activate", value: $service.settings.openHold)
                        if service.settings.destination.togglesSurface {
                            duration("Hold to close", value: $service.settings.closeHold)
                        }
                    }
                    LabeledContent("Required pressure") {
                        Slider(value: $service.settings.minimumPressure, in: 0...1, step: 0.05)
                        Text(service.settings.minimumPressure == 0 ? "Any" : "\(Int(service.settings.minimumPressure * 100))%")
                            .monospacedDigit().frame(width: 48)
                    }
                    Text(service.inputHint).font(.caption).foregroundStyle(.secondary)
                    ProgressView(value: service.pressure ?? 0)
                        .tint((service.pressure ?? 0) >= service.settings.minimumPressure ? .green : .accentColor)
                        .accessibilityLabel("Live touchpad pressure")
                    LabeledContent("Live pressure", value: service.pressure.map { "\(Int($0 * 100))%" } ?? "No finger detected")
                    HStack {
                        Button(service.learningPressure ? "Recording pressure…" : "Record pressure") { service.learnPressure() }
                            .disabled(!service.inputAvailable || !service.settings.hasSpot || service.recording || service.learningPressure)
                        if service.learningPressure {
                            ProgressView(value: service.pressureLearningProgress).frame(width: 100)
                            Text(String(format: "Hold steady · %.1f s", max(0, TouchpadPressureLearner.holdDuration * (1 - service.pressureLearningProgress))))
                                .font(.caption).monospacedDigit()
                            Button("Cancel") { service.cancelPressureLearning() }
                        }
                    }
                    Text("Uses the saved touchpad’s force sensor, even outside Halo. Click Record pressure, press the saved spot at your preferred firmness, then hold steady for three seconds. Two haptic taps confirm it is saved. Changing pressure or lifting restarts the hold. Fine-tune the threshold above. Readings are smoothed to reduce jitter. Use Any for touch-only activation. Trackpads without force readings cannot activate a nonzero threshold.")
                        .font(.caption).foregroundStyle(.secondary)
                    Toggle("Haptic feedback for saved spots and actions", isOn: $service.settings.haptics)
                    Text("Haptics require a compatible Force Touch trackpad. The spot does not block normal pointer movement or clicks; multi-finger gestures do not activate it.")
                        .font(.caption).foregroundStyle(.secondary)
                    Button("Retry touchpad connection") { service.sync() }
                }
            }
        }
        .onDisappear { service.cancelRecording(); service.cancelPressureLearning() }
    }

    private var spotControls: some View {
        VStack(alignment: .leading, spacing: 10) {
            GeometryReader { geometry in
                ZStack(alignment: .topLeading) {
                    RoundedRectangle(cornerRadius: 14).fill(Color.secondary.opacity(0.1))
                    RoundedRectangle(cornerRadius: 14).stroke(Color.secondary.opacity(0.3))
                    if service.settings.hasSpot || service.recording {
                        let x = service.recording ? service.liveX : service.settings.x
                        let y = service.recording ? service.liveY : service.settings.y
                        Ellipse().fill(Color.accentColor.opacity(0.25))
                            .frame(width: geometry.size.width * service.settings.radius * 2,
                                   height: geometry.size.height * service.settings.radius * 2)
                            .overlay(Image(systemName: "hand.point.up.fill").foregroundStyle(Color.accentColor))
                            .position(x: x * geometry.size.width, y: (1 - y) * geometry.size.height)
                    }
                }.clipped()
            }.frame(width: 320, height: 180)
                .accessibilityLabel(service.settings.hasSpot ? "Saved touchpad spot" : "No touchpad spot saved")
            HStack {
                Button(service.recording ? "Recording…" : service.settings.hasSpot ? "Record a new spot" : "Record spot") { service.recordSpot() }
                    .disabled(service.recording || !service.inputAvailable)
                if service.recording { Button("Cancel") { service.cancelRecording() } }
            }
            Text("Click Record, lift your hand, then hold one finger still at the desired physical spot for one second. Recording ends after 15 seconds. The saved spot belongs to that touchpad.")
                .font(.caption).foregroundStyle(.secondary)
            LabeledContent("Spot size") {
                Slider(value: $service.settings.radius, in: 0.02...0.25, step: 0.01)
                Text("\(Int(service.settings.radius * 200))% wide").monospacedDigit()
            }
        }
    }

    @ViewBuilder private var ciControls: some View {
        if !access.allows(.customCI) {
            Text("Touchpad CI requires Halo Full.").foregroundStyle(.secondary)
        } else {
            Button(ci.package(id: TouchpadNotchService.packageID) == nil ? "Install Touchpad CI" : "Update Touchpad CI") { service.installCI() }
            if ci.package(id: TouchpadNotchService.packageID) != nil {
                Toggle("Enable Touchpad CI", isOn: Binding(get: { ci.isEnabled(TouchpadNotchService.packageID) }, set: { ci.setEnabled($0, packageID: TouchpadNotchService.packageID) }))
                ForEach(["Media.ReadState", "Media.Control"], id: \.self) { permission in
                    Toggle(permission == "Media.Control" ? "Allow media controls" : "Allow media information", isOn: Binding(
                        get: { ci.grantedPermissions(TouchpadNotchService.packageID).contains(permission) },
                        set: { ci.setPermission(permission, granted: $0, packageID: TouchpadNotchService.packageID) }))
                }
            }
            Text("Media controls use the normal Custom CI permission and priority system. Custom CI must be enabled in Context Notch Interface settings.")
                .font(.caption).foregroundStyle(.secondary)
            if let error = ci.errorMessage { Text(error).foregroundStyle(.red) }
        }
    }

    private func duration(_ title: String, value: Binding<Double>) -> some View {
        LabeledContent(title) {
            Slider(value: value, in: 0.1...5, step: 0.1)
            Text(String(format: "%.1f s", value.wrappedValue)).monospacedDigit().frame(width: 48)
        }
    }
}

enum NotchTemporaryHideBinding: String, CaseIterable {
    case doubleClick = "Double-click or double-tap"
    case middleClick = "Middle-click"
    case forceClick = "Force click"
    case swipe = "Swipe"
    case pinch = "Pinch"
    case rotate = "Rotate"
    case shortcutH = "Control–Option–Command–H"
    case shortcutJ = "Control–Option–Command–J"
    case shortcutK = "Control–Option–Command–K"

    static let shortcuts: [Self] = [.shortcutH, .shortcutJ, .shortcutK]
    var preferenceKey: String { "HaloTemporaryHide." + rawValue }
    var defaultRoles: Int { self == .shortcutH ? 3 : 0 }
    var roles: Int { UserDefaults.standard.object(forKey: preferenceKey) as? Int ?? defaultRoles }

    init?(event: NSEvent) {
        switch event.type {
        case .leftMouseUp where event.clickCount == 2: self = .doubleClick
        case .otherMouseUp where event.buttonNumber == 2: self = .middleClick
        case .pressure where event.stage == 2: self = .forceClick
        case .swipe where event.deltaX != 0 || event.deltaY != 0: self = .swipe
        case .magnify where abs(event.magnification) >= 0.015: self = .pinch
        case .rotate where abs(event.rotation) >= 2: self = .rotate
        default: return nil
        }
    }
}

struct NotchTemporaryHideSettings: View {
    @AppStorage("HaloTemporaryHideSeconds") private var seconds = 8.0

    var body: some View {
        Section("Temporarily hide Halo") {
            Text("Use a hide input over the open notch to reach the menu bar. Restore shortcuts work anywhere.")
                .foregroundStyle(.secondary)
            HStack {
                Text("Restore delay")
                Spacer()
                Text("\(Int(seconds)) seconds")
                    .monospacedDigit()
                Stepper("Restore delay", value: $seconds, in: 1...120)
                    .labelsHidden()
                    .fixedSize()
            }
            ForEach(NotchTemporaryHideBinding.allCases, id: \.self) { binding in
                NotchTemporaryHideBindingRow(binding: binding)
            }
        }
    }
}

private struct NotchTemporaryHideBindingRow: View {
    let binding: NotchTemporaryHideBinding
    @AppStorage private var roles: Int

    init(binding: NotchTemporaryHideBinding) {
        self.binding = binding
        _roles = AppStorage(wrappedValue: binding.defaultRoles, binding.preferenceKey)
    }

    var body: some View {
        if NotchTemporaryHideBinding.shortcuts.contains(binding) {
            Picker(binding.rawValue, selection: $roles) {
                Text("Off").tag(0)
                Text("Hide").tag(1)
                Text("Restore").tag(2)
                Text("Hide and restore").tag(3)
            }
        } else {
            Toggle(binding.rawValue, isOn: Binding(
                get: { roles == 1 },
                set: { roles = $0 ? 1 : 0 }
            ))
        }
    }
}
