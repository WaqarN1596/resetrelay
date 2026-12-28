import SwiftUI
import ResetRadarCore

struct HistoryView: View {
    let events: [ResetEvent]
    @State private var filter: HistoryFilter = .all

    private enum HistoryFilter: String, CaseIterable, Identifiable {
        case all = "All"
        case regular = "Resets"
        case banked = "Banked"
        case limits = "Limits"
        var id: String { rawValue }
    }

    private var filtered: [ResetEvent] {
        switch filter {
        case .all: return events
        case .regular: return events.filter { $0.resetType == .regular }
        case .banked: return events.filter { $0.resetType == .banked }
        case .limits: return events.filter { $0.resetType == .limitChange }
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            Picker("Filter", selection: $filter) {
                ForEach(HistoryFilter.allCases) { f in
                    Text(f.rawValue).tag(f)
                }
            }
            .pickerStyle(.segmented)
            .padding(.horizontal, 14)
            .padding(.vertical, 10)

            Divider()

            if filtered.isEmpty {
                VStack(spacing: 6) {
                    Image(systemName: "clock")
                        .font(.title2)
                        .foregroundColor(.secondary)
                    Text("No events in this category yet.")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 48)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(filtered) { ev in
                            VStack(alignment: .leading, spacing: 4) {
                                HStack {
                                    Text(ev.resetType.displayName)
                                        .font(.caption2.weight(.semibold))
                                        .padding(.horizontal, 5)
                                        .padding(.vertical, 1.5)
                                        .background(badgeColor(for: ev.resetType).opacity(0.16))
                                        .foregroundColor(badgeColor(for: ev.resetType))
                                        .cornerRadius(4)

                                    Text(ev.classification.displayName)
                                        .font(.caption2)
                                        .foregroundColor(.secondary)

                                    Spacer()

                                    Text(DateParsing.relativeString(from: ev.eventTimestamp))
                                        .font(.caption2)
                                        .foregroundColor(.secondary)
                                }

                                if !ev.summary.isEmpty {
                                    Text(ev.summary)
                                        .font(.caption)
                                        .lineLimit(3)
                                        .fixedSize(horizontal: false, vertical: true)
                                }

                                HStack(spacing: 6) {
                                    Text(DateParsing.localDateTimeString(ev.eventTimestamp))
                                    if !ev.applicablePlans.isEmpty {
                                        Text("· \(ev.applicablePlans.joined(separator: ", "))")
                                    }
                                    Spacer()
                                    if let urlStr = ev.sourceURL, let url = TextSanitizer.safeExternalURL(urlStr) {
                                        Link("Source", destination: url)
                                    }
                                }
                                .font(.caption2)
                                .foregroundColor(.secondary)
                            }
                            .padding(.horizontal, 14)
                            .padding(.vertical, 9)

                            Divider()
                        }
                    }
                }
                .frame(height: 360)
            }
        }
    }

    private func badgeColor(for type: ResetType) -> Color {
        switch type {
        case .regular: return .green
        case .banked: return .orange
        case .limitChange: return .blue
        case .unknown: return .secondary
        }
    }
}
