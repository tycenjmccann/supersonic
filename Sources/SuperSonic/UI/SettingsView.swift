// Settings: AWS, the voice, the eyes, where the display sits, and the
// shortcuts. Everything here is a name or a choice; nothing secret.
import AppKit
import SwiftUI

struct SettingsView: View {
    @ObservedObject var settings: AppSettings
    @ObservedObject var aws: AWSChoiceModel
    var onSetup: () -> Void = {}

    static let width: CGFloat = 560

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                MachMark(lineWidth: 1.8, colors: [Theme.Palette.you, Theme.Palette.sonic], tipColor: Theme.Palette.ink)
                    .frame(width: 30, height: 30)
                DisplayText("Settings", size: 18, tracking: 0.3).foregroundStyle(Theme.Palette.ink)
                Spacer()
            }
            SettingsSection(title: "AWS", note: "Used the next time you press Start.") {
                AWSChooser(model: aws, settings: settings)
            }
            HStack(alignment: .top, spacing: 28) {
                SettingsSection(title: "Voice", note: "How SuperSonic sounds.") {
                    Picker("Voice", selection: $settings.voice) {
                        ForEach(Catalog.voices) { voice in Text("\(voice.name)  ·  \(voice.language)").tag(voice.id) }
                    }
                    .labelsHidden()
                    .fixedSize()
                }
                SettingsSection(title: "Eyes", note: "The model that looks at a picture of the screen. \(visionNote)") {
                    Picker("Vision model", selection: $settings.visionModel) {
                        ForEach(visionModels) { model in Text(model.name).tag(model.id) }
                    }
                    .labelsHidden()
                    .fixedSize()
                }
            }
            SettingsSection(title: "Display", note: "Drag the display itself to put it anywhere. It opens on the screen your pointer is on.") {
                PlacementPicker(placement: $settings.placement)
            }
            SettingsSection(
                title: "Session log",
                note: "What was said and done in each session, with times, as a text file in \(SessionLog.standardFolder.path.replacingOccurrences(of: NSHomeDirectory(), with: "~")). Words only: never sound, never pictures. The newest \(SessionLogFormat.keep) are kept."
            ) {
                Toggle("Keep a session log on this Mac", isOn: $settings.keepsSessionLog)
                    .toggleStyle(.checkbox)
                    .font(Theme.Typeface.text(13))
                    .foregroundStyle(Theme.Palette.ink)
            }
            SettingsSection(
                title: "Notes",
                note: "What SuperSonic should know about this Mac, in your own words: which browser you use, what a command is called. Used from the next Start."
            ) {
                TextEditor(text: $settings.notes)
                    .font(Theme.Typeface.text(13))
                    .foregroundStyle(Theme.Palette.ink)
                    .scrollContentBackground(.hidden)
                    .padding(6)
                    .frame(height: 58)
                    .background(RoundedRectangle(cornerRadius: 8).fill(Theme.Palette.surface))
                    .overlay(RoundedRectangle(cornerRadius: 8).stroke(Theme.Palette.hairline))
                    .accessibilityLabel("Notes")
            }
            SettingsSection(title: "Shortcuts", note: settings.hotkeyProblem) {
                VStack(alignment: .leading, spacing: 9) {
                    ShortcutLine(caps: Keycaps(hotkey: settings.toggleHotkey), text: "Start or stop a session")
                    ShortcutLine(caps: Keycaps(hotkey: settings.muteHotkey), text: "Mute the microphone")
                    ShortcutLine(caps: EscapeTwice(), text: "Stop whatever it is doing")
                }
            }
            HStack {
                Button("Run Setup Again…", action: onSetup).buttonStyle(SonicButtonStyle(prominent: false))
                Spacer()
                Text("SuperSonic \(AppInfo.version)").font(Theme.Typeface.meta(10)).foregroundStyle(Theme.Palette.ink3)
            }
            .padding(.top, 22)
        }
        .padding(26)
        .frame(width: Self.width)
        .background(Theme.Palette.ground)
    }

    private var visionNote: String {
        (visionModels.first { $0.id == settings.visionModel }?.note).map { "\($0)." } ?? ""
    }

    /// A model id set by hand (`defaults write`) is still shown, so the picker is never blank.
    private var visionModels: [Catalog.VisionModel] {
        Catalog.visionModels.contains { $0.id == settings.visionModel }
            ? Catalog.visionModels
            : Catalog.visionModels + [Catalog.VisionModel(id: settings.visionModel, name: settings.visionModel, note: "Set by hand")]
    }
}

