import SwiftUI
import UIKit

// These local choices preview presentation only. They never grant paid server entitlements.
enum NoviPreviewPlan: String, CaseIterable, Identifiable {
    case essentials, pro, max
    var id: String { rawValue }
    var title: String { rawValue.capitalized }
    var multiplier: Double {
        switch self { case .essentials: return 1; case .pro: return 2; case .max: return 4 }
    }
    var background: Color {
        switch self {
        case .essentials: return Color(red: 0.97, green: 0.98, blue: 1)
        case .pro: return Color(red: 0.04, green: 0.29, blue: 0.76)
        case .max: return Color(white: 0.055)
        }
    }
    var foreground: Color { self == .essentials ? Color(red: 0.05, green: 0.13, blue: 0.25) : .white }
    var accent: Color {
        self == .max ? Color(red: 0.84, green: 0.70, blue: 0.40) : (self == .pro ? .white : .blue)
    }
}

/// Exact approved card faces. All art/branding remains in the original bitmap.
/// Only personal fields are replaced when they differ from the approved sample.
@MainActor
private enum NoviApprovedMembershipArtwork {
    static let sampleName = "Ethan Inbar"
    static let sampleEmail = "inbarethan@gmail.com"
    static let source: UIImage? = {
        guard let url = NoviBuiltInLibraryNotebook.resource("NoviApprovedMembershipCards", extension: "png") else { return nil }
        return UIImage(contentsOfFile: url.path)
    }()
    static let bounds: [String: CGRect] = [
        "essentials": CGRect(x: 36, y: 58, width: 1008, height: 440),
        "pro": CGRect(x: 36, y: 519, width: 1008, height: 438),
        "max": CGRect(x: 36, y: 978, width: 1008, height: 440)
    ]
    static var cache: [String: UIImage] = [:]

    static func emailTop(for plan: String) -> CGFloat {
        switch plan { case "pro": return 240; case "max": return 238; default: return 244 }
    }

    static func image(for plan: String, replaceName: Bool, replaceEmail: Bool) -> UIImage? {
        let key = "\(plan)-\(replaceName)-\(replaceEmail)"
        if let cached = cache[key] { return cached }
        guard let source = source?.cgImage, let box = bounds[plan],
              let crop = source.cropping(to: box) else { return nil }
        let original = UIImage(cgImage: crop)
        // The approved sample account receives the literal, unmodified artwork.
        guard replaceName || replaceEmail else { cache[key] = original; return original }
        var fields: [CGRect] = []
        if replaceName { fields.append(CGRect(x: 56, y: 186, width: 296, height: 52)) }
        if replaceEmail { fields.append(CGRect(x: 56, y: emailTop(for: plan), width: 334, height: 44)) }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let size = CGSize(width: CGFloat(crop.width), height: CGFloat(crop.height))
        let result = UIGraphicsImageRenderer(size: size, format: format).image { renderer in
            original.draw(in: CGRect(origin: .zero, size: size))
            // Reconstruct only the two personal-field backgrounds from adjacent
            // pixels. Everything outside these rectangles is the approved image.
            for field in fields {
                for row in Int(field.minY)..<Int(field.maxY) {
                    guard let left = pixel(crop, x: Int(field.minX) - 2, y: row),
                          let right = pixel(crop, x: Int(field.maxX) + 2, y: row),
                          let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
                                                    colors: [left.cgColor, right.cgColor] as CFArray,
                                                    locations: [0, 1]) else { continue }
                    let context = renderer.cgContext
                    context.saveGState()
                    context.clip(to: CGRect(x: field.minX, y: CGFloat(row), width: field.width, height: 1))
                    context.drawLinearGradient(gradient,
                        start: CGPoint(x: field.minX - 2, y: CGFloat(row)),
                        end: CGPoint(x: field.maxX + 2, y: CGFloat(row)), options: [])
                    context.restoreGState()
                }
            }
        }
        cache[key] = result
        return result
    }

    private static func pixel(_ image: CGImage, x: Int, y: Int) -> UIColor? {
        guard let point = image.cropping(to: CGRect(x: CGFloat(x), y: CGFloat(y), width: 1, height: 1)) else { return nil }
        var rgba = [UInt8](repeating: 0, count: 4)
        let success = rgba.withUnsafeMutableBytes { bytes -> Bool in
            guard let context = CGContext(data: bytes.baseAddress, width: 1, height: 1,
                bitsPerComponent: 8, bytesPerRow: 4, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            context.draw(point, in: CGRect(x: 0, y: 0, width: 1, height: 1))
            return true
        }
        guard success else { return nil }
        return UIColor(red: CGFloat(rgba[0]) / 255, green: CGFloat(rgba[1]) / 255,
                       blue: CGFloat(rgba[2]) / 255, alpha: CGFloat(rgba[3]) / 255)
    }
}

