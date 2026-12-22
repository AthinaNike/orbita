//
//  USDPriceText.swift
//  osaurus
//
//  Prices a cloud media provider quotes or charges, in US dollars.
//

import Foundation

enum USDPriceText {
    /// `$0.04`, or up to four decimals below one cent (`$0.0025`).
    static func format(_ usd: Double) -> String {
        guard usd.isFinite else { return "$0.00" }
        let decimals = usd != 0 && abs(usd) < 0.01 ? 4 : 2
        return String(format: "$%.\(decimals)f", locale: Locale(identifier: "en_US_POSIX"), usd)
    }
}
