import XCTest
import AppKit
#if SWIFT_PACKAGE
@testable import HaloCore
#else
@testable import Halo
#endif

final class HaloCoreTests: XCTestCase {
    func testEmptyBubbleGroupSurvivesNormalizationUntilConfigured() {
        var settings = NotchBubbleSettings()
        settings.bubbleGroups = [NotchBubbleGroup(id: "draft-group", name: "Favorites")]

        let normalized = settings.normalized()

        XCTAssertEqual(normalized.resolvedBubbleGroups.map(\.id), ["draft-group"])
        XCTAssertTrue(normalized.resolvedBubbleGroups[0].members.isEmpty)
    }

    func testBubbleGroupReplacesItsMembersWhenOneConfiguredActivityIsActive() {
        let group = NotchBubbleGroup(
            id: "group-test",
            name: "Daily",
            members: [NotchBubbleKind.timer.rawValue, NotchBubbleKind.music.rawValue]
        )
        var settings = NotchBubbleSettings()
        settings.bubbleGroups = [group]
        let timer = NotchBubbleActivity(
            id: "timer.active",
            kind: .timer,
            sourceIdentifier: "timer",
            mode: .activeTask,
            priority: .normal,
            title: "Timer",
            subtitle: nil,
            icon: "timer",
            progress: nil,
            updatedAt: Date(),
            expiresAt: nil
        )

        let selected = NotchBubblePolicyEngine().select(
            [timer],
            settings: settings,
            surfaceExpanded: false,
            fullscreen: false,
            suppressedKinds: []
        )

        XCTAssertEqual(selected.count, 1)
        XCTAssertEqual(selected.first?.id, "group.group-test")
        XCTAssertEqual(selected.first?.members?.map(\.id), ["timer.active"])
    }

    func testExpandedBubbleGroupUsesAHorizontalContainerForItsMembers() {
        let collapsedWidth = NotchBubbleGroupMetrics.expandedWidth(baseSize: 42, memberCount: 0)
        let twoMemberWidth = NotchBubbleGroupMetrics.expandedWidth(baseSize: 42, memberCount: 2)
        let crowdedWidth = NotchBubbleGroupMetrics.expandedWidth(baseSize: 42, memberCount: 20)

        XCTAssertEqual(collapsedWidth, 42)
        XCTAssertGreaterThan(twoMemberWidth, collapsedWidth)
        XCTAssertEqual(NotchBubbleGroupMetrics.visibleMemberCount(20), 5)
        XCTAssertGreaterThan(crowdedWidth, twoMemberWidth)
    }

    func testExpandedBubbleGroupLayoutMovesCapsuleBesideTheNotch() {
        let group = NotchBubble(
            id: "group.favorites",
            kind: .group,
            size: 42,
            containerWidth: 176,
            shape: .glass,
            isPersistent: true,
            timeout: nil,
            priority: .normal
        )
        var settings = NotchBubbleSettings()
        settings.layout = .satellites
        let surface = CGRect(x: 850, y: 850, width: 300, height: 50)
        let screen = CGRect(x: 0, y: 0, width: 2000, height: 1000)

        let frame = BubbleLayoutEngine().frames(
            for: [group], around: surface, in: screen, compactHeight: 40, settings: settings
        )[group.id]

        XCTAssertEqual(frame?.width, 176)
        XCTAssertGreaterThanOrEqual(frame?.minX ?? 0, surface.maxX)
    }

    func testAppShortcutActivityCanBeGroupedByItsStableShortcutID() {
        let shortcut = NotchAppShortcut(
            bundleIdentifier: "com.example.music",
            appName: "Music App",
            applicationPath: "/Applications/Music App.app"
        )
        var settings = NotchBubbleSettings()
        settings.appShortcutsEnabled = true
        settings.appShortcuts = [shortcut]
        settings.bubbleGroups = [NotchBubbleGroup(
            id: "favorites",
            name: "Favorites",
            members: [shortcut.id, NotchBubbleKind.timer.rawValue]
        )]
        let shortcutActivity = NotchBubbleActivity(
            id: shortcut.id,
            kind: .appShortcut,
            sourceIdentifier: shortcut.bundleIdentifier,
            mode: .activeTask,
            priority: .normal,
            title: shortcut.displayTitle,
            subtitle: "Open app",
            icon: shortcut.resolvedSymbol,
            progress: nil,
            updatedAt: Date(),
            expiresAt: nil
        )

        let selected = NotchBubblePolicyEngine().select(
            [shortcutActivity],
            settings: settings,
            surfaceExpanded: false,
            fullscreen: false,
            suppressedKinds: []
        )

        XCTAssertEqual(selected.map(\.id), ["group.favorites"])
        XCTAssertEqual(selected.first?.members?.first?.id, shortcut.id)
    }

    func testDirectDistributionCapabilities() {
        let distribution = HaloDistribution.direct

        XCTAssertTrue(distribution.supportsSparkle)
        XCTAssertTrue(distribution.supportsExternalLicensing)
        XCTAssertTrue(distribution.supportsUnrestrictedFileAccess)
        XCTAssertTrue(distribution.supportsPartnerIntegrations)
    }

    func testAppStoreDistributionCapabilities() {
        let distribution = HaloDistribution.appStore

        XCTAssertFalse(distribution.supportsSparkle)
        XCTAssertFalse(distribution.supportsExternalLicensing)
        XCTAssertFalse(distribution.supportsUnrestrictedFileAccess)
        XCTAssertTrue(distribution.supportsPartnerIntegrations)
    }

    func testReadableAlbumForegroundColorMeetsContrastOnDarkSurface() {
        let album = WidgetColor(red: 0.12, green: 0.18, blue: 0.24)
        let resolved = AlbumForegroundColorResolver.readable(album, against: .black)

        XCTAssertGreaterThanOrEqual(
            AlbumForegroundColorResolver.contrast(resolved, .black),
            AlbumForegroundColorResolver.minimumContrast - 0.001
        )
    }

    func testReadableAlbumForegroundColorMeetsContrastOnLightAlbumSurface() {
        let album = WidgetColor(red: 0.92, green: 0.78, blue: 0.34)
        let resolved = AlbumForegroundColorResolver.readable(album, against: album)

        XCTAssertGreaterThanOrEqual(
            AlbumForegroundColorResolver.contrast(resolved, album),
            AlbumForegroundColorResolver.minimumContrast - 0.001
        )
    }

    func testReadableAlbumForegroundColorSoftensAlreadyReadableSaturatedColor() {
        let album = WidgetColor(red: 0.82, green: 0.16, blue: 0.92)
        let resolved = AlbumForegroundColorResolver.readable(album, against: .black)

        XCTAssertNotEqual(resolved, album)
        XCTAssertGreaterThanOrEqual(
            AlbumForegroundColorResolver.contrast(resolved, .black),
            AlbumForegroundColorResolver.minimumContrast - 0.001
        )
    }

    func testReadableAlbumForegroundColorChecksWholeBackgroundPalette() {
        let album = WidgetColor(red: 0.22, green: 0.62, blue: 0.88)
        let backgrounds = [
            WidgetColor(red: 0.08, green: 0.18, blue: 0.30),
            WidgetColor(red: 0.18, green: 0.30, blue: 0.42),
            WidgetColor(red: 0.12, green: 0.24, blue: 0.20)
        ]
        let resolved = AlbumForegroundColorResolver.readable(album, against: backgrounds)

        XCTAssertGreaterThanOrEqual(
            AlbumForegroundColorResolver.worstContrast(resolved, against: backgrounds),
            AlbumForegroundColorResolver.minimumContrast - 0.001
        )
    }

    func testAdaptiveAudioCIPaletteAssignsDistinctSemanticRoles() {
        let album = [
            WidgetColor(red: 0.14, green: 0.38, blue: 0.86),
            WidgetColor(red: 0.88, green: 0.30, blue: 0.48),
            WidgetColor(red: 0.30, green: 0.78, blue: 0.62)
        ]
        let backgrounds = [
            WidgetColor(red: 0.04, green: 0.07, blue: 0.12),
            WidgetColor(red: 0.10, green: 0.13, blue: 0.20)
        ]

        let semantic = AudioCISemanticColorResolver.resolve(album: album, backgrounds: backgrounds)

        XCTAssertNotEqual(semantic.progressFill, semantic.progressTrack)
        XCTAssertNotEqual(semantic.progressThumb, semantic.progressTrack)
        XCTAssertNotEqual(semantic.primaryText, semantic.secondaryText)
        XCTAssertFalse(semantic.visualizer.isEmpty)
    }

    func testAdaptiveAudioCIPaletteMaintainsRoleContrast() {
        let album = [
            WidgetColor(red: 0.91, green: 0.55, blue: 0.12),
            WidgetColor(red: 0.16, green: 0.56, blue: 0.88),
            WidgetColor(red: 0.80, green: 0.24, blue: 0.52)
        ]
        let backgrounds = [
            WidgetColor(red: 0.08, green: 0.07, blue: 0.05),
            WidgetColor(red: 0.13, green: 0.11, blue: 0.08)
        ]

        let semantic = AudioCISemanticColorResolver.resolve(album: album, backgrounds: backgrounds)

        XCTAssertGreaterThanOrEqual(
            AlbumForegroundColorResolver.worstContrast(semantic.primaryText, against: backgrounds),
            AlbumForegroundColorResolver.minimumContrast - 0.001
        )
        XCTAssertGreaterThanOrEqual(
            AlbumForegroundColorResolver.worstContrast(semantic.secondaryText, against: backgrounds),
            3.6 - 0.001
        )
        XCTAssertGreaterThanOrEqual(
            AlbumForegroundColorResolver.worstContrast(semantic.primaryControl, against: backgrounds),
            AlbumForegroundColorResolver.minimumContrast - 0.001
        )
    }

    func testAudioCIColorDistributionModesProduceDifferentSemanticPalettes() {
        let album = [
            WidgetColor(red: 0.18, green: 0.42, blue: 0.88),
            WidgetColor(red: 0.86, green: 0.28, blue: 0.48),
            WidgetColor(red: 0.34, green: 0.78, blue: 0.58)
        ]
        let backgrounds = [WidgetColor(red: 0.05, green: 0.07, blue: 0.11)]

        let analogous = AudioCISemanticColorResolver.resolve(
            album: album,
            backgrounds: backgrounds,
            distribution: .analogous
        )
        let complementary = AudioCISemanticColorResolver.resolve(
            album: album,
            backgrounds: backgrounds,
            distribution: .complementary
        )
        let monochromatic = AudioCISemanticColorResolver.resolve(
            album: album,
            backgrounds: backgrounds,
            distribution: .monochromatic
        )

        XCTAssertNotEqual(analogous.primaryControl, complementary.primaryControl)
        XCTAssertNotEqual(complementary.progressFill, monochromatic.progressFill)
    }

    func testEveryAudioCIColorDistributionKeepsPrimaryRolesReadable() {
        let album = [
            WidgetColor(red: 0.92, green: 0.24, blue: 0.36),
            WidgetColor(red: 0.18, green: 0.70, blue: 0.88),
            WidgetColor(red: 0.72, green: 0.62, blue: 0.16)
        ]
        let backgrounds = [
            WidgetColor(red: 0.06, green: 0.05, blue: 0.08),
            WidgetColor(red: 0.13, green: 0.10, blue: 0.16)
        ]

        for distribution in AudioCIColorDistribution.allCases {
            let semantic = AudioCISemanticColorResolver.resolve(
                album: album,
                backgrounds: backgrounds,
                distribution: distribution
            )
            XCTAssertGreaterThanOrEqual(
                AlbumForegroundColorResolver.worstContrast(semantic.primaryText, against: backgrounds),
                AlbumForegroundColorResolver.minimumContrast - 0.001,
                distribution.title
            )
            XCTAssertGreaterThanOrEqual(
                AlbumForegroundColorResolver.worstContrast(semantic.primaryControl, against: backgrounds),
                AlbumForegroundColorResolver.minimumContrast - 0.001,
                distribution.title
            )
            XCTAssertFalse(semantic.visualizer.isEmpty, distribution.title)
        }
    }

    func testBluetoothDeviceSymbolsUseReportedClassForRenamedAccessories() {
        XCTAssertEqual(BluetoothDeviceVisual.symbol(name: "Pranav's device", classOfDevice: 0x0540), "keyboard")
        XCTAssertEqual(BluetoothDeviceVisual.symbol(name: "Pranav's device", classOfDevice: 0x0580), "computermouse")
        XCTAssertEqual(BluetoothDeviceVisual.symbol(name: "Pranav's device", classOfDevice: 0x0414), "hifispeaker.fill")
        XCTAssertEqual(BluetoothDeviceVisual.symbol(name: "Pranav's device", classOfDevice: 0x0508), "gamecontroller")
        XCTAssertEqual(BluetoothDeviceVisual.symbol(name: "AirPods Pro", classOfDevice: 0x0404), "airpodspro")
        XCTAssertEqual(BluetoothDeviceVisual.symbol(name: "Unknown", classOfDevice: 0), "wave.3.right")
    }

