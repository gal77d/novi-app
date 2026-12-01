import SwiftUI

/// Paragraph gaps and list-row gaps are independent from text line height.
struct NoviTeacherAnswerView: View {
    let text: String

    var body: some View {
        let blocks = NoviTeacherText.blocks(text)
        VStack(alignment: .leading, spacing: 16) {
            ForEach(blocks.indices, id: \.self) { index in
                switch blocks[index] {
                case .paragraph(let paragraph):
                    Text(paragraph)
                        .lineSpacing(4)
                        .fixedSize(horizontal: false, vertical: true)
                case .list(let items):
                    VStack(alignment: .leading, spacing: 11) {
                        ForEach(items.indices, id: \.self) { itemIndex in
                            HStack(alignment: .firstTextBaseline, spacing: 8) {
                                Text(items[itemIndex].marker)
                                    .frame(minWidth: 16, alignment: .trailing)
                                Text(items[itemIndex].text)
                                    .lineSpacing(4)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
