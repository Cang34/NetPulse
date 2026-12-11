import SwiftUI
import AppKit
import UniformTypeIdentifiers

// MARK: - Clipboard & File Export Helpers

enum ExportHelper {
    @MainActor
    static func copyToClipboard(_ text: String) {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(text, forType: .string)
    }

    @MainActor
    static func saveTextFile(content: String, defaultFilename: String, fileExtension: String) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = defaultFilename
        if let utType = UTType(filenameExtension: fileExtension) {
            panel.allowedContentTypes = [utType]
        }
        panel.canCreateDirectories = true
        if panel.runModal() == .OK, let url = panel.url {
            try? content.write(to: url, atomically: true, encoding: .utf8)
        }
    }
}

// MARK: - Reusable Badges & Cards

struct StatusBadge: View {
    let text: String
    let color: Color
    var icon: String? = nil

    var body: some View {
        HStack(spacing: 4) {
            if let icon = icon {
                Image(systemName: icon)
                    .font(.system(size: 10, weight: .semibold))
            }
            Text(text)
                .font(.system(size: 11, weight: .medium))
                .lineLimit(1)
        }
        .fixedSize(horizontal: true, vertical: false)
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .foregroundStyle(color)
        .background(color.opacity(0.13), in: Capsule())
        .overlay(Capsule().strokeBorder(color.opacity(0.28), lineWidth: 0.6))
    }
}

struct MetricTile: View {
    let title: String
    let value: String
    var subtitle: String? = nil
    var accent: Color = .primary

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Text(value)
                .font(.system(size: 17, weight: .semibold, design: .monospaced))
                .foregroundStyle(accent)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            if let subtitle = subtitle, !subtitle.isEmpty {
                Text(subtitle)
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
        }
        .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 11)
        .padding(.vertical, 9)
        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 10))
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.8)
        )
    }
}

struct SectionCard<Content: View>: View {
    let title: String
    var icon: String? = nil
    var trailing: AnyView? = nil
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                if let icon = icon {
                    Image(systemName: icon)
                        .foregroundStyle(.secondary)
                }
                Text(title)
                    .font(.headline)
                    .lineLimit(1)
                Spacer(minLength: 8)
                if let trailing = trailing {
                    trailing
                }
            }
            content
        }
        .padding(14)
        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 12))
        .overlay(
            RoundedRectangle(cornerRadius: 12)
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.8)
        )
    }
}

struct RoutingPathPill: View {
    let usedTUN: Bool
    let isFakeIP: Bool
    let interfaceName: String?
    let localIP: String?

    var body: some View {
        if isFakeIP {
            StatusBadge(text: "Fake-IP · TUN", color: .orange, icon: "exclamationmark.triangle.fill")
        } else if usedTUN {
            let suffix = [interfaceName, localIP].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " ")
            let label = suffix.isEmpty ? "经过 TUN" : "经过 TUN (\(suffix))"
            StatusBadge(text: label, color: .orange, icon: "shield.lefthalf.filled")
        } else {
            let suffix = [interfaceName, localIP].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " ")
            let label = suffix.isEmpty ? "已绕过 TUN" : "已绕过 TUN · \(suffix)"
            StatusBadge(text: label, color: .green, icon: "bolt.shield.fill")
        }
    }
}