    func testBluetoothDisconnectActivityRetainsVisualAndDecodesLegacyActivities() throws {
        let visual = BluetoothDeviceVisual(symbol: "headphones", imageData: Data([1, 2, 3]))
        let event = BluetoothConnectionEvent(kind: .disconnected, deviceName: "Renamed headset", deviceVisual: visual)
        let activity = LiveActivity(bluetoothDeviceVisual: event.deviceVisual, title: event.title, detail: event.detail)
        let restored = try JSONDecoder().decode(LiveActivity.self, from: JSONEncoder().encode(activity))
        XCTAssertEqual(restored.bluetoothDeviceVisual, visual)
        XCTAssertEqual(event.symbol, "headphones")
        let power = BluetoothConnectionEvent(kind: .poweredOff, deviceName: nil)
        XCTAssertNil(power.deviceVisual)
        XCTAssertEqual(power.symbol, "wave.3.right.slash")

        // A pre-Live-Activities-v1 payload contains only the original fields.
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(activity)) as? [String: Any])
        for key in [
            "bluetoothDeviceVisual", "externalID", "sourceBundleIdentifier", "sourceName",
            "kind", "state", "symbolName", "startedAt", "updatedAt", "expiresAt",
            "priority", "persistent", "actions"
        ] {
            json.removeValue(forKey: key)
        }
        let legacy = try JSONDecoder().decode(LiveActivity.self, from: JSONSerialization.data(withJSONObject: json))
        XCTAssertNil(legacy.bluetoothDeviceVisual)
        XCTAssertEqual(legacy.resolvedKind, .generic)
        XCTAssertEqual(legacy.resolvedState, .active)
        XCTAssertEqual(legacy.resolvedPriority, 50)
        XCTAssertEqual(legacy.resolvedSymbolName, "waveform.path")
    }

    func testLiveActivityClassifierSeparatesMessagesCallsAndNotifications() {
        XCTAssertEqual(
            LiveActivityClassifier.kind(sourceName: "Messages", title: "Pranav", detail: "Are you free?"),
            .message
        )
        XCTAssertEqual(
            LiveActivityClassifier.kind(sourceName: "FaceTime", title: "Alex", detail: "Incoming"),
            .call
        )
        XCTAssertEqual(
            LiveActivityClassifier.kind(sourceName: "Microsoft Teams", title: "Incoming video call", detail: "Alex"),
            .call
        )
        XCTAssertEqual(
            LiveActivityClassifier.kind(sourceName: "Mail", title: "Build finished", detail: "New mail"),
            .notification
        )
    }

    func testLiveActivityActionFactoryDerivesContextActionsFromAXButtons() {
        let messageActions = LiveActivityActionFactory.actions(
            fromButtonLabels: ["Options", "Reply", "Mark as Read", "Close", "Reply"],
            kind: .message
        )

        XCTAssertEqual(messageActions.map(\.title), ["Reply", "Mark as Read", "Close"])
        XCTAssertEqual(messageActions[0].kind, .textReply)
        XCTAssertEqual(messageActions[0].role, .primary)
        XCTAssertEqual(messageActions[0].inputPlaceholder, "Reply…")
        XCTAssertEqual(messageActions[1].kind, .press)
        XCTAssertEqual(messageActions[1].role, .primary)
        XCTAssertEqual(messageActions[2].role, .destructive)

        let callActions = LiveActivityActionFactory.actions(
            fromButtonLabels: ["Accept", "Decline", "Mute"],
            kind: .call
        )
        XCTAssertEqual(callActions.map(\.role), [.primary, .destructive, .normal])
        XCTAssertEqual(callActions.map(\.symbolName), ["phone.fill", "phone.down.fill", "mic.slash.fill"])
    }

    func testLiveActivityActionsRoundTripWithoutBreakingLegacyPayloads() throws {
        let activity = LiveActivity(
            externalID: "system.notification.123",
            sourceName: "Messages",
            kind: .message,
            state: .active,
            title: "Alex",
            detail: "Hello",
            actions: [
                LiveActivityAction(
                    id: "system.ax.reply",
                    title: "Reply",
                    symbolName: "arrowshape.turn.up.left.fill",
                    kind: .textReply,
                    role: .primary,
                    targetLabel: "Reply",
                    inputPlaceholder: "Reply…"
                )
            ]
        )

        let restored = try JSONDecoder().decode(LiveActivity.self, from: JSONEncoder().encode(activity))
        XCTAssertEqual(restored.resolvedActions.count, 1)
        XCTAssertEqual(restored.resolvedActions.first?.kind, .textReply)
        XCTAssertEqual(restored.resolvedActions.first?.targetLabel, "Reply")
    }

    func testLiveActivitySelectionFiltersBeforeChoosingWinner() {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let bluetooth = LiveActivity(
            kind: .bluetooth,
            state: .active,
            title: "Headphones connected",
            updatedAt: now,
            expiresAt: now.addingTimeInterval(10),
            priority: 99
        )
        let message = LiveActivity(
            kind: .message,
            state: .active,
            title: "New message",
            updatedAt: now.addingTimeInterval(1),
            expiresAt: now.addingTimeInterval(10),
            priority: 78
        )
        let expiredCall = LiveActivity(
            kind: .call,
            state: .ended,
            title: "Old call",
            updatedAt: now,
            expiresAt: now.addingTimeInterval(-1),
            priority: 100,
            persistent: false
        )

        XCTAssertEqual(
            LiveActivitySelection.primary(in: [bluetooth, message, expiredCall], now: now)?.resolvedKind,
            .bluetooth
        )
        XCTAssertEqual(
            LiveActivitySelection.primary(in: [bluetooth, message, expiredCall], now: now, excluding: [.bluetooth])?.resolvedKind,
            .message
        )
    }

    func testLiveActivityMetadataRoundTripsAndClampsPriority() throws {
        let started = Date(timeIntervalSince1970: 1_700_000_000)
        let activity = LiveActivity(
            externalID: "call.123",
            sourceBundleIdentifier: "com.apple.FaceTime",
            sourceName: "FaceTime",
            kind: .call,
            state: .incoming,
            symbolName: nil,
            title: "Incoming Call",
            detail: "FaceTime",
            progress: nil,
            startedAt: started,
            updatedAt: started.addingTimeInterval(2),
            expiresAt: nil,
            priority: 140,
            persistent: true,
            created: started
        )
        let restored = try JSONDecoder().decode(LiveActivity.self, from: JSONEncoder().encode(activity))
        XCTAssertEqual(restored.externalID, "call.123")
        XCTAssertEqual(restored.sourceBundleIdentifier, "com.apple.FaceTime")
        XCTAssertEqual(restored.resolvedKind, .call)
        XCTAssertEqual(restored.resolvedState, .incoming)
        XCTAssertEqual(restored.resolvedPriority, 100)
        XCTAssertEqual(restored.resolvedSymbolName, "phone.fill")
        XCTAssertTrue(restored.isPersistent)
        XCTAssertEqual(restored.startedAt, started)
    }

    func testPixelPalVisualWorkspacePresetUsesFourByFourHeroAndRightStack() throws {
        let layout = try OpenNotchLayout.made(.pixelPal).validated()
        XCTAssertEqual(layout.preset, .pixelPal)
        XCTAssertEqual(layout.resolvedGridColumns, 8)
        XCTAssertEqual(layout.resolvedGridRows, 4)
        XCTAssertEqual(layout.resolvedGridItems.count, 3)

        let pet = try XCTUnwrap(layout.resolvedGridItems.first(where: { $0.module == .pet }))
        XCTAssertEqual(pet.gridPlacement?.column, 0)
        XCTAssertEqual(pet.gridPlacement?.row, 0)
        XCTAssertEqual(pet.gridPlacement?.columnSpan, 4)
        XCTAssertEqual(pet.gridPlacement?.rowSpan, 4)

        let clock = try XCTUnwrap(layout.resolvedGridItems.first(where: { $0.module == .clock }))
        XCTAssertEqual(clock.gridPlacement?.column, 4)
        XCTAssertEqual(clock.gridPlacement?.row, 0)
        XCTAssertEqual(clock.gridPlacement?.columnSpan, 4)
        XCTAssertEqual(clock.gridPlacement?.rowSpan, 2)

        let media = try XCTUnwrap(layout.resolvedGridItems.first(where: { $0.module == .media }))
        XCTAssertEqual(media.gridPlacement?.column, 4)
        XCTAssertEqual(media.gridPlacement?.row, 2)
        XCTAssertEqual(media.gridPlacement?.columnSpan, 4)
        XCTAssertEqual(media.gridPlacement?.rowSpan, 2)
    }

    func testPixelPalSquareSizesSurviveValidationAndPersistence() throws {
        for side in 1...4 {
            var pet = OpenNotchItem.moduleItem(.pet)
            pet.gridPlacement = .init(column: 0, row: 0, columnSpan: side, rowSpan: side)
            let restored = try JSONDecoder().decode(OpenNotchItem.self, from: JSONEncoder().encode(pet)).validated()
            XCTAssertEqual(restored.gridPlacement?.columnSpan, side)
            XCTAssertEqual(restored.gridPlacement?.rowSpan, side)
            var layout = OpenNotchLayout()
            layout.gridColumns = 4
            layout.gridItems = [restored]
            layout.normalizeGridItems()
            XCTAssertEqual(layout.gridItems?.first?.gridPlacement?.columnSpan, side)
            XCTAssertEqual(layout.gridItems?.first?.gridPlacement?.rowSpan, side)
        }
        XCTAssertEqual(OpenNotchGridSizePreset.allCases.filter(HaloPixelPalLayout.supports),
                       [.oneByOne, .twoByTwo, .threeByThree, .fourByFour])
    }

    func testPixelPalLegacyRectangleAndNarrowWorkspaceNormalization() throws {
        var pet = OpenNotchItem.moduleItem(.pet)
        pet.gridPlacement = .init(column: 7, row: 3, columnSpan: 3, rowSpan: 1)
        let normalized = try pet.validated()
        XCTAssertEqual(normalized.gridPlacement?.columnSpan, 2)
        XCTAssertEqual(normalized.gridPlacement?.rowSpan, 2)
        XCTAssertEqual(normalized.gridPlacement?.column, 5)
        XCTAssertEqual(normalized.gridPlacement?.row, 2)
        var layout = OpenNotchLayout()
        layout.gridColumns = 2
        pet.gridPlacement = .init(columnSpan: 4, rowSpan: 4)
        layout.gridItems = [pet]
        layout.normalizeGridItems()
        XCTAssertEqual(layout.resolvedGridColumns, 2)
        XCTAssertEqual(layout.gridItems?.first?.gridPlacement?.columnSpan, 2)
        XCTAssertEqual(layout.gridItems?.first?.gridPlacement?.rowSpan, 2)
    }

    func testPixelPalLEDsFillAvailableSquareAndStayOnBackingPixels() {
        for side in [18.0, 37, 58, 95, 137, 211, 317] {
            for scale in [1.0, 2.0] {
                let geometry = HaloPixelPalDisplayGeometry(size: CGSize(width: side, height: side), scale: scale, fill: 1)
                let last = geometry.led(x: 23, y: 23)
                XCTAssertLessThanOrEqual(side - last.maxX, 1 / scale)
                for y in 0..<24 {
                    for x in 0..<24 {
                        let rect = geometry.led(x: x, y: y)
                        XCTAssertGreaterThanOrEqual(rect.minX, 0)
                        XCTAssertGreaterThanOrEqual(rect.minY, 0)
                        XCTAssertLessThanOrEqual(rect.maxX, side)
                        XCTAssertLessThanOrEqual(rect.maxY, side)
                        for edge in [rect.minX, rect.minY, rect.maxX, rect.maxY] {
                            XCTAssertEqual(edge * scale, (edge * scale).rounded(), accuracy: 0.00001)
                        }
                    }
                }
            }
        }
    }

    func testPixelPalPixelSpacingStaysCrispAndShrinksLEDs() {
        for scale in [1.0, 2.0] {
            let packed = HaloPixelPalDisplayGeometry(size: CGSize(width: 240, height: 240), scale: scale, fill: 1, spacing: 0)
            let defaultGap = HaloPixelPalDisplayGeometry(size: CGSize(width: 240, height: 240), scale: scale, fill: 1, spacing: 1)
            let wideGap = HaloPixelPalDisplayGeometry(size: CGSize(width: 240, height: 240), scale: scale, fill: 1, spacing: 3)

            let packedLED = packed.led(x: 12, y: 12)
            let defaultLED = defaultGap.led(x: 12, y: 12)
            let wideLED = wideGap.led(x: 12, y: 12)

            XCTAssertGreaterThan(packedLED.width, defaultLED.width)
            XCTAssertGreaterThan(defaultLED.width, wideLED.width)
            XCTAssertEqual(packedLED.minX, defaultLED.minX)
            XCTAssertEqual(defaultLED.minX, wideLED.minX)

            for rect in [packedLED, defaultLED, wideLED] {
                for edge in [rect.minX, rect.minY, rect.maxX, rect.maxY] {
                    XCTAssertEqual(edge * scale, (edge * scale).rounded(), accuracy: 0.00001)
                }
            }
        }

        let tiny = HaloPixelPalDisplayGeometry(size: CGSize(width: 18, height: 18), scale: 2, fill: 1, spacing: 3)
        XCTAssertGreaterThan(tiny.led(x: 12, y: 12).width, 0)
        XCTAssertGreaterThan(tiny.led(x: 12, y: 12).height, 0)
    }

    func testPixelPalReactionSettlesAndRespectsReducedMotion() {
        for t in stride(from: 0.0, through: 3, by: 0.05) {
            XCTAssertEqual(HaloPixelPalAnimationTiming.bounce(elapsed: t, intensity: 1, reduceMotion: true), 0)
            XCTAssertEqual(HaloPixelPalAnimationTiming.bounce(elapsed: t, intensity: 0, reduceMotion: false), 0)
        }
        XCTAssertLessThan(HaloPixelPalAnimationTiming.bounce(elapsed: 0.1, intensity: 1, reduceMotion: false), 0)
        XCTAssertEqual(HaloPixelPalAnimationTiming.bounce(elapsed: 0, intensity: 1, reduceMotion: false), 0)
        XCTAssertEqual(HaloPixelPalAnimationTiming.bounce(elapsed: 1.1, intensity: 1, reduceMotion: false), 0)
    }

    func testPixelPalLEDShapeRawValuesStayStableForPersistence() {
        XCTAssertEqual(
            HaloPixelPalLEDShape.allCases.map(\.rawValue),
            ["Square", "Circle", "Triangle", "Diamond", "Star", "Hexagon", "Cross"]
        )
    }

    func testPixelPalCloseGateSkipsCIControlledSurface() {
        XCTAssertTrue(
            HaloPixelPalCloseGatePolicy.shouldDelayCollapse(
                layoutContainsPixelPal: true,
                activeCIIdentifier: nil
            )
        )
        XCTAssertFalse(
            HaloPixelPalCloseGatePolicy.shouldDelayCollapse(
                layoutContainsPixelPal: true,
                activeCIIdentifier: "builtin.music"
            )
        )
        XCTAssertFalse(
            HaloPixelPalCloseGatePolicy.shouldDelayCollapse(
                layoutContainsPixelPal: true,
                activeCIIdentifier: "com.example.partner-ci"
            )
        )
        XCTAssertFalse(
            HaloPixelPalCloseGatePolicy.shouldDelayCollapse(
                layoutContainsPixelPal: false,
                activeCIIdentifier: nil
            )
        )
    }

    func testPixelPalPowerTransitionTiming() {
        XCTAssertEqual(
            HaloPixelPalPowerAnimationTiming.duration(style: .scanline, direction: .up, speed: 1),
            0.48,
            accuracy: 0.0001
        )
        XCTAssertEqual(
            HaloPixelPalPowerAnimationTiming.duration(style: .cascade, direction: .down, speed: 2),
            0.44 / 1.75,
            accuracy: 0.0001
        )
        XCTAssertEqual(
            HaloPixelPalPowerAnimationTiming.duration(style: .none, direction: .up, speed: 1),
            0,
            accuracy: 0.0001
        )
        XCTAssertGreaterThan(
            HaloPixelPalPowerAnimationTiming.closeGateDelay(style: .sparkle, speed: 1),
            HaloPixelPalPowerAnimationTiming.duration(style: .sparkle, direction: .down, speed: 1)
        )

        XCTAssertEqual(HaloPixelPalPowerAnimationTiming.fallbackBootDelay(surfaceDuration: 0.3), 0.4, accuracy: 0.0001)
        XCTAssertEqual(HaloPixelPalPowerAnimationTiming.fallbackBootDelay(surfaceDuration: 0), 0.18, accuracy: 0.0001)
        XCTAssertEqual(HaloPixelPalPowerAnimationTiming.fallbackBootDelay(surfaceDuration: 5), 1.35, accuracy: 0.0001)

        XCTAssertEqual(HaloPixelPalPowerAnimationTiming.progress(elapsed: -1, duration: 0.4), 0)
        XCTAssertEqual(HaloPixelPalPowerAnimationTiming.progress(elapsed: 0.2, duration: 0.4), 0.5, accuracy: 0.0001)
        XCTAssertEqual(HaloPixelPalPowerAnimationTiming.progress(elapsed: 1, duration: 0.4), 1)
        XCTAssertEqual(HaloPixelPalPowerAnimationTiming.smoothstep(0), 0)
        XCTAssertEqual(HaloPixelPalPowerAnimationTiming.smoothstep(1), 1)
        XCTAssertGreaterThan(HaloPixelPalPowerAnimationTiming.smoothstep(0.75), 0.75)
    }

    func testMediaWidthChangesDoNotResizeOppositeWing() {
        for leftLive in [false, true] {
            for rightLive in [false, true] {
                let initial = ClosedWingSizing.extents(base: 206, camera: 190, left: 80, right: 90, expansion: 400, leftLive: leftLive, rightLive: rightLive)
                let longLeft = ClosedWingSizing.extents(base: 206, camera: 190, left: 320, right: 90, expansion: 400, leftLive: leftLive, rightLive: rightLive)
                let longRight = ClosedWingSizing.extents(base: 206, camera: 190, left: 80, right: 320, expansion: 400, leftLive: leftLive, rightLive: rightLive)
                XCTAssertEqual(initial.right, longLeft.right)
                XCTAssertEqual(initial.left, longRight.left)
                XCTAssertGreaterThan(longLeft.left, initial.left)
                XCTAssertGreaterThan(longRight.right, initial.right)
            }
        }
    }

    func testProfilePresentationMetadataRoundTripsAndOldProfilesDecode() throws {
        var profile = Profile(name: "Evening")
        profile.icon = "moon"; profile.description = "Quiet workspace"
        profile.layout.horizontalWidgets = true; profile.layout.horizontalPages = true; profile.layout.horizontalHeight = 240
        let data = try JSONEncoder().encode(profile)
        let saved = try JSONDecoder().decode(Profile.self, from: data)
        XCTAssertEqual(saved.icon, "moon"); XCTAssertEqual(saved.description, "Quiet workspace")
        XCTAssertEqual(saved.layout.horizontalPages, true); XCTAssertEqual(saved.layout.horizontalHeight, 240)
        var old = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        old.removeValue(forKey: "icon"); old.removeValue(forKey: "description")
        var layout = try XCTUnwrap(old["layout"] as? [String: Any])
        for key in ["horizontalWidgets", "horizontalPages", "horizontalHeight"] { layout.removeValue(forKey: key) }
        old["layout"] = layout
        let restored = try JSONDecoder().decode(Profile.self, from: JSONSerialization.data(withJSONObject: old))
        XCTAssertNil(restored.icon); XCTAssertNil(restored.layout.horizontalWidgets)
    }
    func testSurfaceStylesHaveDistinctPlacementAndWidth() {
        let screen = CGRect(x: 0, y: 0, width: 1440, height: 900)
        var geometry = SurfaceGeometry(screen: screen, visible: CGRect(x: 0, y: 0, width: 1440, height: 875), safeAreaTop: 0, physicalNotchWidth: 0, style: .pill, appearance: Appearance(), expandedWidth: 420)
        let pill = geometry.frame(expanded: false)
        geometry.style = .island
        XCTAssertNotEqual(pill.maxY, geometry.frame(expanded: false).maxY)
        geometry.style = .simulated
        XCTAssertEqual(geometry.frame(expanded: false).maxY, screen.maxY)
        geometry.style = .shelf
        XCTAssertGreaterThan(geometry.frame(expanded: false).width, pill.width)
        geometry.style = .menuBar
        XCTAssertEqual(geometry.frame(expanded: false).width, 1416)
        geometry.style = .detached
        XCTAssertEqual(geometry.frame(expanded: false).midY, geometry.visible.midY)
    }

    func testRefreshRatePolicyMatchesDisplayAndPowerMode() {
        XCTAssertEqual(FrameRatePolicy.target(maximum: 120, lowPower: false), 120)
        XCTAssertEqual(FrameRatePolicy.target(maximum: 60, lowPower: false), 60)
        XCTAssertEqual(FrameRatePolicy.target(maximum: 144, lowPower: false), 120)
        XCTAssertEqual(FrameRatePolicy.target(maximum: 120, lowPower: true), 60)
        XCTAssertEqual(FrameRatePolicy.target(maximum: 0, lowPower: false), 60)
    }
    func testClosedContentWidthReservesBothSidesOfOffsetCamera() {
        XCTAssertEqual(ClosedContentSizing.width(left: 60, right: 80), 160)
        XCTAssertEqual(ClosedContentSizing.width(left: 60, right: 80, camera: 190), 350)
        let width = ClosedContentSizing.width(left: 60, right: 80, camera: 190, cameraOffset: 25)
        XCTAssertEqual(width, 400)
        XCTAssertGreaterThanOrEqual((width - 190) / 2 + 25, 60)
        XCTAssertGreaterThanOrEqual((width - 190) / 2 - 25, 80)
    }
    func testClosedPaddingDefaultsAndValidation() throws {
        var options = ClosedNotchOptions()
        XCTAssertTrue(options.autoFitContent ?? true)
        XCTAssertEqual(options.contentPaddingX, 8); XCTAssertEqual(options.contentPaddingY, 2)
        options.horizontalPadding = 500; options.verticalPadding = -2
        let safe = try options.validated()
        XCTAssertEqual(safe.horizontalPadding, 24); XCTAssertEqual(safe.verticalPadding, 0)
        options.horizontalPadding = .infinity
        XCTAssertThrowsError(try options.validated())
    }
    func testSchedulesHandleWeekdaysOvernightAndEndBoundary() {
        var calendar = Calendar(identifier: .gregorian); calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        func date(_ day: Int, _ hour: Int, _ minute: Int = 0) -> Date {
            calendar.date(from: DateComponents(year: 2026, month: 9, day: day, hour: hour, minute: minute))!
        }
        let overnight = DailyWindow(startMinute: 22 * 60, endMinute: 6 * 60, weekdays: [2])
        XCTAssertNotNil(overnight.occurrence(at: date(7, 22), calendar: calendar)) // Monday
        XCTAssertEqual(overnight.occurrence(at: date(8, 5, 59), calendar: calendar), calendar.startOfDay(for: date(7, 0)))
        XCTAssertNil(overnight.occurrence(at: date(8, 6), calendar: calendar))
        XCTAssertNil(overnight.occurrence(at: date(8, 22), calendar: calendar))
        let allDay = DailyWindow(startMinute: 0, endMinute: 0, weekdays: [2])
        XCTAssertNotNil(allDay.occurrence(at: date(7, 23, 59), calendar: calendar))
        XCTAssertNil(allDay.occurrence(at: date(8, 0), calendar: calendar))
    }
    func testBackgroundScheduleRestoresBaseAndUsesFirstMatch() {
        var calendar = Calendar(identifier: .gregorian); calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let noon = calendar.date(from: DateComponents(year: 2026, month: 9, day: 7, hour: 12))!
        var base = Appearance(); base.background = .solid
        var first = TimedBackground(); first.kind = .glass
        var second = TimedBackground(); second.kind = .image; second.assetPath = "/chosen/photo.png"
        base.backgroundSchedule = [first, second]
        XCTAssertEqual(base.resolved(at: noon, calendar: calendar).background, .glass)
        XCTAssertEqual(base.resolved(at: noon.addingTimeInterval(8 * 3600), calendar: calendar).background, .solid)
        XCTAssertEqual(base.background, .solid)
    }
    func testPlayerSelectionFollowsPlayingAppAndAvoidsTieFlapping() {
        var music = PlayerSnapshot(app: "com.apple.Music")
        var spotify = PlayerSnapshot(app: "com.spotify.client", playing: true)
        XCTAssertEqual(PlayerSelection.choose([music, spotify], current: music.app, preferred: music.app)?.app, spotify.app)
        music.playing = true
        XCTAssertEqual(PlayerSelection.choose([music, spotify], current: spotify.app, preferred: music.app)?.app, spotify.app)
        spotify.playing = false
        XCTAssertEqual(PlayerSelection.choose([music, spotify], current: spotify.app, preferred: spotify.app)?.app, music.app)
        XCTAssertNil(PlayerSelection.choose([], current: nil, preferred: music.app))
    }
    func testDecorationVisibilityAndImportedPaths() throws {
        var decoration = SideDecoration(); decoration.visibility = .playing
        XCTAssertFalse(decoration.isVisible(playing: false)); XCTAssertTrue(decoration.isVisible(playing: true))
        decoration.visibility = .always
        XCTAssertTrue(decoration.isVisible(playing: false))
        decoration.kind = .image; decoration.assetPath = "/private/image.gif"
        let imported = try decoration.validatedForImport()
        XCTAssertEqual(imported.assetPath, ""); XCTAssertEqual(imported.visibility, .disabled)
    }
    func testPersonalizationRoundTripAndLegacySettings() throws {
        let defaults = try JSONDecoder().decode(WorkspaceSettings.self, from: JSONEncoder().encode(WorkspaceSettings()))
        XCTAssertNil(defaults.automaticMedia); XCTAssertNil(defaults.profileSchedules)
        XCTAssertTrue(defaults.automaticMedia ?? true)
        var layout = WorkspaceLayout()
        layout.appearance.grain = GrainOptions(enabled: true)
        layout.appearance.backgroundSchedule = [TimedBackground()]
        var options = ClosedNotchOptions()
        options.leftDecoration = SideDecoration(visibility: .always, symbol: "heart.fill")
        layout.closedNotch = options
        XCTAssertEqual(try JSONDecoder().decode(WorkspaceLayout.self, from: JSONEncoder().encode(layout)), layout)
    }
    func testVisualizerSettingsRoundTripAndLegacyDefaults() throws {
        let legacy = try JSONDecoder().decode(ClosedNotchOptions.self, from: JSONEncoder().encode(ClosedNotchOptions()))
        XCTAssertNil(legacy.visualizer)
        XCTAssertFalse((legacy.visualizer ?? VisualizerOptions()).dynamicColors)
        for animation in PlaybackAnimation.allCases {
            var options = ClosedNotchOptions()
            options.animation = animation
            options.visualizer = VisualizerOptions(dynamicColors: true, speed: 1.5, intensity: 0.8, width: 96, height: 24)
            let restored = try JSONDecoder().decode(ClosedNotchOptions.self, from: JSONEncoder().encode(options)).validated()
            XCTAssertEqual(restored, options)
        }
        var invalid = VisualizerOptions(); invalid.speed = .infinity
        XCTAssertThrowsError(try invalid.validated())
    }
    func testArtworkPaletteUsesDominantColorsAndRejectsEmptyArtwork() {
        let red = WidgetColor(red: 1, green: 0, blue: 0)
        let blue = WidgetColor(red: 0, green: 0, blue: 1)
        let colors = MusicPalette.colors(from: Array(repeating: red, count: 8) + [blue, blue, .white])
        XCTAssertEqual(colors, [red, blue])
        XCTAssertTrue(MusicPalette.colors(from: []).isEmpty)
        XCTAssertTrue(MusicPalette.colors(from: [.white, WidgetColor(red: 0, green: 0, blue: 0)]).isEmpty)
    }
    func testLiveWidthOnlyChangesClosedHorizontalGeometry() {
        var model = geometry(requested: 190)
        model.appearance.surface.offsets = SurfaceOffsets(closedX: 30, closedY: 10)
        let idle = model.frame(expanded: false)
        let dashboard = model.frame(expanded: true)
        model.activeCompactWidth = 500
        let live = model.frame(expanded: false)
        XCTAssertEqual(live.width, 500)
        XCTAssertEqual(live.height, idle.height)
        XCTAssertEqual(live.midX, idle.midX)
        XCTAssertEqual(live.maxY, idle.maxY)
        XCTAssertEqual(model.frame(expanded: true), dashboard)
        model.activeCompactWidth = nil
        XCTAssertEqual(model.frame(expanded: false), idle)
    }
    func testAsymmetricClosedWidgetsDoNotRecenterWhenNotchOpens() {
        for bias in [-105.0, 105.0] {
            var model = geometry(requested: 190)
            model.activeCompactWidth = 510
            model.activeCompactCenterOffset = bias

            let closed = model.frame(expanded: false)
            let opened = model.frame(expanded: true)
            let camera = CGRect(
                x: model.screen.midX - model.physicalNotchWidth / 2,
                y: model.screen.maxY - model.safeAreaTop,
                width: model.physicalNotchWidth,
                height: model.safeAreaTop
            )

            XCTAssertEqual(opened.midX, closed.midX, accuracy: 0.001)
            XCTAssertGreaterThanOrEqual(opened.width, closed.width)
            XCTAssertLessThanOrEqual(opened.minX, camera.minX)
            XCTAssertGreaterThanOrEqual(opened.maxX, camera.maxX)
            XCTAssertEqual(model.frame(expanded: false), closed)
        }
    }
    func testAsymmetricOpeningStillHonorsIndependentUserOffsets() {
        var model = geometry(requested: 190)
        model.activeCompactWidth = 460
        model.activeCompactCenterOffset = -80
        model.appearance.surface.offsets = SurfaceOffsets(openedX: 25, closedX: -35)
        let closed = model.frame(expanded: false)
        let opened = model.frame(expanded: true)

        XCTAssertEqual(opened.midX - closed.midX, 60, accuracy: 0.001)
    }
    func testNonNotchPlacementsRemainCenteredWithoutInheritedCompactBias() {
        for placement in [SurfaceStyle.pill, .island, .shelf, .menuBar] {
            var model = geometry(style: placement)
            let originalOpen = model.frame(expanded: true)
            model.activeCompactCenterOffset = 75

            XCTAssertEqual(model.frame(expanded: true), originalOpen)
        }
    }
    func testSimulatedNotchPreservesAsymmetricClosedCenter() {
        var model = geometry(style: .simulated, safeArea: 0, requested: 220)
        model.activeCompactCenterOffset = 65
        XCTAssertEqual(model.frame(expanded: true).midX, model.frame(expanded: false).midX, accuracy: 0.001)
    }
    func testActiveWidthNeverShrinksConfiguredWidth() {
        var model = geometry(requested: 500)
        model.activeCompactWidth = 300
        XCTAssertEqual(model.compactWidth, 500)
    }
    func testOldLayoutsDecodeWithoutWidgetPreferences() throws {
        let original = WorkspaceLayout()
        let encoded = try JSONEncoder().encode(original)
        let decoded = try JSONDecoder().decode(WorkspaceLayout.self, from: encoded)
        XCTAssertNil(decoded.widgets)
        XCTAssertNil(decoded.closedNotch)
        XCTAssertEqual(decoded.widgetStyle(for: .clock).fontSize, 30)
    }
    func testWidgetPreferencesSurviveThemeRoundTrip() throws {
        var layout = WorkspaceLayout()
        var clock = WidgetStyle(); clock.fontFamily = .serif; clock.fontSize = 42
        clock.clock.twentyFourHour = true; clock.clock.timeZone = "Asia/Tokyo"
        layout.setWidgetStyle(clock, for: .clock)
        layout.closedNotch = ClosedNotchOptions(left: .battery, right: .visualizer)
        let archive = ThemeArchive(theme: Theme(), layout: layout)
        let decoded = try JSONDecoder().decode(ThemeArchive.self, from: JSONEncoder().encode(archive)).validated()
        XCTAssertEqual(decoded.layout.widgetStyle(for: .clock), clock)
        XCTAssertEqual(decoded.layout.closedNotch, layout.closedNotch)
        XCTAssertEqual(decoded.layout.widgetStyle(for: .notes).fontSize, 14)
    }
    func testWidgetImportValidation() throws {
        var style = WidgetStyle(); style.fontSize = 100; style.width = 900; style.backgroundOpacity = -2
        let safe = try style.validated()
        XCTAssertEqual(safe.fontSize, 48); XCTAssertEqual(safe.width, 640); XCTAssertEqual(safe.backgroundOpacity, 0)
        style.clock.timeZone = "Not/AZone"
        XCTAssertThrowsError(try style.validated())
        var closed = ClosedNotchOptions(); closed.fontSize = .infinity
        XCTAssertThrowsError(try closed.validated())
    }
    func testClosedCameraReservationTracksOffsets() {
        var model = geometry(requested: 400)
        XCTAssertEqual(model.closedCameraOcclusion?.minX, 110)
        XCTAssertEqual(model.closedCameraOcclusion?.width, 180)
        model.appearance.surface.offsets = SurfaceOffsets(closedX: 50, closedY: 0)
        XCTAssertEqual(model.closedCameraOcclusion?.minX, 60)
        model.appearance.surface.offsets?.closedY = 100
        XCTAssertNil(model.closedCameraOcclusion)
        XCTAssertNil(geometry(safeArea: 0).closedCameraOcclusion)
    }
    func testGlassTintNeverObscuresMaterial() {
        XCTAssertEqual(GlassRendering.tintOpacity(themeOpacity: 0.5), 0)
        XCTAssertLessThan(GlassRendering.tintOpacity(themeOpacity: 1), 0.2)
        XCTAssertTrue(GlassRendering.tintOpacity(themeOpacity: .nan).isFinite)
    }

    func testGlassOptionsClampAndRenderingCurvesStayFinite() {
        var options = GlassOptions()
        options.clarity = 4
        options.frost = -2
        options.lightAbsorption = 3
        options.refraction = 4
        options.chromaticShift = .infinity
        options.tintAmount = 4
        options.highlight = -1
        options.edgeDepth = 7

        let normalized = options.normalized()
        // A non-finite optical parameter fails closed to the complete default material.
        XCTAssertEqual(normalized, GlassOptions())

        options = GlassOptions()
        options.clarity = 2
        options.frost = -1
        options.lightAbsorption = 2
        options.refraction = 2
        options.chromaticShift = 2
        options.tintAmount = 2
        options.highlight = 2
        options.edgeDepth = 2
        let clamped = options.normalized()
        XCTAssertEqual(clamped.clarity, 1)
        XCTAssertEqual(clamped.frost, 0)
        XCTAssertEqual(clamped.lightAbsorption, 1)
        XCTAssertEqual(clamped.refraction, 1)
        XCTAssertEqual(clamped.chromaticShift, 1)
        XCTAssertEqual(clamped.tintAmount, 0.5)
        XCTAssertEqual(clamped.highlight, 1)
        XCTAssertEqual(clamped.edgeDepth, 1)

        XCTAssertGreaterThan(GlassRendering.materialOpacity(clarity: 0), GlassRendering.materialOpacity(clarity: 1))
        XCTAssertEqual(GlassRendering.absorptionOpacity(0), 0)
        XCTAssertLessThanOrEqual(GlassRendering.absorptionOpacity(1), 0.78)
        XCTAssertTrue(GlassRendering.materialOpacity(clarity: .nan).isFinite)
        XCTAssertTrue(GlassRendering.chromaticOpacity(.nan).isFinite)
    }

    func testVisualWorkspaceLegacyGlassBlurMigratesToFrost() {
        var fallback = Appearance()
        fallback.background = .glass
        fallback.glass.frost = 0.1

        var override = OpenNotchAppearance()
        override.background = .glass
        override.blur = 24

        let resolved = override.baseAppearance(fallback)
        XCTAssertEqual(resolved.glass.frost, 0.8, accuracy: 0.0001)

        override.glass = GlassOptions(
            clarity: 0.9,
            frost: 0.25,
            lightAbsorption: 0.2,
            refraction: 0.4,
            chromaticShift: 0.1,
            tint: .white,
            tintAmount: 0.05,
            highlight: 0.1,
            edgeDepth: 0.1
        )
        XCTAssertEqual(override.baseAppearance(fallback).glass.frost, 0.25, accuracy: 0.0001)
    }
    private func geometry(style: SurfaceStyle = .notch, safeArea: Double = 32, requested: Double = 400) -> SurfaceGeometry {
        var appearance = Appearance(); appearance.compactWidth = requested
        return SurfaceGeometry(screen: CGRect(x: 0, y: 0, width: 1512, height: 982), visible: CGRect(x: 0, y: 40, width: 1512, height: 910),
                               safeAreaTop: safeArea, physicalNotchWidth: 180, style: style, appearance: appearance, expandedWidth: 420)
    }
    func testPhysicalNotchHonorsRequestedClosedWidth() {
        XCTAssertEqual(geometry(requested: 400).frame(expanded: false).width, 400)
        XCTAssertEqual(geometry(requested: 500).frame(expanded: false).width, 500)
    }
    func testAllPlacementsAllowSixteenPointClosedSize() {
        for style in SurfaceStyle.allCases {
            var model = geometry(style: style, requested: 16)
            model.appearance.surface.compactHeight = 16
            XCTAssertEqual(model.frame(expanded: false).size, CGSize(width: 16, height: 16))
        }
    }
    func testSimulatedNotchHasNoHardcodedWidth() {
        XCTAssertEqual(geometry(style: .simulated, requested: 370).frame(expanded: false).width, 370)
    }
    func testMenuBarOnlyUsesFullWidthWhenOpen() {
        let model = geometry(style: .menuBar, requested: 280)
        XCTAssertEqual(model.frame(expanded: false).width, 280)
        XCTAssertEqual(model.frame(expanded: true).width, 1488)
    }
    func testClosedHeightAndOpenWidthNeverShrinkUnexpectedly() {
        var model = geometry(requested: 600); model.appearance.surface.compactHeight = 72
        XCTAssertEqual(model.frame(expanded: false).height, 72)
        XCTAssertGreaterThanOrEqual(model.frame(expanded: true).width, model.frame(expanded: false).width)
    }
    func testFramesRespectNegativeScreenOriginsAndEdgeAnchors() {
        var model = geometry(style: .bottom)
        model.screen.origin.x = -1512; model.visible.origin.x = -1512
        for expanded in [false, true] {
            XCTAssertEqual(model.frame(expanded: expanded).minY, 48)
            XCTAssertTrue(model.visible.contains(model.frame(expanded: expanded)))
        }
        model.style = .right
        XCTAssertEqual(model.frame(expanded: false).maxX, model.visible.maxX - 8)
    }
    func testLegacyAppearanceDecodesWithoutResettingSettings() throws {
        let legacy = Data(#"{"compactWidth":301,"background":"solid","animation":"elastic"}"#.utf8)
        let appearance = try JSONDecoder().decode(Appearance.self, from: legacy)
        XCTAssertEqual(appearance.compactWidth, 301)
        XCTAssertEqual(appearance.background, .solid)
        XCTAssertEqual(appearance.surface, SurfaceOptions())
        XCTAssertEqual(appearance.glass, GlassOptions())
    }
    func testSurfaceOptionsRoundTripAndValidation() throws {
        var appearance = Appearance(); appearance.surface.shape = .scoop; appearance.surface.closing = .slide
        let decoded = try JSONDecoder().decode(Appearance.self, from: JSONEncoder().encode(appearance))
        XCTAssertEqual(decoded, appearance)
        var options = SurfaceOptions(); options.duration = 9; options.compactHeight = 0
        XCTAssertEqual(try options.validated().duration, 1.2)
        XCTAssertEqual(try options.validated().compactHeight, 16)
        options.damping = .infinity
        XCTAssertThrowsError(try options.validated())
    }
    func testTransitionEndpointsAndFiniteSamples() {
        for transition in SurfaceTransition.allCases {
            XCTAssertEqual(SurfaceMotion.progress(0, transition: transition, preset: .smooth, damping: 0.8), 0)
            XCTAssertEqual(SurfaceMotion.progress(1, transition: transition, preset: .smooth, damping: 0.8), 1)
            for step in 0...100 {
                let progress = SurfaceMotion.progress(Double(step) / 100, transition: transition, preset: .smooth, damping: 0.4)
                XCTAssertTrue(progress.isFinite); XCTAssertGreaterThanOrEqual(progress, 0); XCTAssertLessThan(progress, 1.4)
            }
        }
        XCTAssertGreaterThan(SurfaceMotion.progress(0.3, transition: .spring, preset: .smooth, damping: 0.4), 1)
    }
    func testModuleDragPreservesEveryModuleOnce() {
        var layout = WorkspaceLayout(); layout.move(.notes, before: .clock)
        XCTAssertEqual(layout.order.first, .notes)
        XCTAssertEqual(Set(layout.order), Set(ModuleID.allCases))
        XCTAssertEqual(layout.order.count, ModuleID.allCases.count)
        layout.move(.notes, before: .notes)
        XCTAssertEqual(layout.order.first, .notes)
    }
    func testOpenAndClosedOffsetsAreIndependentAndPositiveYMovesDown() {
        for style in SurfaceStyle.allCases {
            var model = geometry(style: style)
            let closed = model.frame(expanded: false), opened = model.frame(expanded: true)
            model.appearance.surface.offsets = SurfaceOffsets(openedX: 70, openedY: 45, closedX: -25, closedY: 12)
            XCTAssertEqual(model.frame(expanded: false).minX, closed.minX - 25)
            XCTAssertEqual(model.frame(expanded: false).minY, closed.minY - 12)
            XCTAssertEqual(model.frame(expanded: true).minX, opened.minX + 70)
            XCTAssertEqual(model.frame(expanded: true).minY, opened.minY - 45)
        }
    }
    func testOlderSurfaceOptionsDecodeWithZeroOffsets() throws {
        let data = try JSONEncoder().encode(SurfaceOptions())
        let decoded = try JSONDecoder().decode(SurfaceOptions.self, from: data)
        XCTAssertNil(decoded.offsets)
        var model = geometry(); model.appearance.surface = decoded
        XCTAssertEqual(model.offset(expanded: true), .zero)
        XCTAssertEqual(model.offset(expanded: false), .zero)
    }
    func testOffsetsValidateAndPersist() throws {
        var options = SurfaceOptions(); options.offsets = SurfaceOffsets(openedX: 1001, openedY: -1001, closedX: 16, closedY: -16)
        let validated = try options.validated()
        XCTAssertEqual(validated.offsets?.openedX, 1000)
        XCTAssertEqual(validated.offsets?.openedY, -1000)
        XCTAssertEqual(try JSONDecoder().decode(SurfaceOptions.self, from: JSONEncoder().encode(validated)), validated)
        options.offsets?.closedX = .infinity
        XCTAssertThrowsError(try options.validated())
    }
    func testThemeRoundTrip() throws {
        let theme = Theme()
        XCTAssertEqual(theme, try JSONDecoder().decode(Theme.self, from: JSONEncoder().encode(theme)))
    }
    func testThemeClampsDimensions() throws {
        var theme = Theme()
        theme.width = 5000
        theme.opacity = -1
        let validated = try theme.validated()
        XCTAssertEqual(validated.width, 640)
        XCTAssertEqual(validated.opacity, 0.5)
    }
    func testRejectUnknownVersion() {
        var theme = Theme()
        theme.version = 99
        XCTAssertThrowsError(try theme.validated())
    }
    func testRejectNonFiniteValues() {
        var theme = Theme()
        theme.width = .infinity
        XCTAssertThrowsError(try theme.validated())
    }
    func testGeometryClampsToScreen() {
        XCTAssertEqual(Geometry.width(screenWidth: 360, requested: 640), 336)
        XCTAssertEqual(Geometry.width(screenWidth: 1440, requested: 420), 420)
    }
    func testConfigurationRoundTrip() throws {
        var configuration = Configuration()
        configuration.allDisplays = true
        configuration.showShelf = false
        configuration.hoverOpenDelay = 0.4
        configuration.hoverCloseDelay = 0.8
        let decoded = try JSONDecoder().decode(Configuration.self, from: JSONEncoder().encode(configuration))
        XCTAssertTrue(decoded.allDisplays)
        XCTAssertFalse(decoded.showShelf)
        XCTAssertEqual(decoded.resolvedHoverOpenDelay, 0.4)
        XCTAssertEqual(decoded.resolvedHoverCloseDelay, 0.8)
    }
    func testModuleOrderDeduplicatesAndRestoresMissingModules() {
        var layout = WorkspaceLayout(); layout.order = [.timer, .timer, .clock]
        let result = layout.normalizedOrder()
        XCTAssertEqual(Array(result.prefix(2)), [.timer, .clock])
        XCTAssertEqual(Set(result), Set(ModuleID.allCases))
        XCTAssertEqual(result.count, ModuleID.allCases.count)
    }
    func testWorkspaceRoundTrip() throws {
        var settings = WorkspaceSettings(); settings.clipboardEnabled = true
        settings.layout.enabled = [.media, .calendar]
        let data = try JSONEncoder().encode(settings)
        let decoded = try JSONDecoder().decode(WorkspaceSettings.self, from: data)
        XCTAssertTrue(decoded.clipboardEnabled)
        XCTAssertEqual(decoded.layout.enabled, [.media, .calendar])
        XCTAssertEqual(decoded.profiles.count, 8)
    }
    func testClipboardIsOptIn() { XCTAssertFalse(WorkspaceSettings().clipboardEnabled) }
    func testAutomationBatteryRequiresRealReading() {
        let rule = AutomationRule(trigger: .batteryBelow, value: "20", profileID: UUID())
        XCTAssertFalse(rule.matches(app: "", battery: nil, charging: false, displays: 1, hour: 12))
        XCTAssertTrue(rule.matches(app: "", battery: 19, charging: false, displays: 1, hour: 12))
        XCTAssertFalse(rule.matches(app: "", battery: 20, charging: false, displays: 1, hour: 12))
    }
    func testMediaPlaybackProfileAutomation() {
        let active = AutomationRule(trigger: .mediaPlaying, value: "true", profileID: UUID())
        XCTAssertFalse(active.matches(app: "", battery: nil, charging: false, displays: 1, hour: 12, mediaPlaying: false))
        XCTAssertTrue(active.matches(app: "", battery: nil, charging: false, displays: 1, hour: 12, mediaPlaying: true))
        let stopped = AutomationRule(trigger: .mediaPlaying, value: "false", profileID: UUID())
        XCTAssertTrue(stopped.matches(app: "", battery: nil, charging: false, displays: 1, hour: 12, mediaPlaying: false))
        XCTAssertFalse(stopped.matches(app: "", battery: nil, charging: false, displays: 1, hour: 12, mediaPlaying: true))
    }
    func testDisabledAutomationDoesNotMatch() {
        let rule = AutomationRule(enabled: false, trigger: .activeApp, value: "Xcode", profileID: UUID())
        XCTAssertFalse(rule.matches(app: "Xcode", battery: nil, charging: false, displays: 1, hour: 1))
    }
    func testFuzzyCommandMatching() {
        XCTAssertTrue(CommandSearch.matches("stm25", in: "Start timer 25"))
        XCTAssertFalse(CommandSearch.matches("stop", in: "Start timer 25"))
        XCTAssertTrue(CommandSearch.matches("", in: "Safari"))
    }
    func testPluginRejectsExecutableAndFileURLs() {
        for url in ["file:///etc/passwd", "javascript:alert(1)", "http://example.com"] {
            let plugin = PluginManifest(version: 1, id: "test", name: "Test", permissions: ["openURL"], commands: [PluginCommand(id: "open", title: "Open", url: url)])
            XCTAssertThrowsError(try plugin.validated())
        }
    }
    func testPluginRejectsUndeclaredPermissionAndDuplicateCommands() {
        let command = PluginCommand(id: "one", title: "One", url: "https://example.com")
        XCTAssertThrowsError(try PluginManifest(version: 1, id: "test", name: "Test", permissions: [], commands: [command]).validated())
        XCTAssertThrowsError(try PluginManifest(version: 1, id: "test", name: "Test", permissions: ["openURL"], commands: [command, command]).validated())
    }
    func testPluginAcceptsHTTPS() throws {
        let plugin = PluginManifest(version: 1, id: "test", name: "Test", permissions: ["openURL"], commands: [PluginCommand(id: "open", title: "Open", url: "https://swift.org")])
        XCTAssertEqual(try plugin.validated().id, "test")
    }
    func testThemeArchiveRemovesForeignFilePaths() throws {
        var layout = WorkspaceLayout(); layout.appearance.assetPath = "/private/foreign.png"; layout.appearance.background = .image
        let archive = try ThemeArchive(theme: Theme(), layout: layout).validated()
        XCTAssertEqual(archive.layout.appearance.assetPath, "")
        XCTAssertEqual(archive.layout.appearance.background, .gradient)
    }
    func testThemeArchiveClampsEffects() throws {
        var layout = WorkspaceLayout(); layout.appearance.blur = 900; layout.appearance.expandedHeight = -1
        let archive = try ThemeArchive(theme: Theme(), layout: layout).validated()
        XCTAssertEqual(archive.layout.appearance.blur, 20)
        XCTAssertEqual(archive.layout.appearance.expandedHeight, 280)
    }

    func testCustomCIBindingResolverIsDeterministic() {
        let template = "Now playing {{ media.title }} by {{ media.artist }}"
        XCTAssertEqual(HaloCIBindingResolver.keys(in: template), ["media.title", "media.artist"])
        XCTAssertEqual(HaloCIBindingResolver.resolve(template, data: ["media.title": "Halo", "media.artist": "Redstone"]), "Now playing Halo by Redstone")
        XCTAssertEqual(HaloCIBindingResolver.resolve("{{ media.album }}", data: [:]), "")
    }

    func testCustomCITriggerPermissionAndMatching() {
        let document = HaloCITriggerDocument(match: "all", triggers: [
            HaloCITrigger(type: "mediaPlaying", value: nil, number: nil, bool: true, startMinute: nil, endMinute: nil),
            HaloCITrigger(type: "batteryAbove", value: nil, number: 20, bool: nil, startMinute: nil, endMinute: nil)
        ])
        let snapshot = HaloCITriggerSnapshot(mediaIsPlaying: true, activeApplicationBundleID: "com.apple.Music", batteryLevel: 80, charging: false, minuteOfDay: 700)
        XCTAssertFalse(HaloCITriggerEvaluator.matches(document, snapshot: snapshot, grantedPermissions: []))
        XCTAssertTrue(HaloCITriggerEvaluator.matches(document, snapshot: snapshot, grantedPermissions: ["Media.ReadState"]))
    }

    func testCustomCIValidatorAcceptsMinimalPackage() throws {
        let root = try makeCustomCIPackage(
            manifest: customCIManifestJSON(),
            interface: #"{"expanded":{"type":"VStack","children":[{"type":"Text","text":"Hello Halo"}]}}"#
        )
        defer { try? FileManager.default.removeItem(at: root) }
        let report = HaloCIPackageValidator.validatePackage(at: root)
        XCTAssertTrue(report.isValid, report.issues.map(\.message).joined(separator: " | "))
        XCTAssertEqual(report.package?.manifest.id, "com.redstoneinvente.tests.hello")
    }

    func testCustomCIValidatorRejectsExecutableContent() throws {
        let root = try makeCustomCIPackage(manifest: customCIManifestJSON(), interface: #"{"expanded":{"type":"Text","text":"Safe"}}"#)
        defer { try? FileManager.default.removeItem(at: root) }
        let scripts = root.appendingPathComponent("scripts", isDirectory: true)
        try FileManager.default.createDirectory(at: scripts, withIntermediateDirectories: true)
        try "print(\'nope\')".write(to: scripts.appendingPathComponent("main.py"), atomically: true, encoding: .utf8)
        let report = HaloCIPackageValidator.validatePackage(at: root)
        XCTAssertFalse(report.isValid)
        XCTAssertTrue(report.issues.contains { $0.message.contains("Executable/script") })
    }

    func testCustomCIValidatorRejectsUndeclaredProtectedBinding() throws {
        let root = try makeCustomCIPackage(
            manifest: customCIManifestJSON(),
            interface: #"{"expanded":{"type":"Text","text":"{{ media.title }}"}}"#
        )
        defer { try? FileManager.default.removeItem(at: root) }
        let report = HaloCIPackageValidator.validatePackage(at: root)
        XCTAssertFalse(report.isValid)
        XCTAssertTrue(report.issues.contains { $0.message.contains("Media.ReadState") })
    }

    func testCustomCIValidatorAcceptsDeclaredPermissionActionAndTrigger() throws {
        let manifest = customCIManifestJSON(permissions: ["Media.ReadState", "Media.Control"])
        let root = try makeCustomCIPackage(
            manifest: manifest,
            interface: #"{"expanded":{"type":"VStack","children":[{"type":"Text","text":"{{ media.title }}"},{"type":"Button","text":"Play","accessibilityLabel":"Play or pause media","action":{"id":"media.playPause"}}]}}"#,
            triggers: #"{"match":"any","triggers":[{"type":"mediaPlaying","bool":true}]}"#
        )
        defer { try? FileManager.default.removeItem(at: root) }
        let report = HaloCIPackageValidator.validatePackage(at: root)
        XCTAssertTrue(report.isValid, report.issues.map(\.message).joined(separator: " | "))
    }

    func testCustomCIValidatorRejectsUnknownComponentsAndTraversal() throws {
        let root = try makeCustomCIPackage(
            manifest: customCIManifestJSON(),
            interface: #"{"expanded":{"type":"RawSwiftUIView","source":"asset:../secret.png"}}"#
        )
        defer { try? FileManager.default.removeItem(at: root) }
        let report = HaloCIPackageValidator.validatePackage(at: root)
        XCTAssertFalse(report.isValid)
        XCTAssertTrue(report.issues.contains { $0.message.contains("Unsupported component") })
    }

    func testCustomCIValidatorRejectsUnsupportedSchemaAndSDK() throws {
        let bad = #"{"schemaVersion":2,"sdkVersion":"9.9","id":"com.redstoneinvente.tests.hello","name":"Hello CI","author":"Tests","version":"1.0.0","minimumHaloVersion":"1.0.0","entryInterface":"interface.json","description":"","permissions":[],"capabilities":[],"supportedSurfaces":["notch"],"supportedStates":["expanded"]}"#
        let root = try makeCustomCIPackage(manifest: bad, interface: #"{"expanded":{"type":"Text","text":"Hello"}}"#)
        defer { try? FileManager.default.removeItem(at: root) }
        let report = HaloCIPackageValidator.validatePackage(at: root)
        XCTAssertFalse(report.isValid)
        XCTAssertTrue(report.issues.contains { $0.path.contains("schemaVersion") })
        XCTAssertTrue(report.issues.contains { $0.path.contains("sdkVersion") })
    }

    func testClosedNotchLayoutMetricsEnforceOuterEdgeSafetyMargin() {
        var options = ClosedNotchOptions()
        options.horizontalPadding = 0
        options.sideMargin = 0
        options.outerMargin = 0
        let metrics = ClosedNotchLayoutMetrics(options: options, height: 40)

        XCTAssertEqual(options.contentOuterMargin, 17, accuracy: 0.001)
        XCTAssertEqual(metrics.normalCameraInset, 0, accuracy: 0.001)
        XCTAssertEqual(metrics.outerInset, 17, accuracy: 0.001)
        XCTAssertGreaterThan(metrics.renderingAllowance, 0)
    }

    func testClosedNotchPowerInheritsCanonicalCameraInsetUntilOverridden() {
        var options = ClosedNotchOptions()
        options.horizontalPadding = 10
        options.sideMargin = 6
        let metrics = ClosedNotchLayoutMetrics(options: options, height: 40)

        var power = PowerReactionOptions()
        XCTAssertEqual(metrics.cameraInset(power: power), metrics.normalCameraInset, accuracy: 0.001)

        power.notchMargin = 3
        XCTAssertEqual(metrics.cameraInset(power: power), 3, accuracy: 0.001)
    }

    func testClosedNotchResolverUsesSameVisibleMediaRuleForActivityPlacement() {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        var options = ClosedNotchOptions()
        options.left = .none
        options.right = .media

        let activity = LiveActivity(
            kind: .message,
            state: .active,
            title: "Message",
            updatedAt: now,
            expiresAt: now.addingTimeInterval(20),
            priority: 80,
            persistent: false,
            created: now
        )

        let visibleMedia = ClosedNotchContentResolver.resolve(
            options: options,
            activities: [activity],
            mediaVisible: true,
            preferences: ClosedNotchActivityPreferences(),
            now: now
        )
        XCTAssertEqual(visibleMedia.left, .activity)
        XCTAssertEqual(visibleMedia.right, .media)
        XCTAssertEqual(visibleMedia.activity?.id, activity.id)

        let hiddenMedia = ClosedNotchContentResolver.resolve(
            options: options,
            activities: [activity],
            mediaVisible: false,
            preferences: ClosedNotchActivityPreferences(),
            now: now
        )
        XCTAssertEqual(hiddenMedia.left, .none)
        XCTAssertEqual(hiddenMedia.right, .activity)
    }

    func testClosedNotchResolverRespectsAutoPresentAndBluetoothSidePreferences() {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        var options = ClosedNotchOptions()
        options.left = .clock
        options.right = .none

        let bluetooth = LiveActivity(
            kind: .bluetooth,
            state: .active,
            title: "Bluetooth connected",
            detail: "Headphones",
            updatedAt: now,
            expiresAt: now.addingTimeInterval(10),
            priority: 90,
            persistent: false,
            created: now
        )

        var preferences = ClosedNotchActivityPreferences()
        preferences.bluetoothPreferredSide = "Left"
        let left = ClosedNotchContentResolver.resolve(
            options: options,
            activities: [bluetooth],
            mediaVisible: false,
            preferences: preferences,
            now: now
        )
        XCTAssertEqual(left.left, .activity)
        XCTAssertEqual(left.right, .none)

        preferences.autoPresent = false
        let disabled = ClosedNotchContentResolver.resolve(
            options: options,
            activities: [bluetooth],
            mediaVisible: false,
            preferences: preferences,
            now: now
        )
        XCTAssertEqual(disabled.left, .clock)
        XCTAssertEqual(disabled.right, .none)
        XCTAssertEqual(disabled.activity?.id, bluetooth.id)
    }

    func testClosedNotchResolverFiltersDisabledBluetoothAndSchedulesRealExpiry() {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let bluetooth = LiveActivity(
            kind: .bluetooth,
            state: .active,
            title: "Bluetooth connected",
            updatedAt: now,
            expiresAt: now.addingTimeInterval(4),
            priority: 90,
            persistent: false,
            created: now
        )
        let message = LiveActivity(
            kind: .message,
            state: .active,
            title: "Message",
            updatedAt: now,
            expiresAt: now.addingTimeInterval(9),
            priority: 70,
            persistent: false,
            created: now
        )

        var preferences = ClosedNotchActivityPreferences()
        preferences.bluetoothConnected = false
        XCTAssertEqual(
            ClosedNotchContentResolver.primaryActivity(
                in: [bluetooth, message],
                preferences: preferences,
                now: now
            )?.id,
            message.id
        )
        XCTAssertEqual(
            ClosedNotchContentResolver.nextExpiry(
                in: [bluetooth, message],
                preferences: preferences,
                now: now
            ),
            message.expiresAt
        )
    }

    private func customCIManifestJSON(permissions: [String] = []) -> String {
        let permissionJSON = permissions.map { "\"\($0)\"" }.joined(separator: ",")
        return """
        {"schemaVersion":1,"sdkVersion":"0.1","id":"com.redstoneinvente.tests.hello","name":"Hello CI","author":"Tests","version":"1.0.0","minimumHaloVersion":"1.0.0","entryInterface":"interface.json","description":"Test package","permissions":[\(permissionJSON)],"capabilities":[],"supportedSurfaces":["notch"],"supportedStates":["closed","expanded"]}
        """
    }

    private func makeCustomCIPackage(manifest: String, interface: String, triggers: String? = nil) throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathExtension("haloCI")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try manifest.write(to: root.appendingPathComponent("manifest.json"), atomically: true, encoding: .utf8)
        try interface.write(to: root.appendingPathComponent("interface.json"), atomically: true, encoding: .utf8)
        if let triggers { try triggers.write(to: root.appendingPathComponent("triggers.json"), atomically: true, encoding: .utf8) }
        return root
    }
}

final class SimpleNotchLayoutTests: XCTestCase {
    func testEveryWidgetCombinationStaysInOneRowAndTrimsOnlyOverflow() {
        let widgets = SimpleNotchSettings.availableWidgets
        for size in SimpleNotchSize.allCases {
            for style in SimpleNotchWidgetStyle.allCases {
                for mask in 1..<(1 << widgets.count) {
                    let enabled = widgets.enumerated().compactMap { mask & (1 << $0.offset) != 0 ? $0.element : nil }
                    var settings = SimpleNotchSettings()
                    settings.widgets = enabled
                    settings.size = size
                    settings.styles = Dictionary(uniqueKeysWithValues: enabled.map { ($0.rawValue, style) })

                    for availableWidth in [480.0, 744, 1000, 1480] {
                        let fitted = SimpleNotchMetrics.fittingSettings(
                            settings: settings,
                            availableWidth: availableWidth,
                            hardwareWidth: 244
                        )
                        let layout = SimpleNotchMetrics.arrangement(
                            settings: settings,
                            availableWidth: availableWidth,
                            hardwareWidth: 244
                        )

                        XCTAssertEqual(layout.rows.count, 1)
                        XCTAssertEqual(layout.rows.first ?? [], fitted.widgets)
                        XCTAssertGreaterThanOrEqual(layout.width, 244)
                        XCTAssertLessThanOrEqual(layout.width, availableWidth)

                        let contentWidth = SimpleNotchMetrics.requiredContentWidth(settings: fitted)
                        XCTAssertLessThanOrEqual(contentWidth, layout.width + 0.001)

                        if SimpleNotchMetrics.fits(
                            settings: settings,
                            availableWidth: availableWidth,
                            hardwareWidth: 244
                        ) {
                            XCTAssertEqual(fitted.widgets, enabled)
                        }
                    }
                }
            }
        }
    }

    func testSingleWidgetRetractsButAlwaysCoversHardware() {
        for size in SimpleNotchSize.allCases {
            var settings = SimpleNotchSettings()
            settings.widgets = [.timer]
            settings.size = size
            for hardware in [0.0, 214, 280, 340] {
                let layout = SimpleNotchMetrics.arrangement(settings: settings, availableWidth: 1400, hardwareWidth: hardware)
                XCTAssertEqual(layout.rows.count, 1)
                XCTAssertEqual(layout.width, max(hardware, SimpleNotchMetrics.closedPillWidth(size),
                    SimpleNotchMetrics.widgetWidth(size) + 2 * SimpleNotchMetrics.horizontalPadding(size)))
            }
        }
    }

    func testMonthCalendarSetsRowHeightAndEmptySettingsStillShowClock() {
        var settings = SimpleNotchSettings()
        settings.widgets = [.clock, .calendar]
        settings.styles = [ModuleID.calendar.rawValue: .glass]
        let layout = SimpleNotchMetrics.arrangement(settings: settings, availableWidth: 1000)
        XCTAssertEqual(
            layout.height,
            SimpleNotchMetrics.calendarMonthHeight(.standard)
                + SimpleNotchMetrics.openTopPadding(.standard)
                + SimpleNotchMetrics.openBottomPadding(.standard)
        )
        settings.widgets = []
        XCTAssertEqual(SimpleNotchMetrics.arrangement(settings: settings, availableWidth: 1000).rows, [[.clock]])
    }

    func testEverySimpleStyleUsesTheSameVerticalFootprint() {
        for size in SimpleNotchSize.allCases {
            let expected = SimpleNotchMetrics.widgetHeight(size)

            for widget in SimpleNotchSettings.availableWidgets {
                for style in SimpleNotchWidgetStyle.allCases where style.supports(widget: widget) {
                    XCTAssertEqual(
                        SimpleNotchMetrics.height(for: widget, style: style, size: size),
                        expected,
                        "Expected \(widget.rawValue) / \(style.rawValue) to keep the shared Simple height"
                    )
                }
            }

            var compact = SimpleNotchSettings()
            compact.size = size
            compact.widgets = [.clock, .calendar, .timer, .media]

            var rich = compact
            rich.styles = [
                ModuleID.clock.rawValue: .romanDial,
                ModuleID.calendar.rawValue: .yearOverview,
                ModuleID.timer.rawValue: .pomodoroRing,
                ModuleID.media.rawValue: .vinylDeck
            ]

            XCTAssertEqual(
                SimpleNotchMetrics.expandedBodyHeight(settings: compact),
                SimpleNotchMetrics.expandedBodyHeight(settings: rich)
            )
        }
    }

    func testSimpleSharedHeightStaysCompact() {
        XCTAssertEqual(SimpleNotchMetrics.widgetHeight(.standard), 112)
        XCTAssertEqual(SimpleNotchMetrics.widgetHeight(.medium), 126)
        XCTAssertEqual(SimpleNotchMetrics.widgetHeight(.big), 144)
        XCTAssertEqual(SimpleNotchMetrics.openTopPadding(.standard), 0)
    }

    func testSpecializedSimpleStylesStayOnTheirIntendedWidgets() {
        var settings = SimpleNotchSettings()
        settings.widgets = [.clock, .calendar, .timer, .media]
        settings.styles = [
            ModuleID.clock.rawValue: .flipClock,
            ModuleID.calendar.rawValue: .yearOverview,
            ModuleID.timer.rawValue: .segmentDisplay,
            ModuleID.media.rawValue: .vinylDeck
        ]

        let normalized = settings.normalized()
        XCTAssertEqual(normalized.style(for: .clock), .flipClock)
        XCTAssertEqual(normalized.style(for: .calendar), .yearOverview)
        XCTAssertEqual(normalized.style(for: .timer), .segmentDisplay)
        XCTAssertEqual(normalized.style(for: .media), .vinylDeck)
        XCTAssertEqual(SimpleNotchWidgetStyle.clockCases.count, 7)
        XCTAssertEqual(SimpleNotchWidgetStyle.calendarCases.count, 5)
        XCTAssertEqual(SimpleNotchWidgetStyle.timerCases.count, 6)
        XCTAssertEqual(SimpleNotchWidgetStyle.mediaCases.count, 6)
        XCTAssertEqual(SimpleNotchWidgetStyle.coreCases, [.clean, .glass, .vibrant])
        XCTAssertTrue(SimpleNotchWidgetStyle.eventCard.supports(widget: .calendar))
        XCTAssertFalse(SimpleNotchWidgetStyle.eventCard.supports(widget: .clock))
        XCTAssertTrue(SimpleNotchWidgetStyle.romanDial.supports(widget: .clock))
        XCTAssertFalse(SimpleNotchWidgetStyle.romanDial.supports(widget: .calendar))
        XCTAssertTrue(SimpleNotchWidgetStyle.pomodoroRing.supports(widget: .timer))
        XCTAssertFalse(SimpleNotchWidgetStyle.pomodoroRing.supports(widget: .calendar))
        XCTAssertTrue(SimpleNotchWidgetStyle.vinylDeck.supports(widget: .media))
        XCTAssertFalse(SimpleNotchWidgetStyle.vinylDeck.supports(widget: .timer))
        XCTAssertGreaterThan(
            SimpleNotchMetrics.width(for: .timer, style: .segmentDisplay, size: .standard),
            SimpleNotchMetrics.width(for: .timer, style: .clean, size: .standard)
        )
        XCTAssertGreaterThan(
            SimpleNotchMetrics.width(for: .media, style: .streamBar, size: .standard),
            SimpleNotchMetrics.width(for: .media, style: .clean, size: .standard)
        )
    }

    func testLegacyGlassOptionsDecodeMissingNewOpticalFields() throws {
        let legacy = Data(#"{"clarity":0.91,"frost":0.22,"lightAbsorption":0.08,"chromaticShift":0.03,"tint":{"red":0.7,"green":0.8,"blue":0.9,},"tintAmount":0.02,"highlight":0.1,"edgeDepth":0.05}"#.utf8)
        let decoded = try JSONDecoder().decode(GlassOptions.self, from: legacy)

        XCTAssertEqual(decoded.clarity, 0.91, accuracy: 0.0001)
        XCTAssertEqual(decoded.frost, 0.22, accuracy: 0.0001)
        XCTAssertEqual(decoded.refraction, GlassOptions().refraction, accuracy: 0.0001)
    }

    func testLegacyVisualWorkspaceItemDecodesWhenNewFieldsAreMissing() throws {
        let legacy = Data(#"{"kind":"module","module":"clock","sizing":{"mode":"Flexible","minimumWidth":80,"preferredWidth":260,"maximumWidth":900,"minimumHeight":44,"preferredHeight":150,"maximumHeight":700}}"#.utf8)
        let decoded = try JSONDecoder().decode(OpenNotchItem.self, from: legacy)

        XCTAssertEqual(decoded.module, .clock)
        XCTAssertFalse(decoded.hidden)
        XCTAssertEqual(decoded.presentation, .automatic)
        XCTAssertEqual(decoded.interactions, OpenNotchInteractions())
    }

    func testLegacyWidgetStyleDecodesWithoutNewDesignSystemFields() throws {
        let legacy = Data(#"{"fontFamily":"System","customFont":"Helvetica Neue","weight":"Regular","fontSize":18,"textColor":{"red":1,"green":1,"blue":1},"accentColor":{"red":0.4,"green":0.7,"blue":1},"backgroundColor":{"red":0,"green":0,"blue":0},"backgroundOpacity":0.12,"padding":10,"cornerRadius":12,"width":240,"minimumHeight":80,"showTitle":false}"#.utf8)
        let decoded = try JSONDecoder().decode(WidgetStyle.self, from: legacy)

        XCTAssertEqual(decoded.fontSize, 18, accuracy: 0.0001)
        XCTAssertFalse(decoded.showTitle)
        XCTAssertNil(decoded.layoutMode)
        XCTAssertNil(decoded.elementStyles)
    }

    @MainActor
    func testWorkspaceStoreRecoversLastKnownGoodPayloadInsteadOfOverwritingIt() throws {
        let suite = "HaloCoreTests.persistence.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        var good = WorkspaceSettings()
        good.notes = "keep me"
        let goodData = try JSONEncoder().encode(good)
        defaults.set(goodData, forKey: "workspace.v1.backup")
        defaults.set(Data("{broken".utf8), forKey: "workspace.v1")

        let store = WorkspaceStore(defaults: defaults)

        XCTAssertEqual(store.settings.notes, "keep me")
        XCTAssertEqual(defaults.data(forKey: "workspace.v1.recovery"), Data("{broken".utf8))
        XCTAssertEqual(defaults.data(forKey: "workspace.v1"), goodData)
    }

}


final class MusicWidgetTests: XCTestCase {
    func testRankingsAndPeriods() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let rows = [MusicListen(title: "A", artist: "One", started: now.addingTimeInterval(-60), seconds: 100, play: true),
                    MusicListen(title: "B", artist: "One", started: now.addingTimeInterval(-120), seconds: 200, play: false),
                    MusicListen(title: "C", artist: "Two", started: now.addingTimeInterval(-40 * 86400), seconds: 900, play: true)]
        var options = TopMusicOptions()
        XCTAssertEqual(MusicRanking.rank(rows, options: options, now: now).first?.title, "B")
        options.metric = .plays
        XCTAssertEqual(MusicRanking.rank(rows, options: options, now: now).first?.title, "A")
        options.grouping = .artists
        XCTAssertEqual(MusicRanking.rank(rows, options: options, now: now).first?.seconds, 300)
        options.period = .all; options.metric = .time
        XCTAssertEqual(MusicRanking.rank(rows, options: options, now: now).first?.title, "Two")
        options.count = 99
        XCTAssertEqual(options.normalized().count, 5)
    }
    func testSamplesExcludePauseSleepAndCountOnce() {
        var accumulator = MusicListeningAccumulator()
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        func sample(_ offset: Double, _ playing: Bool = true, _ key: String = "a") -> MusicListen? {
            accumulator.sample(title: "A", artist: "One", key: key, playing: playing, at: now.addingTimeInterval(offset))
        }
        XCTAssertNil(sample(0))
        var plays = 0
        for offset in stride(from: 5.0, through: 40.0, by: 5) { if sample(offset)?.play == true { plays += 1 } }
        XCTAssertEqual(plays, 1)
        XCTAssertNil(sample(45, false))
        XCTAssertNil(sample(50))
        XCTAssertEqual(sample(55)?.seconds, 5)
        XCTAssertNil(sample(1000))
        XCTAssertNil(sample(1005, true, "b"))
        XCTAssertEqual(sample(1010, true, "b")?.seconds, 5)
    }
    func testOldArtworkAndWidgetSettingsDecode() throws {
        let artwork = try JSONDecoder().decode(ClosedArtworkOptions.self, from: Data("{\"enabled\":true,\"mode\":\"cover\",\"side\":\"automatic\",\"size\":28,\"padding\":0,\"margin\":7,\"vinylRPM\":8,\"backgroundOpacity\":0.32}".utf8))
        XCTAssertNil(artwork.coverStyle)
        var value = ClosedNotchWidgetStyle(); value.topMusic = TopMusicOptions()
        let encoded = try JSONEncoder().encode(value)
        XCTAssertEqual(try JSONDecoder().decode(ClosedNotchWidgetStyle.self, from: encoded), value)
        var old = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        old.removeValue(forKey: "topMusic")
        XCTAssertNil(try JSONDecoder().decode(ClosedNotchWidgetStyle.self, from: JSONSerialization.data(withJSONObject: old)).topMusic)
        var invalid = artwork; invalid.coverTilt = .infinity
        XCTAssertThrowsError(try invalid.validated())
    }
}


final class AudioCIMusicWidgetTests: XCTestCase {
    func testAudioCIReservesClosedNotchStripOnlyOutsideFullAreaMode() {
        // SurfaceView allocates max(40, compactHeight) above the Music CI in the VStack.
        // The requested expanded window must contain BOTH the strip and the music body.
        XCTAssertEqual(
            AudioCIExpandedSurfaceSizing.compactStripReservation(
                usesFullNotchArea: false, compactHeight: 28
            ), 40
        )
        XCTAssertEqual(
            AudioCIExpandedSurfaceSizing.compactStripReservation(
                usesFullNotchArea: false, compactHeight: 62
            ), 62
        )
        XCTAssertEqual(
            AudioCIExpandedSurfaceSizing.compactStripReservation(
                usesFullNotchArea: true, compactHeight: 62
            ), 0
        )
    }

    func testAudioCIPreferredHeightIncludesStripMarginsAndNeverClampsAt700() {
        let normal = AudioCIExpandedSurfaceSizing.requestedHeight(
            contentHeight: 300, topInset: 20, bottomMargin: 18,
            usesFullNotchArea: false, compactHeight: 44
        )
        let full = AudioCIExpandedSurfaceSizing.requestedHeight(
            contentHeight: 300, topInset: 20, bottomMargin: 18,
            usesFullNotchArea: true, compactHeight: 44
        )
        XCTAssertEqual(full, 338)
        XCTAssertEqual(normal, 382)
        XCTAssertEqual(normal - full, 44)
        XCTAssertEqual(
            AudioCIExpandedSurfaceSizing.requestedHeight(
                contentHeight: 680, topInset: 30, bottomMargin: 35,
                usesFullNotchArea: false, compactHeight: 40
            ), 785
        )
        XCTAssertEqual(
            AudioCIExpandedSurfaceSizing.requestedHeight(
                contentHeight: 20, topInset: 5, bottomMargin: 0,
                usesFullNotchArea: false, compactHeight: 24
            ), 150
        )
    }

    func testLegacyPreferencesKeepArtworkAndNoRankings() throws {
        let old = try JSONDecoder().decode(ContextMusicOptions.self, from: Data("{\"showArtwork\":true}".utf8))
        XCTAssertEqual(old.resolvedForegroundArtwork, .cover)
        XCTAssertNil(old.artworkTreatment)
        XCTAssertEqual(old.topMusicReservedHeight, 0)
    }
    func testAudioPreferencesRoundTripWithSharedModels() throws {
        var music = ContextMusicOptions()
        music.foregroundArtwork = .floating
        var treatment = ClosedArtworkOptions(); treatment.coverStyle = .jewel; treatment.coverTilt = -20
        music.artworkTreatment = treatment
        music.showTopMusic = true
        var style = ClosedNotchWidgetStyle()
        var rankings = TopMusicOptions(); rankings.metric = .plays; rankings.grouping = .artists; rankings.period = .month; rankings.presentation = .chart
        style.topMusic = rankings; style.fontSize = 20; style.layout = .stacked
        music.topMusicStyle = style
        let validated = try music.validated()
        XCTAssertEqual(try JSONDecoder().decode(ContextMusicOptions.self, from: JSONEncoder().encode(validated)), validated)
        XCTAssertGreaterThan(validated.topMusicReservedHeight, 60)
        music.showTopMusic = false
        XCTAssertEqual(music.topMusicReservedHeight, 0)
    }
    func testNestedValidationRejectsBadNumbersAndClampsItemCounts() throws {
        var music = ContextMusicOptions(); var treatment = ClosedArtworkOptions()
        treatment.coverGlow = .infinity; music.artworkTreatment = treatment
        XCTAssertThrowsError(try music.validated())
        treatment.coverGlow = 4; music.artworkTreatment = treatment
        var style = ClosedNotchWidgetStyle(); var ranking = TopMusicOptions(); ranking.count = 400; style.topMusic = ranking; music.topMusicStyle = style
        let valid = try music.validated()
        XCTAssertEqual(valid.artworkTreatment?.coverGlow, 1)
        XCTAssertEqual(valid.topMusicStyle?.topMusic?.count, 5)
    }
}

final class ListeningArtworkTests: XCTestCase {
    func testArtistCoverFollowsSelectedMetric() {
        let now = Date()
        let listens = [MusicListen(title: "Long", artist: "Artist", started: now, seconds: 300, play: false), MusicListen(title: "Popular", artist: "Artist", started: now, seconds: 30, play: true)]
        var options = TopMusicOptions(); options.grouping = .artists
        XCTAssertEqual(MusicRanking.rank(listens, options: options, now: now).first?.artworkKey, MusicArtworkIdentity.key(title: "Long", artist: "Artist"))
        options.metric = .plays
        XCTAssertEqual(MusicRanking.rank(listens, options: options, now: now).first?.artworkKey, MusicArtworkIdentity.key(title: "Popular", artist: "Artist"))
    }
    func testLegacyListeningOptionsEnableArtAndColors() throws {
        var options = TopMusicOptions(); options.artworkEnabled = nil; options.albumColors = nil
        let decoded = try JSONDecoder().decode(TopMusicOptions.self, from: JSONEncoder().encode(options))
        XCTAssertTrue(decoded.showsArtwork); XCTAssertTrue(decoded.usesAlbumColors)
        XCTAssertGreaterThan(decoded.presentationHeight(fontSize: 14, rich: true), decoded.presentationHeight(fontSize: 14, rich: false))
    }
    @MainActor func testArtworkSurvivesRelaunchAndClear() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let image = NSImage(size: NSSize(width: 20, height: 20))
        image.lockFocus(); NSColor.systemPink.setFill(); NSRect(x: 0, y: 0, width: 20, height: 20).fill(); image.unlockFocus()
        let cache = MusicArtworkCache(directory: folder)
        let key = "../../album"
        await cache.store(image: image, colors: [], key: key)
        let relaunched = MusicArtworkCache(directory: folder)
        let saved = await relaunched.load(key: key)
        XCTAssertNotNil(saved.flatMap { NSImage(data: $0.data) })
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path).count, 1)
        relaunched.clear()
        let removed = await relaunched.load(key: key)
        XCTAssertNil(removed)
    }
}

