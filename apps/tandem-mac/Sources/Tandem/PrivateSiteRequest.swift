import Foundation

struct PrivateSiteRequest: VaultPrivateValue, Sendable {
    enum Purpose: String, Sendable { case login, estimate, purchase, status }
    let source: NativeTrustedRequest
    let purpose: Purpose
    let site: URL
    let instruction: String

    static func origin(_ url: URL) throws -> String {
        guard url.user == nil, url.password == nil, let host = url.host?.lowercased(),
              url.scheme?.lowercased() == "https" || url.scheme == "http" && ["localhost", "127.0.0.1", "::1", "[::1]"].contains(host),
              !host.isEmpty else { throw PrivateSiteError.destination }
        var entry = VaultEntry(.login)
        entry.site = url.absoluteString
        guard let origin = entry.origin else { throw PrivateSiteError.destination }
        return origin
    }

    init?(_ source: NativeTrustedRequest) {
        guard source.text.contains(".") || source.text.contains("://") else { return nil }
        let own = NativeTypedWords.own(source.text).trimmingCharacters(in: .whitespacesAndNewlines)
        let sites = own.split(whereSeparator: \.isWhitespace).filter { word in
            guard word.contains(".") || word.contains("://") else { return false }
            return word.wholeMatch(of: #/(?i)(?:https?:\/\/[^\s<>"']+|(?:[a-z0-9-]+\.)+[a-z]{2,}(?:\/[^\s<>"']*)?)[.,;!)?]*/#) != nil
        }
        guard sites.count == 1, let match = sites.first else { return nil }
        let address = String(match).trimmingCharacters(in: CharacterSet(charactersIn: ".,;!)?"))
        guard let url = URL(string: address.contains("://") ? address : "https://" + address),
              (try? Self.origin(url)) != nil else { return nil }
        let words = own.replacingCharacters(in: match.startIndex..<match.endIndex, with: " here ").lowercased()
            .replacing(#/\s+/#, with: " ").trimmingCharacters(in: .whitespaces)
        let command = words.replacing(#/^(?:(?:can|could|would|will) you |please |go ahead and |i want you to |i’d like you to |i'd like you to |use (?:the |my )?vault to )+/#, with: "")
        guard !command.contains(#/\b(?:never|not|don['’]t|do not|avoid|without (?:paying|purchasing|buying)|cancel|pretend|simulate|example|instead of|unless|if|when|until|before|after|under|below|maximum|only if|up to|at most|no more|less than|transfer|reimburse|repay|except|exclude|excluding|but|without|later|tomorrow|over|more than|only|hypothetically|subscription|recurring)\b/#) && !command.contains(#/[$£€¥]/#) else { return nil }
        if command.contains(#/^(?:check|find|look up|verify) (?:on )?(?:(?:my|the|last|previous) )*(?:order|purchase)\b/#) {
            purpose = .status
        } else if command.contains(#/\b(?:estimate|quote|how much|price check|check the price|delivery cost|shipping cost)\b/#) || command.contains(#/^check out\b/#) {
            purpose = .estimate
        } else if command.contains(#/^(?:(?:log|sign) (?:me )?in\b.*?\b(?:and|then) )?(?:buy|purchase|place (?:my |the |this )?order|complete (?:my |the |this )?checkout|pay for (?:my |the |this )?(?:cart|order))\b/#) {
            purpose = .purchase
        } else if command.contains(#/^(?:log ?in|sign ?in|(?:log|sign) me in)\b/#) {
            purpose = .login
        } else { return nil }
        self.source = source
        instruction = command
        site = url
    }

    private static var delivery: Regex<(Substring, Substring)> { #/\b(?:and )?(?:ship|deliver|send) (?:it |them )?to ([\p{L}\p{N} .'-]+?)(?= (?:at|on|from|using|with|via|and|here)\b|[,!?]|$)/# }
    private static var payment: Regex<(Substring, Substring)> { #/\b(?:and )?(?:with|using|on) (?:my |the )?([\p{L}\p{N}.'-]+(?: (?!(?:and|with|using|on|at|as|from|via|here)\b)[\p{L}\p{N}.'-]+)*?) card\b/# }
    private static var ending: Regex<(Substring, Substring)> { #/\b(?:using|with|on) (?:my |the )?card (?:ending (?:in )?)?(\d{4})\b/# }
    private static var login: Regex<(Substring, Substring)> { #/\b(?:and )?(?:using|with|as) (?:my |the )?([\p{L}\p{N}.@_+'-]+(?: (?!(?:and|with|using|on|at|as|from|via|here)\b)[\p{L}\p{N}.@_+'-]+)*?) (?:account|login)\b/# }
    private static var username: Regex<(Substring, Substring)> { #/\bas ([\p{L}\p{N}.@_+'-]+)\b/# }

    func choice(_ category: VaultCategory) -> String? {
        let value: Substring?
        switch category {
        case .card: value = instruction.firstMatch(of: Self.ending)?.1 ?? instruction.firstMatch(of: Self.payment)?.1
        case .contact: value = instruction.firstMatch(of: Self.delivery)?.1
        case .login: value = instruction.firstMatch(of: Self.login)?.1 ?? instruction.firstMatch(of: Self.username)?.1
        case .all: value = nil
        }
        guard let value else { return nil }
        let name = String(value).trimmingCharacters(in: .whitespaces.union(.punctuationCharacters))
        return category == .card && (name == "default" || name == "usual") ? nil : name
    }

    func requests(_ order: PrivateOrder) -> Bool {
        guard purpose == .purchase else { return false }
        let text = instruction.replacing(#/^(?:log|sign) (?:me )?in\b.*?\b(?:and|then) (?=buy |purchase |place |complete |pay for )/#, with: "")
        let goods = text.replacing(#/^(?:buy|purchase|place|complete|pay for)\s*/#, with: "")
            .replacing(Self.delivery, with: "").replacing(Self.ending, with: "")
            .replacing(Self.payment, with: "").replacing(Self.login, with: "").replacing(Self.username, with: "")
            .replacing(#/\b(?:(?:at|on|from|via|using|with|for) )?here\b/#, with: "")
            .replacing(#/\s+/#, with: " ")
            .trimmingCharacters(in: .punctuationCharacters.union(.whitespaces))
        if goods.contains(#/^(?:(?:everything|the items|what['’]s) in )?(?:(?:my|the|this|current|shopping|entire) )*(?:cart|order|basket|checkout)$/#) { return true }
        if goods.isEmpty { return false }
        let lines = goods.components(separatedBy: " and ")
        guard lines.count == order.items.count else { return false }
        return zip(lines, order.items).allSatisfy { requested, item in
            let name = item.name.lowercased()
            if item.quantity == 1 && [name, "a " + name, "the " + name, "one " + name].contains(requested) { return true }
            return requested == "\(item.quantity) \(name)" || requested == "\(item.quantity) \(name)s"
        }
    }
}

struct PrivateOrder: Codable, Equatable, Sendable, VaultPrivateValue {
    struct Item: Codable, Equatable, Sendable, VaultPrivateValue {
        var name: String
        var quantity: Int
    }
    var items: [Item]
    var currency: String
    var total: String
    var account: String
    var delivery: String
    var billing: String
    var payment: String
    var version: String
    var reservedOrder: String = ""

    var complete: Bool {
        !items.isEmpty && items.allSatisfy { !$0.name.isEmpty && $0.quantity > 0 } &&
        currency.contains(#/^[A-Z]{3}$/#) && total.contains(#/^[0-9]+(?:\.[0-9]+)?$/#)
    }
}

enum PrivateSiteError: Error {
    case destination, changed, closed, decline, held, stopped, handoff, uncertain, absent, partial, challenge, rejected, unavailable

    var message: String {
        switch self {
        case .destination: "I stopped because the site or destination changed. Open the intended page to continue."
        case .changed: "The details or permissions changed. Review the current page before continuing."
        case .closed: "Private access ended. Unlock this Mac and reopen the page to continue."
        case .decline: "I stopped at your request."
        case .held: "Your rules leave this step to you."
        case .stopped: "I stopped before sending the form."
        case .handoff: "I left the website with you."
        case .uncertain: "I couldn’t confirm the result. Check the original order or account before trying again."
        case .absent: "The order wasn’t placed. You can request a new purchase."
        case .partial: "Some fields were filled. I stopped before submitting the form."
        case .challenge: "The site needs you to finish verification."
        case .rejected: "The site didn’t accept the sign-in."
        case .unavailable: "I couldn’t verify this form. You can finish on the website."
        }
    }
}
