import SwiftUI

/// 深蓝 #1B2F5D 主色、浅色卡片、跟随系统深浅色（界面以预览图为准）。
extension Color {
    static let brand = Color(red: 0x1B / 255.0, green: 0x2F / 255.0, blue: 0x5D / 255.0)
    static let cardBackground = Color(.secondarySystemGroupedBackground)
    static let pageBackground = Color(.systemGroupedBackground)
}

enum Format {
    static func size(_ bytes: Int64?) -> String? {
        guard let bytes, bytes > 0 else { return nil }
        // 十进制口径；10 MB 以下保留两位小数，避免 1.25 MB 被四舍五入成 1.3 MB
        let mb = Double(bytes) / 1_000_000.0
        if mb >= 1000 { return String(format: "%.2f GB", mb / 1000.0) }
        if mb >= 10 { return String(format: "%.1f MB", mb) }
        if mb >= 1 { return String(format: "%.2f MB", mb) }
        return String(format: "%.0f KB", Double(bytes) / 1000.0)
    }

    static func date(_ date: Date?) -> String? {
        guard let date else { return nil }
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "M月d日"
        return f.string(from: date)
    }

    static func fullDate(_ date: Date?) -> String? {
        guard let date else { return nil }
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "yyyy年M月d日"
        return f.string(from: date)
    }

    static func stars(_ stars: Int?) -> String? {
        guard let stars, stars > 0 else { return nil }
        if stars >= 10000 { return String(format: "★ %.1f万", Double(stars) / 10000.0) }
        if stars >= 1000 { return String(format: "★ %.1fk", Double(stars) / 1000.0) }
        return "★ \(stars)"
    }
}

/// 应用图标：远程图 + 首字占位，圆角方形。
struct AppIconView: View {
    var urlString: String?
    var name: String
    var size: CGFloat = 52

    var body: some View {
        Group {
            if let urlString, let url = URL(string: urlString) {
                AsyncImage(url: url) { phase in
                    switch phase {
                    case .success(let image):
                        image.resizable().scaledToFill()
                    default:
                        placeholder
                    }
                }
            } else {
                placeholder
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: size * 0.24, style: .continuous))
    }

    private var placeholder: some View {
        ZStack {
            Color.brand
            Text(String(name.prefix(1)))
                .font(.system(size: size * 0.42, weight: .bold, design: .rounded))
                .foregroundColor(.white)
        }
    }
}

/// 来源小标签（赖猫目录 / Polaris 目录 / 源名）
struct OriginTag: View {
    var text: String

    var body: some View {
        Text(text)
            .font(.caption2)
            .fontWeight(.medium)
            .foregroundColor(.brand)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(Color.brand.opacity(0.12))
            .clipShape(Capsule())
    }
}

/// 应用列表行（发现/搜索/收藏/源详情共用）
struct AppRow: View {
    var app: CatalogApp
    var trailingText: String? = nil
    var trailingFilled: Bool = false

    var body: some View {
        HStack(spacing: 12) {
            AppIconView(urlString: app.iconUrl, name: app.name)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(app.name)
                        .font(.body)
                        .fontWeight(.semibold)
                        .lineLimit(1)
                    OriginTag(text: app.originLabel)
                }
                if let summary = app.summary, !summary.isEmpty {
                    Text(summary)
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                }
                Text(metaLine)
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
            if let trailingText {
                Text(trailingText)
                    .font(.subheadline)
                    .fontWeight(.semibold)
                    .foregroundColor(trailingFilled ? .white : .brand)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 7)
                    .background(trailingFilled ? Color.brand : Color.brand.opacity(0.12))
                    .clipShape(Capsule())
            }
        }
        .padding(14)
        .background(Color.cardBackground)
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    private var metaLine: String {
        var parts: [String] = []
        if let version = app.version { parts.append(version) }
        if let size = Format.size(app.sizeBytes) { parts.append(size) }
        if let minOS = app.minOS { parts.append("iOS \(minOS)+") }
        if let stars = Format.stars(app.stars) { parts.append(stars) }
        if let date = Format.date(app.updatedAt) { parts.append(date) }
        return parts.joined(separator: "  ")
    }
}

/// 分区标题
struct SectionHeader: View {
    var title: String
    var subtitle: String? = nil

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title)
                .font(.title3)
                .fontWeight(.bold)
            Spacer()
            if let subtitle {
                Text(subtitle)
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
        }
    }
}

/// 空状态
struct EmptyHint: View {
    var icon: String
    var title: String
    var message: String

    var body: some View {
        VStack(spacing: 8) {
            Image(systemName: icon)
                .font(.system(size: 34))
                .foregroundColor(.secondary)
            Text(title)
                .font(.headline)
            Text(message)
                .font(.subheadline)
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 36)
        .padding(.horizontal, 24)
    }
}