final class TouchpadNotchTests: XCTestCase {
    private func config() -> TouchpadNotchSettings {
        var value = TouchpadNotchSettings()
        value.enabled = true; value.hasSpot = true; value.x = 0.5; value.y = 0.5
        return value
    }
    private let finger = TouchpadNotchRecognizer.Contact(id: 1, x: 0.5, y: 0.5)

    func testHoldFiresOnceUntilFullRelease() {
        var recognizer = TouchpadNotchRecognizer()
        let settings = config()
        for tick in 0..<5 {
            XCTAssertFalse(recognizer.update(contacts: [finger], pressure: nil, timestamp: Double(tick) / 10, isOpen: false, settings: settings))
        }
        XCTAssertTrue(recognizer.update(contacts: [finger], pressure: nil, timestamp: 0.5, isOpen: false, settings: settings))
        XCTAssertFalse(recognizer.update(contacts: [finger], pressure: nil, timestamp: 1, isOpen: true, settings: settings))
        XCTAssertFalse(recognizer.update(contacts: [], pressure: nil, timestamp: 1.1, isOpen: true, settings: settings))
        for tick in 12...16 {
            XCTAssertFalse(recognizer.update(contacts: [finger], pressure: nil, timestamp: Double(tick) / 10, isOpen: true, settings: settings))
        }
        XCTAssertTrue(recognizer.update(contacts: [finger], pressure: nil, timestamp: 1.8, isOpen: true, settings: settings))
    }