struct SettingsSection<Content: View>: View {
    let title: String
    let note: String?
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            FieldLabel(title).foregroundStyle(Theme.Palette.sonic)
            content
            if let note {
                Text(note)
                    .font(Theme.Typeface.text(11.5))
                    .foregroundStyle(Theme.Palette.ink3)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.top, 22)
    }
}

/// Where the display sits, picked on a small drawing of a screen.
struct PlacementPicker: View {
    @Binding var placement: HUDPlacement

    private static let screen = CGSize(width: 200, height: 112)
    private static let presets: [HUDAnchor] = [.topLeft, .topCenter, .topRight, .bottomLeft, .bottomCenter, .bottomRight]

    var body: some View {
        HStack(alignment: .center, spacing: 18) {
            ZStack(alignment: .topLeading) {
                RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Theme.Palette.well)
                RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Theme.Palette.hairline, lineWidth: 1)
                ForEach(Self.presets, id: \.self) { anchor in
                    Button {
                        placement = HUDPlacement(anchor: anchor)
                    } label: {
                        spot(selected: placement.anchor == anchor)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(anchor.name)
                    .position(point(for: anchor.unit ?? .zero))
                }
                if placement.anchor == .custom {
                    spot(selected: true).position(point(for: placement.unit)).allowsHitTesting(false)
                }
            }
            .frame(width: Self.screen.width, height: Self.screen.height)
            VStack(alignment: .leading, spacing: 4) {
                Text(placement.anchor.name).font(Theme.Typeface.text(13, .semibold)).foregroundStyle(Theme.Palette.ink)
                Text("Click a spot to move it there.").font(Theme.Typeface.text(12)).foregroundStyle(Theme.Palette.ink2)
            }
        }
    }

    /// A tiny pill: nose to the right, like the real one.
    private func spot(selected: Bool) -> some View {
        PillShape()
            .fill(selected ? AnyShapeStyle(Theme.brand) : AnyShapeStyle(Theme.Palette.ink3.opacity(0.35)))
            .frame(width: 38, height: 11)
            .padding(6)
            .contentShape(Rectangle())
    }

    /// The unit square has y growing upward (like the screen); the drawing has y growing downward.
    private func point(for unit: CGPoint) -> CGPoint {
        let inset = CGSize(width: 28, height: 14)
        return CGPoint(
            x: inset.width + (Self.screen.width - inset.width * 2) * unit.x,
            y: inset.height + (Self.screen.height - inset.height * 2) * (1 - unit.y))
    }
}

enum AppInfo {
    static var version: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev"
    }
}

@MainActor
final class SettingsWindowController: NSObject, NSWindowDelegate {
    private let settings: AppSettings
    private let aws: AWSChoiceModel
    private var window: NSWindow?
    var onSetup: (() -> Void)?

    init(settings: AppSettings, checker: AWSSignInChecking) {
        self.settings = settings
        aws = AWSChoiceModel(settings: settings, checker: checker)
    }

    func present() {
        if window == nil {
            let host = NSHostingView(rootView: SettingsView(settings: settings, aws: aws, onSetup: { [weak self] in self?.onSetup?() }))
            let window = NSWindow(
                contentRect: CGRect(origin: .zero, size: host.fittingSize), styleMask: [.titled, .closable], backing: .buffered,
                defer: false)
            window.title = "SuperSonic Settings"
            window.isReleasedWhenClosed = false
            window.contentView = host
            window.delegate = self
            self.window = window
        }
        guard let window else { return }
        settings.refreshSessionLog()
        aws.load()
        if !window.isVisible { Windows.center(window, on: Screens.underPointer()) }
        // The user asked for this window, so it may take the keyboard.
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    func close() { window?.close() }
}
