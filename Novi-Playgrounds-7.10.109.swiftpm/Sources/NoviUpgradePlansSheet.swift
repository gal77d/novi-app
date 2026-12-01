import SwiftUI

struct NoviUpgradePlansSheet: View {
    @Environment(\.dismiss) private var dismiss
    @AppStorage("novi.development.planPreview.enabled") private var previewEnabled = false
    @AppStorage("novi.development.planPreview.plan") private var previewRaw = "essentials"
    @State private var selected: NoviPreviewPlan = .essentials
    private var current: NoviPreviewPlan { previewEnabled ? (NoviPreviewPlan(rawValue: previewRaw) ?? .essentials) : .essentials }
    private func accent(_ plan: NoviPreviewPlan) -> Color {
        switch plan {
        case .essentials: return .cyan
        case .pro: return Color(red: 0.72, green: 0.80, blue: 0.40)
        case .max: return .purple
        }
    }
    var body: some View {
        VStack(spacing: 16) {
            HStack(alignment: .top) {
                Text("Choose the best plan for you").font(.largeTitle.bold())
                    .frame(maxWidth: .infinity, alignment: .leading)
                Button { dismiss() } label: {
                    Image(systemName: "xmark.circle.fill").font(.title2).foregroundStyle(.secondary)
                }.accessibilityLabel("Close plans")
            }.padding(.horizontal, 28).padding(.top, 28)
            Text("Swipe to compare Essentials, Pro and Max")
                .font(.subheadline).foregroundStyle(.secondary)
            TabView(selection: $selected) {
                ForEach(NoviPreviewPlan.allCases) { plan in
                    ScrollView {
                        planPanel(plan).padding(.horizontal, 28).padding(.bottom, 16)
                    }.tag(plan)
                }
            }
            .tabViewStyle(.page(indexDisplayMode: .never))
            HStack(spacing: 10) {
                ForEach(NoviPreviewPlan.allCases) { plan in
                    Button { withAnimation { selected = plan } } label: {
                        Circle().fill(selected == plan ? accent(plan) : Color.secondary.opacity(0.3))
                            .frame(width: 8, height: 8).padding(8)
                    }.accessibilityLabel("Show \(plan.title)")
                }
            }
            VStack(spacing: 10) {
                Button { dismiss() } label: {
                    Text(selected == current ? "Continue with \(current.title)" : "Continue with current plan")
                        .font(.headline).frame(maxWidth: .infinity, minHeight: 54)
                }.buttonStyle(.borderedProminent)
                Text("Pro and Max purchases aren’t available yet. Prices will appear when subscriptions launch.")
                    .font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
            }.padding(.horizontal, 28).padding(.bottom, 24)
        }
        .background(Color(uiColor: .systemGroupedBackground))
        .onAppear { selected = current }
    }
    private func planPanel(_ plan: NoviPreviewPlan) -> some View {
        VStack(alignment: .leading, spacing: 26) {
            HStack(alignment: .top) {
                Text(plan.title).font(.largeTitle.bold()).foregroundStyle(accent(plan))
                Spacer()
                VStack(alignment: .trailing, spacing: 6) {
                    Text(plan == .essentials ? "Included" : "Coming soon").font(.title3.bold())
                    if plan == current {
                        Text(previewEnabled ? "CURRENT PREVIEW" : "YOUR PLAN")
                            .font(.caption.bold()).padding(8)
                            .background(accent(plan).opacity(0.15), in: Capsule())
                    }
                }
            }
            Text(plan == .essentials ? "Capture your ideas and build your study space." :
                    plan == .pro ? "More AI support for your everyday learning." : "The largest allowance for intensive study.")
                .font(.title3)
            feature("Unlimited notebooks and whiteboards", icon: "books.vertical", plan: plan)
            feature("Import documents, write and annotate images", icon: "square.and.arrow.down", plan: plan)
            feature("Record lectures and keep your study materials", icon: "waveform", plan: plan)
            feature("Teacher, flashcards, Practice and generated visuals", icon: "sparkles", plan: plan)
            feature(plan == .essentials ? "Standard AI allowance" : "\(Int(plan.multiplier))× the Essentials AI allowance", icon: "chart.bar", plan: plan)
            Text("AI features use your ten-hour and weekly allowances.")
                .font(.footnote).foregroundStyle(.secondary)
        }
        .padding(28).frame(maxWidth: 620, alignment: .leading)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 24))
        .overlay(RoundedRectangle(cornerRadius: 24).strokeBorder(accent(plan), lineWidth: 3))
        .frame(maxWidth: .infinity)
    }
    private func feature(_ title: String, icon: String, plan: NoviPreviewPlan) -> some View {
        Label { Text(title).fixedSize(horizontal: false, vertical: true) } icon: {
            Image(systemName: icon).foregroundStyle(accent(plan)).frame(width: 28)
        }.font(.body)
    }
}