struct NoviMembershipCard: View {
    var showsUsageLink = true
    @AppStorage("novi.safe.name") private var name = ""
    @AppStorage("novi.safe.email") private var email = ""
    @AppStorage("novi.account.name") private var accountName = ""
    @AppStorage("novi.account.email") private var accountEmail = ""
    @AppStorage("novi.development.planPreview.enabled") private var previewEnabled = false
    @AppStorage("novi.development.planPreview.plan") private var previewRaw = "essentials"
    private var plan: NoviPreviewPlan { previewEnabled ? (NoviPreviewPlan(rawValue: previewRaw) ?? .essentials) : .essentials }
    private var owner: String {
        let value = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty ? (accountName.isEmpty ? "Novi member" : accountName) : value
    }
    private var ownerEmail: String { email.isEmpty ? accountEmail : email }
    private var replaceName: Bool { owner != NoviApprovedMembershipArtwork.sampleName }
    private var replaceEmail: Bool { ownerEmail != NoviApprovedMembershipArtwork.sampleEmail }
    private var cardBounds: CGRect { NoviApprovedMembershipArtwork.bounds[plan.rawValue] ?? CGRect(x: 0, y: 0, width: 1008, height: 440) }

    var body: some View {
        GeometryReader { geometry in
            let scale: CGFloat = geometry.size.width / max(1, cardBounds.width)
            ZStack(alignment: .topLeading) {
                if let image = NoviApprovedMembershipArtwork.image(for: plan.rawValue, replaceName: replaceName, replaceEmail: replaceEmail) {
                    Image(uiImage: image)
                        .resizable().scaledToFit()
                        .frame(width: geometry.size.width, height: geometry.size.height)
                        .accessibilityHidden(true)
                    if replaceName {
                        Text(owner)
                            .font(.system(size: CGFloat(48) * scale, weight: .bold, design: .rounded))
                            .lineLimit(1).minimumScaleFactor(0.5)
                            .frame(width: CGFloat(375) * scale, height: CGFloat(58) * scale, alignment: .leading)
                            .position(x: CGFloat(245.5) * scale, y: CGFloat(214) * scale)
                    }
                    if replaceEmail {
                        Text(ownerEmail.isEmpty ? "Your Novi account" : ownerEmail)
                            .font(.system(size: CGFloat(32) * scale))
                            .lineLimit(1).minimumScaleFactor(0.5)
                            .frame(width: CGFloat(375) * scale, height: CGFloat(44) * scale, alignment: .leading)
                            .position(x: CGFloat(245.5) * scale,
                                      y: (NoviApprovedMembershipArtwork.emailTop(for: plan.rawValue) + CGFloat(22)) * scale)
                    }
                } else {
                    RoundedRectangle(cornerRadius: 20).fill(plan.background)
                    Text("Novi · \(plan.title)").font(.headline).padding(20)
                }
            }
            .foregroundStyle(plan == .essentials ? Color(red: 0.04, green: 0.08, blue: 0.16) : .white)
            .frame(width: geometry.size.width, height: geometry.size.height)
            .clipShape(RoundedRectangle(cornerRadius: geometry.size.width * 0.052, style: .continuous))
        }
        .aspectRatio(cardBounds.width / cardBounds.height, contentMode: .fit)
        .frame(maxWidth: 420)
        .frame(maxWidth: .infinity, alignment: .center)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Novi \(plan.title), \(owner), \(ownerEmail)\(previewEnabled ? ", development preview" : "")")
        .accessibilityHint(showsUsageLink ? "Open usage" : "Your membership")
    }
}

struct NoviDevelopmentPlanControls: View {
    @AppStorage("novi.development.planPreview.enabled") private var enabled = false
    @AppStorage("novi.development.planPreview.plan") private var plan = "essentials"
    var body: some View {
        Toggle("Development plan preview", isOn: $enabled)
        if enabled {
            Picker("Preview plan", selection: $plan) {
                ForEach(NoviPreviewPlan.allCases) { option in Text(option.title).tag(option.rawValue) }
            }
            .pickerStyle(.segmented)
            Text("Changes the card and preview usage allowance only. No purchase or paid access is granted. Turning this off restores your account’s Essentials display.")
                .font(.footnote).foregroundStyle(.secondary)
        }
    }
}

struct NoviUsageView: View {
    @StateObject private var usage = NoviCloudUsageModel()
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage("novi.account.email") private var accountEmail = ""
    @AppStorage("novi.development.planPreview.enabled") private var previewEnabled = false
    @AppStorage("novi.development.planPreview.plan") private var previewRaw = "essentials"
    private var displayPlan: NoviPreviewPlan { previewEnabled ? (NoviPreviewPlan(rawValue: previewRaw) ?? .essentials) : .essentials }
    var embedded = false


