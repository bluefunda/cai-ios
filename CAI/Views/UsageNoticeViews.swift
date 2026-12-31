import SwiftUI

// MARK: - Usage warning and limit notice
// Above the composer, as on the web (RateLimitIndicator, UsageLimitNotice).

/// "You've used 90% of this session · resets at 6:40 PM" with View usage and a close button.
/// Closing hides that level for this window until it resets.
struct UsageWarningBanner: View {
    let warning: UsageWarning
    let onViewUsage: () -> Void
    let onDismiss: () -> Void

    private var color: Color { warning.level >= 90 ? BFColor.error : BFColor.warning }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: BFSpacing._2) {
                Text(UsageLimits.warningText(warning))
                    .font(BFFont.sidebarMeta)
                    .foregroundStyle(color)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Button("View usage", action: onViewUsage)
                    .font(BFFont.sidebarMeta)
                    .buttonStyle(.borderless)
                    .bfPointerHover()
                Button(action: onDismiss) {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .semibold))
                        .frame(width: 20, height: 20)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .accessibilityLabel("Dismiss usage warning")
            }
            ProgressView(value: min(warning.percent, 100), total: 100)
                .tint(color)
        }
        .padding(.horizontal, BFSpacing._4)
        .padding(.vertical, BFSpacing._2)
        .accessibilityIdentifier("usageWarningBanner")
    }
}

/// "You've reached your session limit — resets at 6:40 PM." with Upgrade (Free plans only),
/// Switch to Quick (when the next message isn't already Quick) and View usage.
struct UsageLimitNoticeView: View {
    let notice: UsageLimitNotice
    let canUpgrade: Bool
    let showsSwitchToQuick: Bool
    let onUpgrade: () -> Void
    let onSwitchToQuick: () -> Void
    let onViewUsage: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: BFSpacing._2) {
            Text(UsageLimits.limitText(notice))
                .font(BFFont.sidebarItemMed)
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: BFSpacing._2) {
                if canUpgrade {
                    Button("Upgrade", action: onUpgrade)
                        .buttonStyle(.borderedProminent)
                        .tint(BFColor.primary)
                        .accessibilityIdentifier("usageLimit.upgrade")
                }
                if notice.kind == .limit && showsSwitchToQuick {
                    Button("Switch to Quick", action: onSwitchToQuick)
                        .buttonStyle(.bordered)
                        .accessibilityIdentifier("usageLimit.quick")
                }
                Button("View usage", action: onViewUsage)
                    .buttonStyle(.borderless)
                    .accessibilityIdentifier("usageLimit.viewUsage")
            }
            .font(BFFont.sidebarMeta)
            .controlSize(.small)
        }
        .padding(BFSpacing._3)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(BFColor.surfaceRaised, in: RoundedRectangle(cornerRadius: BFRadius.lg))
        .overlay(RoundedRectangle(cornerRadius: BFRadius.lg)
            .stroke(notice.kind == .limit ? BFColor.error.opacity(0.5) : BFColor.warning.opacity(0.5)))
        .padding(.horizontal, BFSpacing._4)
        .padding(.bottom, BFSpacing._1)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("usageLimitNotice")
    }
}
