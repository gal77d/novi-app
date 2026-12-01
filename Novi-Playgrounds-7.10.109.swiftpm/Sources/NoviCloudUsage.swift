import SwiftUI

/// Subscription usage is a product allowance, separate from provider billing.
/// All tiers use the same calibrated workload weight, with Pro at twice and Max
/// at four times the Essentials allowance. Weekly usage uses the same counters.
/// Use server counters so refresh, relaunch and another device agree. Failed
/// and cached requests do not increment those counters. High-cost work can
/// consume more than the standard baseline; never conceal measured spend.
enum NoviStudyUsagePolicy {
    static let standardEssentialsWindowFraction = 0.01
    static let essentialsUsageWeight = 4.0
    static let weeklyFractionOfWindow = 0.5
    static let essentialsWindowCostAllowance = 300_000_000.0

    static func usedFraction(calls: Int, costNanoUSD: Double, kind: String,
                             allowanceNanoUSD: Double, multiplier: Double) -> Double {
        let tier = max(1, multiplier)
        let usageWeight = essentialsUsageWeight
        guard kind == "window" || kind == "week" else {
            return max(0, costNanoUSD) * usageWeight / max(1, allowanceNanoUSD * tier)
        }
        let periodScale = kind == "week" ? weeklyFractionOfWindow : 1.0
        let standard = Double(max(0, calls)) * standardEssentialsWindowFraction
        let measured = max(0, costNanoUSD) / essentialsWindowCostAllowance
        return max(standard, measured) * periodScale * usageWeight / tier
    }
}

struct NoviUsageSummary: Decodable {
    let version: Int
    let plan: String
    let enforced: Bool
    let serverTime: Double
    let trackedSince: Double
    let scope: String
    let periods: [NoviUsagePeriod]
    var trackingDate: Date { Date(timeIntervalSince1970: trackedSince / 1000) }
    var fetchedDate: Date { Date(timeIntervalSince1970: serverTime / 1000) }
}

struct NoviUsagePeriod: Decodable {
    let kind: String
    let starts: Double
    let ends: Double
    let costNanoUSD: Double
    let allowanceNanoUSD: Double
    let calls: Int
    let estimatedCalls: Int
    var fraction: Double { min(1, max(0, costNanoUSD / max(1, allowanceNanoUSD))) }
    var percentage: Int { Int(max(0, costNanoUSD / max(1, allowanceNanoUSD)) * 100) }
    var remaining: Int { max(0, 100 - percentage) }
    var resetDate: Date { Date(timeIntervalSince1970: ends / 1000) }
    var title: String {
        switch kind {
        case "window": return "10-hour usage"
        case "week": return "Weekly usage"
        default: return "This month"
        }
    }
}

@MainActor
final class NoviCloudUsageModel: ObservableObject {
    @Published private(set) var summary: NoviUsageSummary?
    @Published private(set) var message: String?
    @Published private(set) var loading = false
    private var generation = UUID()
    private var summaryIdentity: String?

    func clear() { generation = UUID(); summary = nil; message = nil; loading = false }

