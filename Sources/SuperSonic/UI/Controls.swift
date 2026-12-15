// Buttons and small pieces shared by onboarding and Settings.
import AppKit
import SwiftUI

/// The one prominent button on a screen wears the brand; the rest are quiet outlines.
struct SonicButtonStyle: ButtonStyle {
    var prominent = true
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(Theme.Typeface.text(13, .semibold))
            .lineLimit(1)
            .fixedSize()
            .foregroundStyle(prominent ? Color.white : Theme.Palette.ink)
            .padding(.horizontal, 18)
            .frame(height: 34)
            .background {
                if prominent {
                    Capsule().fill(Theme.brand)
                } else {
                    Capsule().fill(Theme.Palette.surface)
                }
            }
            // Only the quiet button needs an edge. A rounded rectangle, not a Capsule: a stroked Capsule drew a stray
            // sliver at its round end in the off-screen pictures.
            .overlay(
                RoundedRectangle(cornerRadius: 17, style: .circular)
                    .strokeBorder(prominent ? Color.clear : Theme.Palette.hairline, lineWidth: 1))
            .shadow(color: prominent ? Theme.Palette.sonic.opacity(0.28) : .clear, radius: 8, y: 3)
            .opacity(isEnabled ? (configuration.isPressed ? 0.8 : 1) : 0.45)
            .contentShape(Capsule())
    }
}

/// A text-only button for the less important way out ("Skip for now").
struct QuietButtonStyle: ButtonStyle {
    var color: Color = Theme.Palette.ink2

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(Theme.Typeface.text(13, .medium))
            .lineLimit(1)
            .fixedSize()
            .foregroundStyle(color)
            .padding(.horizontal, 6)
            .frame(height: 34)
            .opacity(configuration.isPressed ? 0.6 : 1)
            .contentShape(Rectangle())
    }
}

/// A small upper-case label above a group of controls.
struct FieldLabel: View {
    let text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text.uppercased())
            .font(Theme.Typeface.meta(10))
            .tracking(0.8)
            .foregroundStyle(Theme.Palette.ink3)
    }
}

/// Profile, Region and whether a sign-in was found. The same block in onboarding and in Settings.
struct AWSChooser: View {
    @ObservedObject var model: AWSChoiceModel
    @ObservedObject var settings: AppSettings

    /// The picker cannot hold nil, so "no profile" travels as an empty name.
    private var profile: Binding<String> {
        Binding(get: { settings.awsProfile ?? "" }, set: { model.choose(profile: $0.isEmpty ? nil : $0) })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 18) {
                VStack(alignment: .leading, spacing: 6) {
                    FieldLabel("Profile")
                    Picker("Profile", selection: profile) {
                        Text("Default sign-in").tag("")
                        ForEach(model.profiles, id: \.self) { name in Text(name).tag(name) }
                    }
                    .labelsHidden()
                    .fixedSize()
                    .frame(width: 170, alignment: .leading)
                }
                VStack(alignment: .leading, spacing: 6) {
                    FieldLabel("Region")
                    regions
                }
            }
            signIn
        }
    }

    private var regions: some View {
        // Two to a row: every Region with Nova Sonic in view at once, no menu to open.
        let regions = Catalog.regions
        return Grid(horizontalSpacing: 6, verticalSpacing: 6) {
            ForEach(Array(stride(from: 0, to: regions.count, by: 2)), id: \.self) { start in
                GridRow {
                    ForEach(regions[start..<min(start + 2, regions.count)]) { region in
                        RegionChip(region: region, selected: settings.awsRegion == region.id) { model.choose(region: region.id) }
                    }
                }
            }
        }
    }

    @ViewBuilder private var signIn: some View {
        let report = model.report
        let found = report?.found ?? false
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 9) {
                Image(systemName: report == nil ? "ellipsis.circle" : (found ? "checkmark.seal.fill" : "exclamationmark.triangle.fill"))
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(report == nil ? Theme.Palette.ink3 : (found ? Theme.Palette.you : Theme.Palette.alert))
                    .frame(width: 18)
                Text(report.map { CommandText.plain($0.message) } ?? "Looking for an AWS sign-in on this Mac.")
                    .font(Theme.Typeface.text(12.5))
                    .foregroundStyle(Theme.Palette.ink)
                    .lineSpacing(2)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Button(model.checking ? "Checking" : "Check again") { model.check() }
                    .buttonStyle(QuietButtonStyle(color: Theme.Palette.you))
                    .frame(height: 18)
                    .disabled(model.checking)
            }
            if let report, !report.found {
                ForEach(CommandText.commands(in: report.message), id: \.self) { command in
                    CommandRow(command: command)
                }
            }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Theme.Palette.well))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder((report == nil || found) ? Theme.Palette.hairline : Theme.Palette.alert.opacity(0.5), lineWidth: 1))
    }
}

struct RegionChip: View {
    let region: Catalog.Region
    let selected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 1) {
                Text(region.id).font(Theme.Typeface.meta(10.5)).foregroundStyle(selected ? Theme.Palette.ink : Theme.Palette.ink2)
                Text(region.place).font(Theme.Typeface.text(10.5)).foregroundStyle(Theme.Palette.ink3)
            }
            .padding(.horizontal, 9)
            .frame(width: 116, height: 36, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(selected ? Theme.Palette.surface : Theme.Palette.well))
            .overlay {
                if selected {
                    RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(Theme.brand, lineWidth: 1.5)
                } else {
                    RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(Theme.Palette.hairline, lineWidth: 1)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(region.id), \(region.place)")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// A command to run in Terminal, with a button that copies it.
struct CommandRow: View {
    let command: String
    @State private var copied = false

    var body: some View {
        HStack(spacing: 8) {
            Text(command)
                .font(.system(size: 12, weight: .medium, design: .monospaced))
                .foregroundStyle(Theme.Palette.ink)
                .lineLimit(1)
                .truncationMode(.middle)
                .textSelection(.enabled)
            Spacer(minLength: 8)
            Button(copied ? "Copied" : "Copy") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(command, forType: .string)
                copied = true
            }
            .buttonStyle(QuietButtonStyle(color: Theme.Palette.you))
            .frame(height: 18)
        }
        .padding(.horizontal, 10)
        .frame(height: 30)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Theme.Palette.surface))
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Theme.Palette.hairline, lineWidth: 1))
        .padding(.leading, 27)
    }
}
