import Contacts
import Foundation

struct ContactInfo: Equatable, Sendable {
    var name: String
    var phones: [String] = []
    var emails: [String] = []
}

enum ContactLookup: Equatable, Sendable {
    case found(ContactInfo)
    case notFound
    case noAccess
}

/// The iPhone's contacts, behind a protocol so tests use a fake. Milo only looks a name up when you ask it
/// to call, message or email that person; nothing is copied or kept.
@MainActor protocol ContactFinding: AnyObject {
    func find(_ name: String) async -> ContactLookup
}

@MainActor final class SystemContacts: ContactFinding {
    private let store = CNContactStore()

    func find(_ name: String) async -> ContactLookup {
        let status = CNContactStore.authorizationStatus(for: .contacts)
        if status == .notDetermined {
            guard (try? await store.requestAccess(for: .contacts)) == true else { return .noAccess }
        } else if status == .denied || status == .restricted {
            return .noAccess
        }
        let keys = [CNContactGivenNameKey, CNContactFamilyNameKey, CNContactNicknameKey, CNContactOrganizationNameKey,
                    CNContactPhoneNumbersKey, CNContactEmailAddressesKey] as [CNKeyDescriptor]
        let wanted = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !wanted.isEmpty,
              let hits = try? store.unifiedContacts(matching: CNContact.predicateForContacts(matchingName: wanted), keysToFetch: keys),
              !hits.isEmpty else { return .notFound }
        func shown(_ c: CNContact) -> String {
            let full = [c.givenName, c.familyName].filter { !$0.isEmpty }.joined(separator: " ")
            return full.isEmpty ? (c.nickname.isEmpty ? c.organizationName : c.nickname) : full
        }
        // "Ana" should pick the contact called Ana, not "Banana Republic".
        let lower = wanted.lowercased()
        let best = hits.first { shown($0).lowercased() == lower || $0.givenName.lowercased() == lower || $0.nickname.lowercased() == lower }
            ?? hits.first { !$0.phoneNumbers.isEmpty } ?? hits[0]
        // Mobile numbers first: they are the ones that take messages.
        let phones = best.phoneNumbers.sorted { a, _ in a.label == CNLabelPhoneNumberMobile || a.label == CNLabelPhoneNumberiPhone }
            .map(\.value.stringValue)
        return .found(ContactInfo(name: shown(best), phones: phones, emails: best.emailAddresses.map { $0.value as String }))
    }
}

enum PhoneNumber {
    /// Calling codes for turning "07700 900123" into the international form WhatsApp needs.
    static let codes = ["GB": "44", "IE": "353", "US": "1", "CA": "1", "BR": "55", "PT": "351", "ES": "34", "FR": "33", "DE": "49",
                        "IT": "39", "NL": "31", "BE": "32", "AU": "61", "NZ": "64", "IN": "91", "ZA": "27", "MX": "52", "AR": "54"]

    /// Digits only, with the country code: "+44 7700 900123" and "07700 900123" (in the UK) → "447700900123".
    /// nil when the country can't be worked out.
    static func international(_ raw: String, region: String? = Locale.current.region?.identifier) -> String? {
        let digits = raw.filter(\.isNumber)
        guard digits.count >= 7 else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespaces)
        if trimmed.hasPrefix("+") { return digits }
        if digits.hasPrefix("00") { return String(digits.dropFirst(2)) }
        guard let code = region.flatMap({ codes[$0] }) else { return nil }
        if code == "1" { return digits.count == 10 ? "1" + digits : digits }
        return code + (digits.hasPrefix("0") ? String(digits.dropFirst()) : digits)
    }

    /// For tel: and sms: links.
    static func dialable(_ raw: String) -> String { raw.filter { $0.isNumber || $0 == "+" } }
}