    func testLeavingSpotAndChangingFingerRestartHold() {
        var recognizer = TouchpadNotchRecognizer()
        var settings = config(); settings.openHold = 0.2
        XCTAssertFalse(recognizer.update(contacts: [finger], pressure: nil, timestamp: 0, isOpen: false, settings: settings))
        let outside = TouchpadNotchRecognizer.Contact(id: 1, x: 0.9, y: 0.9)
        XCTAssertFalse(recognizer.update(contacts: [outside], pressure: nil, timestamp: 0.1, isOpen: false, settings: settings))
        XCTAssertFalse(recognizer.update(contacts: [finger], pressure: nil, timestamp: 0.2, isOpen: false, settings: settings))
        let other = TouchpadNotchRecognizer.Contact(id: 2, x: 0.5, y: 0.5)
        XCTAssertFalse(recognizer.update(contacts: [other], pressure: nil, timestamp: 0.3, isOpen: false, settings: settings))
        XCTAssertFalse(recognizer.update(contacts: [other], pressure: nil, timestamp: 0.4, isOpen: false, settings: settings))
        XCTAssertTrue(recognizer.update(contacts: [other], pressure: nil, timestamp: 0.51, isOpen: false, settings: settings))
    }

    func testPressureFailsClosedAndMustRemainAboveThreshold() {
        var recognizer = TouchpadNotchRecognizer()
        var settings = config(); settings.minimumPressure = 0.5; settings.openHold = 0.2
        for (time, force) in [(0.0, nil), (0.1, 0.4), (0.2, 0.8), (0.3, nil), (0.4, 0.8), (0.5, 0.8)] as [(Double, Double?)] {
            XCTAssertFalse(recognizer.update(contacts: [finger], pressure: force, timestamp: time, isOpen: false, settings: settings))
        }
        XCTAssertTrue(recognizer.update(contacts: [finger], pressure: 0.8, timestamp: 0.61, isOpen: false, settings: settings))
    }

