import SwiftUI

/// A lightweight chat typing bubble; no timer survives removal from the view.
struct NoviTypingIndicator: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var pulsing = false

    var body: some View {
        HStack(spacing: 6) {
            ForEach(0..<3) { index in
                Circle()
                    .fill(Color.secondary)
                    .frame(width: 7, height: 7)
                    .opacity(reduceMotion ? 0.7 : (pulsing ? 1 : 0.35))
                    .offset(y: reduceMotion ? 0 : (pulsing ? -3 : 0))
                    .animation(reduceMotion ? nil :
                        .easeInOut(duration: 0.45)
                        .repeatForever(autoreverses: true)
                        .delay(Double(index) * 0.16), value: pulsing)
            }
        }
        .padding(.horizontal, 15)
        .padding(.vertical, 13)
        .background(Color(uiColor: .secondarySystemBackground),
                    in: RoundedRectangle(cornerRadius: 15))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Novi is thinking")
        .onAppear { pulsing = true }
    }
}
