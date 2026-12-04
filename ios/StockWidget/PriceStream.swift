import Foundation

/// Yahoo Finance's streaming price feed: one WebSocket that pushes a message per trade.
enum PriceStream {
    private static let url = URL(string: "wss://streamer.finance.yahoo.com/?version=2")!

    /// Subscribes to `symbols` and calls `onTick` for every price until cancelled or the socket fails.
    static func run(symbols: [String], onTick: @escaping @MainActor (String, Double) -> Void) async throws {
        var request = URLRequest(url: url)
        request.setValue("https://finance.yahoo.com", forHTTPHeaderField: "Origin")
        let socket = URLSession.shared.webSocketTask(with: request)
        socket.resume()
        defer { socket.cancel(with: .goingAway, reason: nil) }
        try await withTaskCancellationHandler {
            let body = try JSONSerialization.data(withJSONObject: ["subscribe": symbols])
            try await socket.send(.string(String(decoding: body, as: UTF8.self)))
            while !Task.isCancelled {
                let text: String
                switch try await socket.receive() {
                case .string(let string): text = string
                case .data(let data): text = String(decoding: data, as: UTF8.self)
                @unknown default: continue
                }
                if let tick = parse(text) { await onTick(tick.symbol, tick.price) }
            }
        } onCancel: {
            socket.cancel(with: .goingAway, reason: nil)
        }
    }

    /// A message is JSON wrapping a base64 protobuf (version 2), or the bare base64 (version 1).
    static func parse(_ text: String) -> (symbol: String, price: Double)? {
        var payload = text
        if text.hasPrefix("{") {
            guard let json = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any],
                  let message = json["message"] as? String else { return nil }
            payload = message
        }
        guard let data = Data(base64Encoded: payload) else { return nil }
        return decode([UInt8](data))
    }

    /// Reads field 1 (symbol) and field 2 (price, float) of Yahoo's PricingData message.
    static func decode(_ bytes: [UInt8]) -> (symbol: String, price: Double)? {
        var index = 0
        var symbol: String?
        var price: Float?

        func varint() -> UInt64? {
            var value: UInt64 = 0
            var shift: UInt64 = 0
            while index < bytes.count, shift < 64 {
                let byte = bytes[index]
                index += 1
                value |= UInt64(byte & 0x7F) << shift
                if byte & 0x80 == 0 { return value }
                shift += 7
            }
            return nil
        }

        while index < bytes.count {
            guard let tag = varint() else { return nil }
            let field = tag >> 3
            switch tag & 7 {
            case 0:
                guard varint() != nil else { return nil }
            case 1:
                index += 8
            case 2:
                guard let length = varint(), length <= UInt64(bytes.count - index) else { return nil }
                if field == 1 { symbol = String(decoding: bytes[index..<index + Int(length)], as: UTF8.self) }
                index += Int(length)
            case 5:
                guard index + 4 <= bytes.count else { return nil }
                if field == 2 {
                    let bits = UInt32(bytes[index]) | UInt32(bytes[index + 1]) << 8
                        | UInt32(bytes[index + 2]) << 16 | UInt32(bytes[index + 3]) << 24
                    price = Float(bitPattern: bits)
                }
                index += 4
            default:
                return nil
            }
        }
        // Go through the float's shortest text form so 59831.97 doesn't become 59831.96875.
        guard let symbol, !symbol.isEmpty, let price, price.isFinite, price > 0,
              let exact = Double("\(price)") else { return nil }
        return (symbol, exact)
    }
}

/// Coinbase's public ticker feed: every trade for crypto pairs such as BTC-USD, with no key.
/// Much faster than Yahoo for crypto, which only pushes every few seconds.
enum ExchangeStream {
    private static let url = URL(string: "wss://ws-feed.exchange.coinbase.com")!
    private static let productsURL = URL(string: "https://api.exchange.coinbase.com/products")!

    /// The symbols that look like crypto pairs and that Coinbase actually trades.
    static func supported(_ symbols: [String]) async -> [String] {
        let candidates = symbols.filter { $0.range(of: "^[A-Z0-9]+-(USD|EUR|GBP)$", options: .regularExpression) != nil }
        guard !candidates.isEmpty,
              let (data, _) = try? await URLSession.shared.data(from: productsURL),
              let products = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { return [] }
        let ids = Set(products.compactMap { $0["id"] as? String })
        return candidates.filter(ids.contains)
    }

    /// The last trade price, for checks made while the stream isn't running.
    static func price(_ symbol: String) async -> Double? {
        guard let escaped = symbol.addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(.init(charactersIn: "-"))),
              let url = URL(string: "https://api.exchange.coinbase.com/products/\(escaped)/ticker"),
              let (data, _) = try? await URLSession.shared.data(from: url),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let price = (json["price"] as? String).flatMap(Double.init), price > 0 else { return nil }
        return price
    }

    static func run(symbols: [String], onTick: @escaping @MainActor (String, Double) -> Void) async throws {
        let socket = URLSession.shared.webSocketTask(with: url)
        socket.resume()
        defer { socket.cancel(with: .goingAway, reason: nil) }
        try await withTaskCancellationHandler {
            let body = try JSONSerialization.data(withJSONObject: [
                "type": "subscribe", "product_ids": symbols, "channels": ["ticker"],
            ])
            try await socket.send(.string(String(decoding: body, as: UTF8.self)))
            // Busy pairs trade many times a second; four updates a second is plenty for the screen.
            var lastSent: [String: Date] = [:]
            while !Task.isCancelled {
                guard case .string(let text) = try await socket.receive(),
                      let tick = parse(text) else { continue }
                let now = Date()
                if let last = lastSent[tick.symbol], now.timeIntervalSince(last) < 0.25 { continue }
                lastSent[tick.symbol] = now
                await onTick(tick.symbol, tick.price)
            }
        } onCancel: {
            socket.cancel(with: .goingAway, reason: nil)
        }
    }

    static func parse(_ text: String) -> (symbol: String, price: Double)? {
        guard let json = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any],
              json["type"] as? String == "ticker",
              let symbol = json["product_id"] as? String,
              let price = (json["price"] as? String).flatMap(Double.init), price > 0 else { return nil }
        return (symbol, price)
    }
}