    func testMultiFingerGestureBlocksUntilAllFingersLift() {
        var recognizer = TouchpadNotchRecognizer()
        var settings = config(); settings.openHold = 0.1
        XCTAssertFalse(recognizer.update(contacts: [finger, finger], pressure: nil, timestamp: 0, isOpen: false, settings: settings))
        XCTAssertFalse(recognizer.update(contacts: [finger], pressure: nil, timestamp: 0.2, isOpen: false, settings: settings))
        XCTAssertFalse(recognizer.update(contacts: [finger], pressure: nil, timestamp: 0.4, isOpen: false, settings: settings))
        XCTAssertFalse(recognizer.update(contacts: [], pressure: nil, timestamp: 0.5, isOpen: false, settings: settings))
        XCTAssertFalse(recognizer.update(contacts: [finger], pressure: nil, timestamp: 0.6, isOpen: false, settings: settings))
        XCTAssertTrue(recognizer.update(contacts: [finger], pressure: nil, timestamp: 0.8, isOpen: false, settings: settings))
    }

    func testGapAndExternalSurfaceChangeRestartHold() {
        var recognizer = TouchpadNotchRecognizer()
        var settings = config(); settings.openHold = 0.2; settings.closeHold = 0.4
        XCTAssertFalse(recognizer.update(contacts: [finger], pressure: nil, timestamp: 0, isOpen: false, settings: settings))
        XCTAssertFalse(recognizer.update(contacts: [finger], pressure: nil, timestamp: 1, isOpen: false, settings: settings))
        XCTAssertFalse(recognizer.update(contacts: [finger], pressure: nil, timestamp: 1.1, isOpen: true, settings: settings))
        for time in [1.2, 1.3, 1.4] {
            XCTAssertFalse(recognizer.update(contacts: [finger], pressure: nil, timestamp: time, isOpen: true, settings: settings))
        }
        XCTAssertTrue(recognizer.update(contacts: [finger], pressure: nil, timestamp: 1.6, isOpen: true, settings: settings))
    }

