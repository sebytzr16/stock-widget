import SwiftUI

/// The More tab: links to other features (passed in by the app), then backup, settings,
/// the glossary and information about the app.
struct MoreTab<Extra: View>: View {
    private let extra: Extra

    init(@ViewBuilder extra: () -> Extra) {
        self.extra = extra()
    }

    var body: some View {
        NavigationStack {
            List {
                // Without extra rows the first section would show as an empty gap.
                if Extra.self != EmptyView.self {
                    Section { extra }
                }
                Section {
                    NavigationLink {
                        BackupView()
                    } label: {
                        MoreRow(title: "Backup & restore", detail: "Save your data to a file, or bring it back", symbol: "externaldrive")
                    }
                    NavigationLink {
                        SettingsView()
                    } label: {
                        MoreRow(title: "Settings", detail: "Appearance and notifications", symbol: "gearshape")
                    }
                    NavigationLink {
                        GlossaryView()
                    } label: {
                        MoreRow(title: "Glossary", detail: "What the numbers mean", symbol: "character.book.closed")
                    }
                }
                Section {
                    NavigationLink {
                        LicensesView()
                    } label: {
                        MoreRow(title: "Open-source licenses", detail: "MIT, free and open source", symbol: "doc.text")
                    }
                    NavigationLink {
                        MorePrivacyView()
                    } label: {
                        MoreRow(title: "Privacy", detail: "No accounts, no ads, no tracking", symbol: "hand.raised")
                    }
                    NavigationLink {
                        MoreAboutView()
                    } label: {
                        MoreRow(title: "About \(MoreAboutView.appName)", detail: "Version \(MoreAboutView.version)", symbol: "info.circle")
                    }
                } footer: {
                    Text("Data from Yahoo Finance, may be delayed. Not investment advice.")
                }
            }
            .navigationTitle("More")
        }
    }
}

struct MoreRow: View {
    let title: String
    let detail: String
    let symbol: String

    var body: some View {
        Label {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                Text(detail).font(.footnote).foregroundStyle(.secondary)
            }
        } icon: {
            Image(systemName: symbol)
        }
    }
}
