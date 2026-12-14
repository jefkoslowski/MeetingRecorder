import AppKit

/// Where a gift can go. Opening an address hands it to the browser; nothing here makes a request.
enum SupportOffer {
    static let sponsors = URL(string: "https://github.com/sponsors/jefkoslowski")!
    static let kofi = URL(string: "https://ko-fi.com/jefkoslowski")!
    /// A random Pix key (EVP): a public receiving key, so it lives in the app.
    static let pixKey = "fef93b35-3484-42a4-ad4a-1e6c669568b6"
    /// EMV merchant name (ASCII, 25 characters at most) and city (15), shown by the bank before the payer confirms.
    static let pixName = "JEFERSON KOSLOWSKI"
    static let pixCity = "SAO PAULO"

    /// The Mac's region. The `supportRegion` default overrides it, so the Brazil variant can be checked on any Mac.
    static var region: String {
        UserDefaults.standard.string(forKey: "supportRegion") ?? Locale.autoupdatingCurrent.region?.identifier ?? ""
    }

    static var pix: PixOffer? {
        Core.showsPix(region: region, key: pixKey) ? PixOffer(key: pixKey, payload: Core.pixPayload(key: pixKey, name: pixName, city: pixCity)) : nil
    }

    static func open(_ url: URL) { NSWorkspace.shared.open(url) }
}

struct PixOffer: Equatable {
    var key: String
    var payload: String
}