    func testDisabledUnrecordedAndInvalidCoordinatesCannotActivate() {
        for settings in [TouchpadNotchSettings(), config()] {
            var recognizer = TouchpadNotchRecognizer()
            let invalid = TouchpadNotchRecognizer.Contact(id: 1, x: .nan, y: 0.5)
            XCTAssertFalse(recognizer.update(contacts: [invalid], pressure: 1, timestamp: 0, isOpen: false, settings: settings))
            XCTAssertFalse(recognizer.update(contacts: [invalid], pressure: 1, timestamp: 2, isOpen: false, settings: settings))
        }
    }

    func testDisabledAndUnrecordedSettingsRejectValidHold() {
        var disabled = config(); disabled.enabled = false
        var unrecorded = config(); unrecorded.hasSpot = false
        for settings in [disabled, unrecorded] {
            var recognizer = TouchpadNotchRecognizer()
            for tick in 0...10 {
                XCTAssertFalse(recognizer.update(contacts: [finger], pressure: 1, timestamp: Double(tick) / 10, isOpen: false, settings: settings))
            }
        }
    }

    func testSettingsRoundTripAndNormalize() throws {
        var settings = config()
        settings.deviceID = 123; settings.destination = .touchpadCI
        let data = try JSONEncoder().encode(settings)
        XCTAssertEqual(try JSONDecoder().decode(TouchpadNotchSettings.self, from: data), settings)
        settings.x = .infinity; settings.radius = -1; settings.openHold = .nan; settings.minimumPressure = 10
        let safe = settings.normalized()
        XCTAssertEqual(safe.x, 0.5); XCTAssertEqual(safe.radius, 0.02)
        XCTAssertEqual(safe.openHold, 0.5); XCTAssertEqual(safe.minimumPressure, 1)
    }

