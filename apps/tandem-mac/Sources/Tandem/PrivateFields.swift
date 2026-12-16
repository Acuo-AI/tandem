import Foundation

@MainActor
extension PrivateDelivery {
    func checkoutValues(_ document: PrivateDocument, cardFrame: PrivateDocument?, details: inout PrivateReview) async throws
        -> (top: [String:String], frame: [String:String]) {
        let merchant = document.page!
        let cardPage = cardFrame?.page ?? merchant
        func addressForReview(_ address: CompanionVault.Address?, group: String, existing: String) throws -> String {
            let roles = Set(merchant.fields.filter { $0.group == group }.map(\.purpose))
            let street = roles.contains("street-address") || roles.contains("address-line1")
            guard let address else {
                guard !street, existing.isEmpty else { throw PrivateSiteError.changed }
                return ""
            }
            if !existing.isEmpty {
                guard existing.localizedCaseInsensitiveCompare(address.line) == .orderedSame else { throw PrivateSiteError.changed }
                return existing
            }
            guard street else {
                if group == "shipping", intent.choice(.contact) != nil { throw PrivateSiteError.changed }
                return ""
            }
            let parts = [(address.line1, street),
                         (address.line2, roles.contains("street-address") || roles.contains("address-line2")),
                         (address.city, roles.contains("address-level2")), (address.region, roles.contains("address-level1")),
                         (address.postalCode, roles.contains("postal-code")), (address.country, roles.contains("country") || roles.contains("country-name"))]
            guard parts.allSatisfy({ $0.0.isEmpty || $0.1 }) else { throw PrivateSiteError.unavailable }
            return address.line
        }
        var person: CompanionVault.Contact?
        var destination: CompanionVault.Address?
        var card: CompanionVault.Card?
        var code: String?
        if merchant.delivery {
            let selection = try await choose(.contact, origin: merchant.origin)
            guard case .contact(let contact) = selection.item else { throw PrivateSiteError.changed }
            person = contact
            if contact.addresses.count > 1 {
                guard case .address(let index) = try await ask(.address(contact.addresses)), contact.addresses.indices.contains(index) else {
                    throw PrivateSiteError.decline
                }
                destination = contact.addresses[index]
            } else {
                destination = contact.addresses.first
            }
            let address = try addressForReview(destination, group: "shipping", existing: merchant.order.delivery)
            let roles = Set(merchant.fields.filter { $0.group == "shipping" }.map(\.purpose))
            var labels = [String]()
            if !roles.isDisjoint(with: ["name", "given-name", "family-name"]) { labels.append(contact.name) }
            if !address.isEmpty { labels.append(address) }
            if roles.contains("email"), let email = contact.emails.first { labels.append(email) }
            if roles.contains("tel"), let phone = contact.phones.first { labels.append(phone) }
            details.delivery = labels.joined(separator: "\n")
        }
        if cardPage.card || merchant.billing {
            let existing = !cardPage.fields.contains { $0.purpose == "cc-number" }
            let expected = existing ? String(merchant.order.payment.filter(\.isNumber).suffix(4)) : ""
            guard !existing || expected.count == 4 else { throw PrivateSiteError.unavailable }
            let selection = try await choose(.card, origin: cardPage.origin, expected: expected)
            guard case .card(let payment) = selection.item else { throw PrivateSiteError.changed }
            card = payment
            let mask = (payment.network ?? "Card") + " •••• " + payment.digits.suffix(4)
            let maskedNumber = merchant.order.payment.filter(\.isNumber).suffix(4)
            if maskedNumber.count == 4 && !payment.digits.hasSuffix(String(maskedNumber)) { throw PrivateSiteError.changed }
            details.payment = mask
            if merchant.billing {
                details.billing = try addressForReview(payment.billing, group: "billing", existing: merchant.order.billing)
            }
            if cardPage.fields.contains(where: { $0.purpose == "cc-csc" && $0.required }) {
                code = selection.oneTimeCode
                if let reference = selection.reference {
                    _ = try access.store.withSavedSecurityCode(for: reference) { code = $0 }
                }
                if code == nil {
                    guard case .code(let value) = try await ask(.code(String(mask), cardPage.origin)), value.contains(#/^[0-9]{3,4}$/#) else {
                        throw PrivateSiteError.decline
                    }
                    code = value
                }
            }
        }
        func fieldValue(_ field: PrivatePage.Field) throws -> String? {
            switch field.purpose {
            case "cc-name": return card?.holder
            case "cc-number": return card?.digits
            case "cc-exp-month": return card.map { String(format: "%02d", $0.month) }
            case "cc-exp-year": return card.map { String($0.year) }
            case "cc-exp": return card.map { String(format: "%02d/%02d", $0.month, $0.year % 100) }
            case "cc-csc": return code
            default: break
            }
            guard ["shipping", "billing"].contains(field.group) else { throw PrivateSiteError.unavailable }
            let shipping = field.group == "shipping"
            let address = shipping ? destination : card?.billing
            let name = shipping ? person?.name : card?.holder
            switch field.purpose {
            case "name": return name
            case "given-name": return name?.split(separator: " ").first.map(String.init)
            case "family-name": return name?.split(separator: " ").dropFirst().joined(separator: " ")
            case "email": return shipping ? person?.emails.first : nil
            case "tel": return shipping ? person?.phones.first : nil
            case "street-address": return address.map { [$0.line1,$0.line2].filter { !$0.isEmpty }.joined(separator: "\n") }
            case "address-line1": return address?.line1
            case "address-line2": return address?.line2
            case "address-level2": return address?.city
            case "address-level1": return address?.region
            case "postal-code": return address?.postalCode
            case "country", "country-name": return address?.country
            default: throw PrivateSiteError.unavailable
            }
        }
        func values(_ page: PrivatePage) throws -> [String:String] {
            var result = [String:String]()
            for field in page.fields {
                let value = try fieldValue(field)
                guard !field.required || value?.isEmpty == false else { throw PrivateSiteError.unavailable }
                if let value { result[field.name] = value }
            }
            return result
        }
        return try (values(merchant), cardFrame.map { try values($0.page) } ?? [:])
    }
}
