import SwiftUI

enum MoreLinks {
    static let source = URL(string: "https://github.com/sebytzr16/stock-widget")!
    static let license = URL(string: "https://github.com/sebytzr16/stock-widget/blob/main/LICENSE")!
}

/// The app's own license and where its data comes from. The iOS app is built only with Apple's
/// system frameworks, so there are no library notices to show.
struct LicensesView: View {
    var body: some View {
        List {
            Section("This app") {
                NavigationLink {
                    ScrollView {
                        Text(Self.mit)
                            .font(.footnote.monospaced())
                            .textSelection(.enabled)
                            .frame(maxWidth: 640, alignment: .leading)
                            .padding()
                            .frame(maxWidth: .infinity)
                    }
                    .navigationTitle("MIT License")
                    .navigationBarTitleDisplayMode(.inline)
                } label: {
                    LicensesRow(title: "Stock Widget", detail: "MIT License, free and open source")
                }
                Link(destination: MoreLinks.license) {
                    Label("View the license on GitHub", systemImage: "arrow.up.right.square")
                }
            }
            Section("Libraries") {
                Text("The iOS app includes no third-party libraries. It is built with Apple's system frameworks only, and its icons are Apple's SF Symbols.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            Section("Market data") {
                LicensesRow(title: "Yahoo Finance",
                            detail: "Prices, charts, search and news from Yahoo Finance (unofficial endpoints); not affiliated; data may be delayed or inaccurate.")
                LicensesRow(title: "Coinbase",
                            detail: "Live crypto prices from Coinbase Exchange's public market data feed; not affiliated.")
            }
        }
        .navigationTitle("Licenses")
        .navigationBarTitleDisplayMode(.inline)
    }

    // The text of LICENSE at the root of the project.
    private static let mit = """
        MIT License

        Copyright (c) 2026 The Stock Widget contributors

        Permission is hereby granted, free of charge, to any person obtaining a copy \
        of this software and associated documentation files (the "Software"), to deal \
        in the Software without restriction, including without limitation the rights \
        to use, copy, modify, merge, publish, distribute, sublicense, and/or sell \
        copies of the Software, and to permit persons to whom the Software is \
        furnished to do so, subject to the following conditions:

        The above copyright notice and this permission notice shall be included in all \
        copies or substantial portions of the Software.

        THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR \
        IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY, \
        FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE \
        AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER \
        LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM, \
        OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE \
        SOFTWARE.
        """
}

private struct LicensesRow: View {
    let title: String
    let detail: String

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
            Text(detail).font(.footnote).foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
    }
}

/// The privacy summary from PRIVACY.md, describing what the iOS app does.
struct MorePrivacyView: View {
    var body: some View {
        List {
            Section {
                Text("Stock Widget has no accounts, no ads, no analytics and no crash reporting.")
            }
            Section("What stays on your device") {
                Text("Your watchlist, price alerts and settings, and any holdings, transactions and plans you enter, are saved in the app's private storage. The watchlist is also shared with the app's own home-screen widgets.")
                Text("If iCloud Backup or device transfer is turned on, iOS may include this data in the backups it makes of your device.")
                Text("In Backup & restore you can export your data to a location you choose through the iOS file picker, on this device or with a provider you select. Exports offer optional passphrase encryption; Stock Widget never saves the passphrase. The alert server address, its secret and this device's push token are never exported. A confirmed restore saves a copy of the data from before in the app's private storage.")
            }
            Section("What goes over the network") {
                Text("Yahoo Finance: prices, charts, search results and news headlines for the symbols in your watchlist, portfolio, widgets and alerts, and for the index strip, plus a live price stream while the app is open. Yahoo receives your IP address, the requested symbols and your search text.")
                Text("Coinbase: for crypto pairs that Coinbase lists, live prices come from its public market data feed. Coinbase receives your IP address and the pairs requested.")
                Text("Your own alert server, only if you set one up: the app sends it your alerts (symbols and price levels) and this device's push token, so it can notify you through Apple's push service while the app is closed.")
                Text("Quantities, cost basis, balances, transactions, plans and notes are never sent anywhere. Opening a news headline opens its link in your browser.")
            }
            Section("Permissions") {
                Text("Notifications: only for price alerts, and only requested when you create an alert or connect an alert server.")
                Text("Background refresh: lets iOS wake the app now and then to check your alerts.")
            }
        }
        .navigationTitle("Privacy")
        .navigationBarTitleDisplayMode(.inline)
    }
}

struct MoreAboutView: View {
    static var appName: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String
            ?? Bundle.main.object(forInfoDictionaryKey: "CFBundleName") as? String ?? "Stock Widget"
    }

    static var version: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
    }

    private var build: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "?"
    }

    var body: some View {
        List {
            Section {
                LabeledContent("App", value: Self.appName)
                LabeledContent("Version", value: Self.version)
                LabeledContent("Build", value: build)
            } footer: {
                Text("Prices come from Yahoo Finance and may be delayed. For information only, not investment advice. Stock Widget is not affiliated with Yahoo or Coinbase.")
            }
            Section {
                Link(destination: MoreLinks.source) {
                    LabeledContent {
                        Image(systemName: "arrow.up.right.square")
                    } label: {
                        Text("Source code")
                        Text("github.com/sebytzr16/stock-widget")
                    }
                }
            }
        }
        .navigationTitle("About")
        .navigationBarTitleDisplayMode(.inline)
    }
}