    func testBundledTouchpadPackageUsesExistingSDK() throws {
#if SWIFT_PACKAGE
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Halo/Resources/Touchpad.haloCI")
#else
        let root = try XCTUnwrap(Bundle.main.url(forResource: "Touchpad", withExtension: "haloCI"))
#endif
        let report = HaloCIPackageValidator.validatePackage(at: root)
        XCTAssertTrue(report.isValid, report.issues.map(\.message).joined(separator: " | "))
        XCTAssertEqual(report.package?.manifest.id, "com.halo.touchpad")
    }
}

final class TouchpadRecordingTests: XCTestCase {
    private let finger = TouchpadNotchRecognizer.Contact(id: 1, x: 0.4, y: 0.7)

    func testAppleInternalAndMagicTrackpadsAreRecognized() {
        XCTAssertTrue(TouchpadDeviceClassifier.isTrackpad(product: "Apple Internal Keyboard / Trackpad"))
        XCTAssertTrue(TouchpadDeviceClassifier.isTrackpad(product: "Magic Trackpad 2"))
        XCTAssertTrue(TouchpadDeviceClassifier.isTrackpad(product: "USB Touchpad"))
        XCTAssertFalse(TouchpadDeviceClassifier.isTrackpad(product: "Magic Mouse"))
        XCTAssertFalse(TouchpadDeviceClassifier.isTrackpad(product: "Touch Bar"))
    }

