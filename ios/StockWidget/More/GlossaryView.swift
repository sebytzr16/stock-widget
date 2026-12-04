import SwiftUI

struct GlossaryTerm: Identifiable {
    let id: String
    let title: String
    let definition: String
}

/// Plain-language definitions of the figures shown in the app, in display order.
enum Glossary {
    static let terms: [GlossaryTerm] = [
        GlossaryTerm(id: "market_cap", title: "Market capitalisation",
                     definition: "Market capitalisation: the share price times the number of shares outstanding. It measures the market value of a company, not the money invested in it."),
        GlossaryTerm(id: "pe_ratio", title: "P/E ratio",
                     definition: "Price-to-earnings ratio: the share price divided by earnings per share. A higher number means investors pay more for each unit of current earnings."),
        GlossaryTerm(id: "eps", title: "Earnings per share (EPS)",
                     definition: "A company's profit divided by its shares outstanding, usually over the last twelve months."),
        GlossaryTerm(id: "dividend_yield", title: "Dividend yield",
                     definition: "The annual dividend per share divided by the share price. It changes with the price and with the dividend itself."),
        GlossaryTerm(id: "ex_dividend", title: "Ex-dividend date",
                     definition: "The first day a share trades without the right to the next dividend. Buying on or after the ex-dividend date means the seller keeps that dividend."),
        GlossaryTerm(id: "cost_basis", title: "Cost basis",
                     definition: "What you paid for a holding, including fees, minus the cost of anything already sold."),
        GlossaryTerm(id: "weighted_average", title: "Weighted average cost",
                     definition: "A cost method where each purchase adds its cost to the total, so the average cost moves with later purchases rather than by first-in, first-out."),
        GlossaryTerm(id: "realized_gain", title: "Realized gain",
                     definition: "Profit or loss from shares you actually sold, measured against their cost basis. It is fixed once the sale is recorded."),
        GlossaryTerm(id: "unrealized_gain", title: "Unrealized gain",
                     definition: "Profit or loss on shares you still hold, based on the current price. It can still change."),
        GlossaryTerm(id: "time_weighted_return", title: "Time-weighted return",
                     definition: "A return that removes the effect of deposits and withdrawals, so it measures how the investments themselves performed."),
        GlossaryTerm(id: "money_weighted_return", title: "Money-weighted return",
                     definition: "A return that includes the timing and size of your deposits and withdrawals; also called the internal rate of return."),
        GlossaryTerm(id: "volatility", title: "Volatility",
                     definition: "How much a price moves around its average. Higher volatility means larger swings, in both directions."),
        GlossaryTerm(id: "beta", title: "Beta",
                     definition: "How much a share tends to move when the market moves. A beta above 1 suggests bigger swings than the market, below 1 smaller ones."),
        GlossaryTerm(id: "week52_range", title: "52-week range",
                     definition: "The lowest and highest price over the last 52 weeks, a simple view of how far the price has travelled."),
        GlossaryTerm(id: "volume", title: "Volume",
                     definition: "The number of shares traded in a period. Low volume can make a price easier to move."),
        GlossaryTerm(id: "value_traded", title: "Value traded",
                     definition: "Volume multiplied by the price: the approximate money that changed hands."),
        GlossaryTerm(id: "expense_ratio", title: "ETF expense ratio",
                     definition: "The yearly cost of an ETF or fund as a percentage of the amount invested, taken from the fund's assets."),
        GlossaryTerm(id: "aum", title: "Assets under management (AUM)",
                     definition: "The total value a fund or manager runs. It is not a measure of returns."),
        GlossaryTerm(id: "index", title: "Index",
                     definition: "A basket of instruments tracked as one number, such as the S&P 500. An index itself cannot be bought; funds track it."),
        GlossaryTerm(id: "split", title: "Share split",
                     definition: "A change in the number of shares without changing the value of the holding, such as 2:1. The price adjusts by the same ratio."),
        GlossaryTerm(id: "fx_rate", title: "Exchange rate",
                     definition: "The rate used to convert one currency into another. It moves constantly, so converted values are only as current as the rate."),
        GlossaryTerm(id: "net_contributions", title: "Net contributions",
                     definition: "Money you added minus money you withdrew. It is not profit; it is the capital you put in."),
        GlossaryTerm(id: "allocation", title: "Allocation",
                     definition: "How your money is divided between holdings, currencies, types or other groups."),
        GlossaryTerm(id: "diversification", title: "Diversification",
                     definition: "Spreading money across different holdings so no single one dominates the result. It reduces concentration, not risk itself."),
        GlossaryTerm(id: "herfindahl", title: "Herfindahl index",
                     definition: "A concentration measure: the sum of the squared weights of the holdings. 1.00 means a single holding; lower values mean a more even mix."),
        GlossaryTerm(id: "estimate", title: "Estimate",
                     definition: "A figure computed from past data or assumptions, not an announced amount. It can be wrong and is always labelled as an estimate."),
    ]

    /// Looks a term up by its stable id, for screens that explain one of their own figures.
    static func term(_ id: String) -> GlossaryTerm? { terms.first { $0.id == id } }

    static func matching(_ query: String) -> [GlossaryTerm] {
        let query = query.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty else { return terms }
        let inTitle = terms.filter { $0.title.localizedStandardContains(query) }
        let inText = terms.filter { !$0.title.localizedStandardContains(query) && $0.definition.localizedStandardContains(query) }
        return inTitle + inText
    }
}

struct GlossaryView: View {
    @State private var query = ""

    var body: some View {
        let terms = Glossary.matching(query)
        List {
            Section {
                ForEach(terms) { term in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(term.title).font(.headline)
                        Text(term.definition).font(.subheadline).foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 2)
                    .accessibilityElement(children: .combine)
                }
            } header: {
                if query.isEmpty {
                    Text("Plain-language definitions for the numbers in the app.").textCase(nil)
                }
            }
        }
        .overlay {
            if terms.isEmpty { ContentUnavailableView.search(text: query) }
        }
        .searchable(text: $query, prompt: "Search terms")
        .navigationTitle("Glossary")
        .navigationBarTitleDisplayMode(.inline)
    }
}