    func refresh() async {
        guard !loading else { return }
        let requestID = UUID()
        generation = requestID
        loading = true
        message = nil
        let stored = NoviHostedSessionStore.load()
        let storedIdentity = stored?.userID ?? stored?.email
        if storedIdentity != summaryIdentity { summary = nil; summaryIdentity = storedIdentity }
        defer { if generation == requestID { loading = false } }
        if NoviHostedSessionStore.load()?.isUsable != true {
            _ = await NoviHostedAuthClient.shared.restoreSessionProfile()
        }
        guard generation == requestID, !Task.isCancelled else { return }
        guard let session = NoviHostedSessionStore.load(), session.isUsable else {
            if NoviHostedSessionStore.load() == nil {
                summary = nil
                message = "Sign in to see your cloud usage."
            } else {
                message = "Could not reconnect to your account. Retry when connected. Last loaded figures, if shown, may be out of date."
            }
            return
        }
        let identity = session.userID ?? session.email
        if summaryIdentity != identity { summary = nil; summaryIdentity = identity }
        var request = URLRequest(url: NoviCloudAI.endpoint.deletingLastPathComponent().appendingPathComponent("usage"))
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.timeoutInterval = 15
        request.setValue("Bearer \(session.accessToken)", forHTTPHeaderField: "Authorization")
        do {
            var (data, response) = try await URLSession.shared.data(for: request)
            if (response as? HTTPURLResponse)?.statusCode == 401 {
                _ = await NoviHostedAuthClient.shared.restoreSessionProfile(forceRefresh: true)
                guard generation == requestID, !Task.isCancelled,
                      let renewed = NoviHostedSessionStore.load(), renewed.isUsable,
                      (renewed.userID ?? renewed.email) == identity else {
                    if generation == requestID && !Task.isCancelled {
                        message = "Your account could not reconnect. Retry when connected."
                    }
                    return
                }
                request.setValue("Bearer \(renewed.accessToken)", forHTTPHeaderField: "Authorization")
                (data, response) = try await URLSession.shared.data(for: request)
            }
            guard generation == requestID, !Task.isCancelled else { return }
            let current = NoviHostedSessionStore.load()
            guard (current?.userID ?? current?.email) == identity else { clear(); return }
            guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
            if http.statusCode == 401 || http.statusCode == 403 {
                message = "Your sign-in could not be verified. Retry or sign in again. Last loaded figures may be out of date."
                return
            }
            guard http.statusCode == 200, data.count < 32_000 else { throw URLError(.badServerResponse) }
            let value = try JSONDecoder().decode(NoviUsageSummary.self, from: data)
            guard value.version == 1, value.plan == "essentials", !value.enforced,
                  value.periods.count == 3, Set(value.periods.map(\.kind)) == Set(["window", "week", "month"]),
                  value.serverTime.isFinite, value.trackedSince.isFinite,
                  value.periods.allSatisfy({ $0.costNanoUSD.isFinite && $0.costNanoUSD >= 0 &&
                      $0.allowanceNanoUSD.isFinite && $0.allowanceNanoUSD > 0 &&
                      $0.starts.isFinite && $0.ends.isFinite && $0.ends > $0.starts &&
                      $0.calls >= 0 && $0.estimatedCalls >= 0 }) else { throw URLError(.cannotParseResponse) }
            summary = value
            message = "Updated " + value.fetchedDate.formatted(date: .abbreviated, time: .shortened)
        } catch {
            guard generation == requestID, !Task.isCancelled else { return }
            message = summary == nil
                ? "Usage is temporarily unavailable. Your saved work and AI features are unchanged."
                : "Could not refresh. The figures above are from the last successful update."
        }
    }
}

struct NoviUsagePeriodRow: View {
    let period: NoviUsagePeriod
    var now = Date()
    var allowanceMultiplier: Double = 1
    private var remainingFraction: Double {
        max(0, 1 - min(1, NoviStudyUsagePolicy.usedFraction(
            calls: period.calls, costNanoUSD: period.costNanoUSD, kind: period.kind,
            allowanceNanoUSD: period.allowanceNanoUSD, multiplier: allowanceMultiplier
        )))
    }
    private var remainingPercentage: Int { Int((remainingFraction * 100).rounded()) }
    private var resetText: String {
        if now >= period.resetDate { return "Refreshing usage…" }
        if period.kind == "window" {
            let minutes = max(1, Int(ceil(period.resetDate.timeIntervalSince(now) / 60)))
            let hours = minutes / 60
            let rest = minutes % 60
            if hours == 0 { return "Resets in \(minutes) min" }
            if rest == 0 { return "Resets in \(hours) \(hours == 1 ? "hour" : "hours")" }
            return "Resets in \(hours) hr \(rest) min"
        }
        return "Resets " + period.resetDate.formatted(.dateTime.weekday(.abbreviated).hour().minute())
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                Text(period.kind == "window" ? "10 hour usage limit" : "Weekly usage limit")
                    .font(.body)
                Spacer(minLength: 12)
                Text("\(remainingPercentage)% remaining")
                    .font(.body).foregroundStyle(Color.white.opacity(0.72)).monospacedDigit()
            }
            NoviRemainingUsageBar(fraction: remainingFraction)
            Text(resetText).font(.subheadline).foregroundStyle(Color.white.opacity(0.65))
        }
        .foregroundStyle(.white)
        .accessibilityElement(children: .combine)
    }
}

struct NoviRemainingUsageBar: View {
    let fraction: Double
    private let blue = Color(red: 0.20, green: 0.61, blue: 0.98)
    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .leading) {
                Capsule().fill(blue.opacity(0.17))
                Capsule().fill(blue)
                    .frame(width: max(0, geometry.size.width * min(1, max(0, fraction))))
            }
        }
        .frame(height: 8)
        .accessibilityHidden(true)
    }
}

struct NoviUsageEmptyRow: View {
    let title: String
    let loading: Bool
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(title)
                Spacer()
                Text("—").foregroundStyle(Color.white.opacity(0.65))
            }
            NoviRemainingUsageBar(fraction: 0)
            Text(loading ? "Loading usage…" : "Usage unavailable. Tap refresh to retry.")
                .font(.subheadline).foregroundStyle(Color.white.opacity(0.65))
        }
        .foregroundStyle(.white)
        .accessibilityElement(children: .combine)
    }
}