    func testRecordingAlreadyIdleDoesNotRequireAnEmptyFrame() {
        var recorder = TouchpadSpotRecorder()
        for tick in 0..<10 {
            XCTAssertNil(recorder.update(device: 7, contacts: [finger], time: Double(tick) / 10))
        }
        XCTAssertEqual(recorder.update(device: 7, contacts: [finger], time: 1), .init(device: 7, x: 0.4, y: 0.7))
    }

    func testFingerUsedToClickRecordMustLiftBeforeCapture() {
        var recorder = TouchpadSpotRecorder(touchingDevices: [7])
        for tick in 0...12 {
            XCTAssertNil(recorder.update(device: 7, contacts: [finger], time: Double(tick) / 10))
        }
        XCTAssertNil(recorder.update(device: 7, contacts: [], time: 1.3))
        for tick in 14..<24 {
            XCTAssertNil(recorder.update(device: 7, contacts: [finger], time: Double(tick) / 10))
        }
        XCTAssertNotNil(recorder.update(device: 7, contacts: [finger], time: 2.5))
    }

    func testIdleSecondDeviceCannotInterruptRecording() {
        var recorder = TouchpadSpotRecorder()
        for tick in 0..<10 {
            XCTAssertNil(recorder.update(device: 7, contacts: [finger], time: Double(tick) / 10))
            XCTAssertNil(recorder.update(device: 8, contacts: [], time: Double(tick) / 10))
        }
        XCTAssertNotNil(recorder.update(device: 7, contacts: [finger], time: 1))
    }

    func testMissingFramesCannotFinishRecording() {
        var recorder = TouchpadSpotRecorder()
        XCTAssertNil(recorder.update(device: 7, contacts: [finger], time: 0))
        XCTAssertNil(recorder.update(device: 7, contacts: [finger], time: 2))
        XCTAssertNil(recorder.update(device: 7, contacts: [finger], time: 2.1))
    }

    func testMovingOrAddingFingerRestartsRecording() {
        var recorder = TouchpadSpotRecorder()
        for tick in 0..<9 {
            XCTAssertNil(recorder.update(device: 7, contacts: [finger], time: Double(tick) / 10))
        }
        let moved = TouchpadNotchRecognizer.Contact(id: 1, x: 0.7, y: 0.7)
        XCTAssertNil(recorder.update(device: 7, contacts: [moved], time: 0.9))
        XCTAssertNil(recorder.update(device: 7, contacts: [moved, finger], time: 1))
        XCTAssertNil(recorder.update(device: 7, contacts: [moved], time: 1.1))
    }
}

final class TouchpadPressureTests: XCTestCase {
    func testForceUsesCalibratedReferenceAndClamps() {
        var filter = TouchpadPressureFilter()
        XCTAssertEqual(filter.update(force: 50, contact: 1, time: 0, reference: 100), 0.5)
        filter.reset()
        XCTAssertEqual(filter.update(force: 500, contact: 1, time: 0, reference: 100), 1)
        filter.reset()
        XCTAssertEqual(filter.update(force: 127.5, contact: 1, time: 0, reference: nil), 0.5)
    }

    func testForceSmoothsJitterAndReleasesImmediatelyAtZero() {
        var filter = TouchpadPressureFilter()
        _ = filter.update(force: 50, contact: 1, time: 0, reference: 100)
        let reading = filter.update(force: 100, contact: 1, time: 0.01, reference: 100)!
        XCTAssertGreaterThan(reading, 0.5); XCTAssertLessThan(reading, 1)
        XCTAssertEqual(filter.update(force: 0, contact: 1, time: 0.02, reference: 100), 0)
    }

    func testMissingInvalidAndNewContactCannotReuseForce() {
        var filter = TouchpadPressureFilter()
        _ = filter.update(force: 100, contact: 1, time: 0, reference: 100)
        XCTAssertNil(filter.update(force: nil, contact: 1, time: 0.01, reference: 100))
        XCTAssertNil(filter.update(force: .nan, contact: 1, time: 0.02, reference: 100))
        XCTAssertNil(filter.update(force: -1, contact: 1, time: 0.03, reference: 100))
        XCTAssertEqual(filter.update(force: 10, contact: 2, time: 0.04, reference: 100), 0.1)
    }

    func testLearnedPressureRequiresThreeSecondsOfSteadyPressure() {
        var learner = TouchpadPressureLearner()
        for tick in 0..<60 {
            XCTAssertNil(learner.update(force: 40, contact: 1, time: Double(tick) / 20))
        }
        XCTAssertEqual(learner.update(force: 40, contact: 1, time: 3), 40)
    }

    func testChangingFirmnessRestartsThreeSecondHold() {
        var learner = TouchpadPressureLearner()
        for tick in 0..<40 {
            XCTAssertNil(learner.update(force: 40, contact: 1, time: Double(tick) / 20))
        }
        XCTAssertNil(learner.update(force: 80, contact: 1, time: 2))
        XCTAssertEqual(learner.progress, 0)
        for tick in 41..<100 {
            XCTAssertNil(learner.update(force: 80, contact: 1, time: Double(tick) / 20))
        }
        XCTAssertEqual(learner.update(force: 80, contact: 1, time: 5), 80)
    }

    func testPressureLearningWaitsForReleaseAndResetsAfterLostInput() {
        var learner = TouchpadPressureLearner(waitingForRelease: true)
        XCTAssertNil(learner.update(force: 40, contact: 1, time: 0))
        XCTAssertNil(learner.update(force: 40, contact: 1, time: 2))
        XCTAssertNil(learner.update(force: nil, contact: nil, time: 2.1))
        XCTAssertNil(learner.update(force: 40, contact: 1, time: 2.2))
        XCTAssertNil(learner.update(force: 40, contact: 1, time: 4))
        XCTAssertEqual(learner.progress, 0)
        XCTAssertNil(learner.update(force: nil, contact: nil, time: 4.1))
    }

    func testPressureHysteresisDoesNotStartBelowThreshold() {
        var settings = TouchpadNotchSettings()
        settings.enabled = true; settings.hasSpot = true
        settings.minimumPressure = 0.5; settings.openHold = 0.2
        let finger = TouchpadNotchRecognizer.Contact(id: 1, x: settings.x, y: settings.y)
        var recognizer = TouchpadNotchRecognizer()
        for tick in 0...5 {
            XCTAssertFalse(recognizer.update(contacts: [finger], pressure: 0.48, timestamp: Double(tick) / 10, isOpen: false, settings: settings))
        }
        XCTAssertFalse(recognizer.update(contacts: [finger], pressure: 0.51, timestamp: 0.6, isOpen: false, settings: settings))
        XCTAssertFalse(recognizer.update(contacts: [finger], pressure: 0.49, timestamp: 0.7, isOpen: false, settings: settings))
        XCTAssertTrue(recognizer.update(contacts: [finger], pressure: 0.49, timestamp: 0.81, isOpen: false, settings: settings))
    }

    func testExistingSettingsWithoutPressureReferenceStillDecode() throws {
        let encoded = try JSONEncoder().encode(TouchpadNotchSettings())
        var json = try JSONSerialization.jsonObject(with: encoded) as! [String: Any]
        json.removeValue(forKey: "pressureReference")
        let decoded = try JSONDecoder().decode(TouchpadNotchSettings.self, from: JSONSerialization.data(withJSONObject: json))
        XCTAssertNil(decoded.pressureReference)
        XCTAssertEqual(decoded.minimumPressure, 0)
    }
}

final class TouchpadQuickActionTests: XCTestCase {
    func testExistingDestinationValuesRemainCompatible() throws {
        for destination in [TouchpadNotchSettings.Destination.notch, .touchpadCI] {
            var settings = TouchpadNotchSettings()
            settings.destination = destination
            let data = try JSONEncoder().encode(settings)
            XCTAssertEqual(try JSONDecoder().decode(TouchpadNotchSettings.self, from: data), settings)
        }
    }

    func testQuickActionsRoundTripAndRequireFreshTouch() throws {
        for action in TouchpadNotchSettings.Destination.allCases where !action.togglesSurface {
            var settings = TouchpadNotchSettings()
            settings.enabled = true
            settings.hasSpot = true
            settings.destination = action
            settings.openHold = 0.2
            settings.closeHold = 5
            XCTAssertEqual(try JSONDecoder().decode(TouchpadNotchSettings.self,
                from: JSONEncoder().encode(settings)), settings)
            let finger = TouchpadNotchRecognizer.Contact(id: 1, x: settings.x, y: settings.y)
            var recognizer = TouchpadNotchRecognizer()
            XCTAssertFalse(recognizer.update(contacts: [finger], pressure: nil, timestamp: 0, isOpen: false, settings: settings))
            XCTAssertTrue(recognizer.update(contacts: [finger], pressure: nil, timestamp: 0.21, isOpen: false, settings: settings))
            XCTAssertFalse(recognizer.update(contacts: [finger], pressure: nil, timestamp: 0.42, isOpen: false, settings: settings))
            XCTAssertFalse(recognizer.update(contacts: [], pressure: nil, timestamp: 0.5, isOpen: false, settings: settings))
            XCTAssertFalse(recognizer.update(contacts: [finger], pressure: nil, timestamp: 0.6, isOpen: false, settings: settings))
            XCTAssertTrue(recognizer.update(contacts: [finger], pressure: nil, timestamp: 0.81, isOpen: false, settings: settings))
        }
    }

    func testOnlyMediaActionsExposeTransportCommands() {
        XCTAssertEqual(TouchpadNotchSettings.Destination.playPause.mediaCommand, "playpause")
        XCTAssertEqual(TouchpadNotchSettings.Destination.nextTrack.mediaCommand, "next track")
        XCTAssertEqual(TouchpadNotchSettings.Destination.previousTrack.mediaCommand, "previous track")
        for action in [TouchpadNotchSettings.Destination.notch, .touchpadCI, .mute, .volumeDown, .volumeUp] {
            XCTAssertNil(action.mediaCommand)
        }
    }
}

final class TouchpadQuickGestureTests: XCTestCase {
    private func settings(_ action: TouchpadNotchSettings.Destination) -> TouchpadNotchSettings {
        var s = TouchpadNotchSettings(); s.enabled = true; s.hasSpot = true
        s.x = 0.5; s.y = 0.5; s.destination = action
        return s
    }
    private func finger(_ x: Double = 0.5, _ y: Double = 0.5) -> TouchpadNotchRecognizer.Contact {
        .init(id: 1, x: x, y: y)
    }
    func testTapFiresOnReleaseAndLongHoldDoesNot() {
        for action in [TouchpadNotchSettings.Destination.playPause, .mute] {
            var r = TouchpadQuickGestureRecognizer(); let s = settings(action)
            XCTAssertNil(r.update(contacts: [finger()], pressure: nil, timestamp: 0, settings: s))
            XCTAssertEqual(r.update(contacts: [], pressure: nil, timestamp: 0.15, settings: s), action)
            XCTAssertNil(r.update(contacts: [finger()], pressure: nil, timestamp: 1, settings: s))
            XCTAssertNil(r.update(contacts: [], pressure: nil, timestamp: 2, settings: s))
        }
    }
    func testSwipeSelectsDirectionOnceAndCanLeaveSpot() {
        for x in [0.35, 0.65] {
            var r = TouchpadQuickGestureRecognizer(); let s = settings(.nextTrack)
            XCTAssertNil(r.update(contacts: [finger()], pressure: nil, timestamp: 0, settings: s))
            XCTAssertEqual(r.update(contacts: [finger(x)], pressure: nil, timestamp: 0.1, settings: s), x > 0.5 ? .nextTrack : .previousTrack)
            XCTAssertNil(r.update(contacts: [finger(x)], pressure: nil, timestamp: 0.2, settings: s))
        }
    }
    func testVolumeSlideRepeatsAndReverses() {
        var r = TouchpadQuickGestureRecognizer(); let s = settings(.volumeUp)
        XCTAssertNil(r.update(contacts: [finger()], pressure: nil, timestamp: 0, settings: s))
        XCTAssertEqual(r.update(contacts: [finger(0.5, 0.54)], pressure: nil, timestamp: 0.1, settings: s), .volumeUp)
        XCTAssertEqual(r.update(contacts: [finger(0.5, 0.58)], pressure: nil, timestamp: 0.2, settings: s), .volumeUp)
        XCTAssertEqual(r.update(contacts: [finger(0.5, 0.53)], pressure: nil, timestamp: 0.3, settings: s), .volumeDown)
    }
    func testEnteringSpotAndMultipleFingersCannotArm() {
        var r = TouchpadQuickGestureRecognizer(); let s = settings(.playPause)
        XCTAssertNil(r.update(contacts: [finger(0.8)], pressure: nil, timestamp: 0, settings: s))
        XCTAssertNil(r.update(contacts: [finger()], pressure: nil, timestamp: 0.1, settings: s))
        XCTAssertNil(r.update(contacts: [], pressure: nil, timestamp: 0.2, settings: s))
        XCTAssertNil(r.update(contacts: [finger(), finger()], pressure: nil, timestamp: 1, settings: s))
        XCTAssertNil(r.update(contacts: [finger()], pressure: nil, timestamp: 1.1, settings: s))
        XCTAssertNil(r.update(contacts: [], pressure: nil, timestamp: 1.2, settings: s))
    }
    func testPressureAndRecordingReleaseGuard() {
        var r = TouchpadQuickGestureRecognizer(); var s = settings(.mute); s.minimumPressure = 0.8
        XCTAssertNil(r.update(contacts: [finger()], pressure: 0.2, timestamp: 0, settings: s))
        XCTAssertNil(r.update(contacts: [], pressure: nil, timestamp: 0.1, settings: s))
        r.requireRelease()
        XCTAssertNil(r.update(contacts: [finger()], pressure: 1, timestamp: 1, settings: s))
        XCTAssertNil(r.update(contacts: [], pressure: nil, timestamp: 1.1, settings: s))
        XCTAssertNil(r.update(contacts: [finger()], pressure: 1, timestamp: 2, settings: s))
        XCTAssertEqual(r.update(contacts: [], pressure: nil, timestamp: 2.1, settings: s), .mute)
    }
    func testOlderSettingsDefaultToQuickGestures() throws {
        var s = settings(.playPause); s.quickGestures = nil
        let decoded = try JSONDecoder().decode(TouchpadNotchSettings.self, from: JSONEncoder().encode(s))
        XCTAssertTrue(decoded.usesQuickGestures)
    }
}
