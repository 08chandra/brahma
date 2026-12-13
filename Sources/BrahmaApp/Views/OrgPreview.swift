import SwiftUI
import BrahmaAppModel

/// The org a new company would get: one mono line per seat, vacant seats dimmed and marked, with the seat counts above.
struct OrgPreviewView: View {
    let preview: OrgPreview?
    let agentCount: Int

    var body: some View {
        VStack(alignment: .leading, spacing: BrahmaTheme.spaceXS) {
            CapsLabel("Org preview")
            if let preview {
                Text(shown: Shown.engine("\(preview.total) in the shape · \(preview.seated) hired now · \(preview.vacant) vacant until work calls for them"))
                    .font(BrahmaTheme.monoSmall)
                    .foregroundStyle(BrahmaTheme.text1)
                ScrollView {
                    VStack(alignment: .leading, spacing: 1) {
                        ForEach(Array(preview.shownLines.enumerated()), id: \.offset) { _, line in
                            Text(shown: line)
                                .font(BrahmaTheme.monoSmall)
                                .foregroundStyle(line.text.localizedCaseInsensitiveContains("vacant") ? BrahmaTheme.text2 : BrahmaTheme.text0)
                                .lineLimit(1)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                    .padding(BrahmaTheme.spaceS)
                }
                .frame(height: 150)
                .background(BrahmaTheme.bg0)
                .overlay(RoundedRectangle(cornerRadius: BrahmaTheme.radius).strokeBorder(BrahmaTheme.line, lineWidth: 1))
            } else {
                Text(shown: agentCount == 0 ? .engine("An empty company: hire agents one at a time later.") : .engine("No preview for this size."))
                    .font(BrahmaTheme.monoSmall)
                    .foregroundStyle(BrahmaTheme.text2)
            }
        }
    }
}
