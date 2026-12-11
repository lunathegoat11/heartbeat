import SwiftUI
import HeartbeatKit

/// How much of their AI plans someone has used, from Claude Code's and Codex's own logs on this Mac.
struct AIUsageView: View {
    @Environment(\.theme) private var theme
    @State private var usage: AIUsageSnapshot?
    nonisolated private static let reader = AIUsageReader()

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                if let usage {
                    claudeCode(usage.claudeCode)
                    if usage.codex.found {
                        codex(usage.codex)
                    }
                    Card(title: "Claude app and claude.ai") {
                        Text("Chats in the Claude app aren't logged on your Mac, so Heartbeat can't count them without signing in to your account, which it never does. Claude shows your usage in Settings › Usage.")
                            .font(.callout).foregroundStyle(.secondary)
                    }
                    Text("Read from log files on this Mac. Nothing is sent anywhere, and no passwords or tokens are used.")
                        .font(.caption).foregroundStyle(.tertiary)
                } else {
                    ProgressView().frame(maxWidth: .infinity)
                }
            }
            .padding()
        }
        .navigationTitle("AI Usage")
        .task {
            while !Task.isCancelled {
                usage = await Task.detached(priority: .utility) { Self.reader.read() }.value
                try? await Task.sleep(for: .seconds(30))
            }
        }
    }

    @ViewBuilder
    private func claudeCode(_ usage: ClaudeCodeUsage) -> some View {
        Card(title: "Claude Code", trailing: usage.sessionActive ? "session active" : nil) {
            if !usage.found {
                HStack(spacing: 16) {
                    ClawdView(mood: .sad)
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Claw'd misses you.").fontWeight(.medium)
                        Text("Claude Code hasn't been used on this Mac yet. Your usage shows up here once it has.")
                            .font(.callout).foregroundStyle(.secondary)
                    }
                }
            } else {
                HStack(alignment: .top, spacing: 24) {
                    UsageStat(title: "This 5-hour session", value: TokenCount.short(usage.session.total),
                              caption: usage.sessionResets.map { "resets \(Self.relative($0))" } ?? "no session running")
                    UsageStat(title: "Today", value: TokenCount.short(usage.today.total), caption: "\(usage.today.messages) replies")
                    UsageStat(title: "Last 7 days", value: TokenCount.short(usage.lastSevenDays.total),
                              caption: "\(usage.lastSevenDays.messages) replies")
                    Spacer(minLength: 0)
                    ClawdView(mood: .happy)
                }
                if let start = usage.sessionStart, let resets = usage.sessionResets {
                    ProgressView(value: min(1, Date().timeIntervalSince(start) / resets.timeIntervalSince(start))) {
                        Text("Session time used").font(.caption).foregroundStyle(.secondary)
                    }
                    .tint(theme.accent)
                }
                if !usage.sessionByModel.isEmpty {
                    HStack(spacing: 14) {
                        ForEach(usage.sessionByModel.sorted { $0.value > $1.value }, id: \.key) { model, tokens in
                            Text("\(model) \(TokenCount.short(tokens))").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                Text("Tokens are input, output and cache writes (cache reads this session: \(TokenCount.short(usage.session.cacheRead))). Anthropic doesn't publish exact plan limits, so for your exact percentage run /usage in Claude Code.")
                    .font(.caption).foregroundStyle(.tertiary)
            }
        }
    }

    @ViewBuilder
    private func codex(_ usage: CodexUsage) -> some View {
        Card(title: "Codex", trailing: usage.reportedAt.map { "as of \(Self.relative($0))" }) {
            if usage.primary == nil && usage.secondary == nil {
                Text("Codex hasn't reported its limits yet. They appear after your next Codex message.")
                    .font(.callout).foregroundStyle(.secondary)
            } else {
                ForEach(Array([usage.primary, usage.secondary].enumerated()), id: \.offset) { index, limit in
                    if let limit {
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text(Self.windowName(limit.windowMinutes, fallback: index == 0 ? "Short window" : "Weekly"))
                                    .fontWeight(.medium)
                                Spacer()
                                Text("\(Int(limit.usedPercent.rounded()))% used").monospacedDigit()
                                    .foregroundStyle(limit.usedPercent >= 90 ? .red : .primary)
                            }
                            ProgressView(value: min(1, limit.usedPercent / 100))
                                .tint(limit.usedPercent >= 90 ? .red : theme.accent)
                            if let resets = limit.resets {
                                Text("Resets \(Self.relative(resets))").font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        .font(.callout)
                    }
                }
                Text("These percentages are the ones Codex itself records.").font(.caption).foregroundStyle(.tertiary)
            }
        }
    }

    static func windowName(_ minutes: Int?, fallback: String) -> String {
        guard let minutes else { return fallback }
        if minutes >= 7 * 24 * 60 - 60 { return "Weekly" }
        if minutes % 60 == 0 { return "\(minutes / 60)-hour window" }
        return "\(minutes)-minute window"
    }

    static func relative(_ date: Date) -> String {
        date.formatted(.relative(presentation: .named))
    }
}

private struct UsageStat: View {
    var title: String
    var value: String
    var caption: String

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title.uppercased()).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            Text(value).font(.system(size: 26, weight: .semibold, design: .rounded)).monospacedDigit()
            Text(caption).font(.caption).foregroundStyle(.secondary)
        }
    }
}
