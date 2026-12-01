import SwiftUI

/// The app's existing rounded, heavy NOVI wordmark, shared by login and membership.
struct NoviBrandWordmark: View {
    var size: CGFloat = 25

    var body: some View {
        Text("NOVI")
            .font(.system(size: size, weight: .black, design: .rounded))
            .tracking(size * 0.12)
    }
}