    var body: some View {
        Group {
            if embedded {
                content
            } else {
                NavigationStack { content }
            }
        }
    }

    private var content: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 30) {
                cloudUsage
                VStack(alignment: .leading, spacing: 16) {
                    NoviMembershipCard(showsUsageLink: false)
                    if previewEnabled {
                        Text("\(displayPlan.title) · Preview")
                            .font(.caption).foregroundStyle(Color.white.opacity(0.65))
                            .frame(maxWidth: .infinity, alignment: .center)
                    }
                    VStack(alignment: .leading, spacing: 14) {
                        Text("Included with \(displayPlan.title)").font(.headline)
                        Label("Unlimited notebooks and whiteboards", systemImage: "books.vertical")
                        Label("Writing, imports and image annotation", systemImage: "pencil.tip")
                        Label("Your saved lectures and study material", systemImage: "waveform")
                    }
                    .font(.subheadline)
                    .padding(22).frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color(white: 0.115), in: RoundedRectangle(cornerRadius: 26))
                }
                VStack(alignment: .leading, spacing: 12) {
                    Text("About your usage").font(.headline)
                    Text("These allowances are a preview. New limits and payments are not enabled.")
                    if let summary = usage.summary {
                        Text("Tracking began \(summary.trackingDate.formatted(date: .abbreviated, time: .shortened)). Earlier activity is not included.")
                        if summary.periods.contains(where: { $0.estimatedCalls > 0 }) {
                            Text("Some requests have an estimated cost because the provider did not return token totals.")
                        }
                    }
                    Text("Successful cloud study requests use a standard amount of allowance, with additional usage for larger requests. Local AI, recording and transcription are excluded. Cached answers do not use more allowance. One study task may involve several requests. Reset times use your local time zone.")
                }
                .font(.footnote).foregroundStyle(Color.white.opacity(0.65))
                .padding(.horizontal, 20)
                NavigationLink {
                    HelpView()
                } label: {
                    Label("Guides & support", systemImage: "questionmark.circle")
                        .font(.subheadline)
                }
                .padding(.horizontal, 20)
            }
            .padding(.horizontal, 20).padding(.vertical, 24)
            .frame(maxWidth: 1120)
            .frame(maxWidth: .infinity)
        }
        .foregroundStyle(.white)
        .background(Color.black)
        .toolbarColorScheme(.dark, for: .navigationBar)
        .toolbarBackground(Color.black, for: .navigationBar)
        .toolbarBackground(.visible, for: .navigationBar)
        .task(id: accountEmail) {
            usage.clear()
            await usage.refresh()
            while !Task.isCancelled {
                do { try await Task.sleep(nanoseconds: 60_000_000_000) }
                catch { return }
                if scenePhase == .active { await usage.refresh() }
            }
        }
        .refreshable { await usage.refresh() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { Task { await usage.refresh() } }
        }
        .navigationTitle("Usage and limits")
        .navigationBarTitleDisplayMode(.inline)
    }

    private var cloudUsage: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 8) {
                Text("AI usage limit").font(.title3.bold())
                Image(systemName: "info.circle").foregroundStyle(Color.white.opacity(0.65))
                    .accessibilityHidden(true)
                Spacer()
                Button { Task { await usage.refresh() } } label: {
                    Image(systemName: "arrow.clockwise").frame(width: 36, height: 36)
                }
                .buttonStyle(.plain).foregroundStyle(Color.white.opacity(0.65))
                .accessibilityLabel("Refresh usage").disabled(usage.loading)
            }
            .padding(.horizontal, 20)
            VStack(alignment: .leading, spacing: 0) {
                TimelineView(.periodic(from: .now, by: 60)) { context in
                    VStack(spacing: 0) {
                        if let summary = usage.summary {
                            if let period = summary.periods.first(where: { $0.kind == "window" }) {
                                NoviUsagePeriodRow(period: period, now: context.date, allowanceMultiplier: displayPlan.multiplier)
                            }
                            Divider().overlay(Color.white.opacity(0.12)).padding(.vertical, 22)
                            if let period = summary.periods.first(where: { $0.kind == "week" }) {
                                NoviUsagePeriodRow(period: period, now: context.date, allowanceMultiplier: displayPlan.multiplier)
                            }
                        } else {
                            NoviUsageEmptyRow(title: "10 hour usage limit", loading: usage.loading)
                            Divider().overlay(Color.white.opacity(0.12)).padding(.vertical, 22)
                            NoviUsageEmptyRow(title: "Weekly usage limit", loading: usage.loading)
                        }
                    }
                }
            }
            .padding(20)
            .background(Color(white: 0.115), in: RoundedRectangle(cornerRadius: 28))
            if let message = usage.message {
                Text(message).font(.footnote).foregroundStyle(Color.white.opacity(0.65))
                    .padding(.horizontal, 20)
            }
        }
    }
}
