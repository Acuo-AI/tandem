import SwiftUI

struct VaultEditor: View {
    @ObservedObject var model: VaultModel
    @State var draft: VaultEntry
    var respond: ((PrivateAnswer) -> Void)? = nil
    @State private var attempted = false
    @State private var removing = false
    @FocusState private var first: Bool

    private var title: String {
        if respond != nil { return "Enter " + draft.category.singular }
        return (draft.source == nil ? "Add " : "Edit ") + draft.category.singular
    }

    private var removeDetail: String {
        switch draft.category {
        case .login: "Removing the saved login won’t sign you out of the website."
        case .card: "The card and any saved security code will be removed from Vault."
        case .contact: "Billing addresses already saved with a card will stay on that card."
        case .all: ""
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 9) {
                InterfaceIconView(icon: draft.category.icon, size: 18).foregroundStyle(Theme.accent)
                Text(title).font(.headline).accessibilityAddTraits(.isHeader)
                Spacer()
            }
            .padding(.horizontal, 20)
            .padding(.top, 18)
            Form {
                switch draft.category {
                case .login: login
                case .card: card
                case .contact: contact
                case .all: EmptyView()
                }
            }
            .formStyle(.grouped)
            .scrollContentBackground(.hidden)
            Divider()
            if attempted, let error = draft.error {
                Text(error).foregroundStyle(.red).frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 20).padding(.top, 12)
            }
            HStack {
                if draft.source != nil {
                    Button("Remove…", role: .destructive) { removing = true }
                        .foregroundStyle(.red)
                }
                Spacer()
                if model.busy { ProgressView().controlSize(.small) }
                Button("Cancel") {
                    if let respond { respond(.decline) } else { model.editor = nil }
                }.keyboardShortcut(.cancelAction)
                if let respond {
                    Button("Save and use") {
                        attempted = true
                        if draft.error == nil { respond(.enter(draft, save: true)) }
                    }
                    Button("Use once") {
                        attempted = true
                        if draft.error == nil { respond(.enter(draft, save: false)) }
                    }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                } else {
                    Button("Save") {
                        attempted = true
                        if draft.error == nil { model.perform(.save(draft)) }
                    }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                }
            }
            .padding(.horizontal, 20).padding(.vertical, 14)
        }
        .frame(width: 506, height: draft.category == .login ? 363 : 558)
        .disabled(model.busy)
        .interactiveDismissDisabled(model.busy)
        .privacySensitive()
        .onAppear { first = true }
        .onDisappear { draft = VaultEntry(draft.category) }
        .alert("Remove this \(draft.category.singular)?", isPresented: $removing) {
            Button("Cancel", role: .cancel) {}
            Button("Remove", role: .destructive) {
                if let source = draft.source {
                    model.perform(.remove(source.selection))
                }
            }
        } message: { Text(removeDetail) }
    }

    private var login: some View {
        Section {
            TextField("Website", text: $draft.site, prompt: Text("example.com"))
                .focused($first).autocorrectionDisabled().disabled(respond != nil)
            TextField("Username or email", text: $draft.username).autocorrectionDisabled()
            SecureField("Password", text: $draft.password, prompt: draft.source == nil ? nil : Text("Unchanged"))
            TextField("Label", text: $draft.label, prompt: Text("Optional"))
        } footer: {
            if let source = draft.source, case .login(let origin) = source.use,
               let url = URL(string: origin), ["http", "https"].contains(url.scheme) {
                Link("Open \(source.site ?? origin) to sign out", destination: url)
            }
        }
    }

    @ViewBuilder private var card: some View {
        Section {
            TextField("Nickname", text: $draft.label, prompt: Text("Optional")).focused($first)
            TextField("Name on card", text: $draft.name)
            SecureField("Card number", text: $draft.number, prompt: draft.source.map { Text($0.subtitle) })
            TextField("Expires", text: $draft.expiration, prompt: Text("MM/YY"))
        }
        Section {
            Toggle("Save security code", isOn: $draft.keepCode)
                .onChange(of: draft.keepCode) { _, save in if !save { draft.code = "" } }
            if draft.keepCode {
                SecureField("Security code", text: $draft.code,
                            prompt: Text(draft.savedCode && draft.number.isEmpty ? "Unchanged" : "3 or 4 digits"))
            }
        } footer: {
            if draft.savedCode && !draft.number.isEmpty && draft.keepCode && draft.code.isEmpty {
                Text("A different card number clears the saved code. Enter a new code to save it.")
            } else if draft.keepCode {
                Text("The code stays encrypted on this Mac. Saving it doesn’t approve purchases.")
            } else {
                Text("If a store needs the code, you’ll enter it at checkout.")
            }
        }
        Section {
            VaultAddressEditor(address: $draft.billing)
        } header: {
            HStack {
                Text("Billing address")
                Spacer()
                if model.catalog.people.values.contains(where: { !$0.addresses.isEmpty }) {
                    Menu("Use saved address") {
                        ForEach(model.catalog.rows(.contact), id: \.selection) { row in
                            if let person = model.catalog.people[row.selection] {
                                ForEach(person.addresses.indices, id: \.self) { index in
                                    let address = person.addresses[index]
                                    Button(row.heading(model.catalog) + " · " + address.line) { draft.billing = VaultAddressFields(address) }
                                }
                            }
                        }
                    }
                    .fixedSize()
                }
            }
        }
    }

    @ViewBuilder private var contact: some View {
        Section {
            TextField("Full name", text: $draft.name).focused($first)
            TextField("Label", text: $draft.label, prompt: Text("Home or work"))
        }
        ForEach($draft.addresses) { $address in
            Section {
                VaultAddressEditor(address: $address)
            } header: {
                HStack {
                    Text("Address")
                    Spacer()
                    if draft.addresses.count > 1 {
                        Button("Remove address") {
                            let id = address.id
                            draft.addresses.removeAll { $0.id == id }
                        }
                    }
                }
            }
        }
        Section {
            Button { draft.addresses.append(.init()) } label: {
                Label { Text("Add address") } icon: { InterfaceIconView(icon: .add, size: 15) }
            }
        }
        VaultContactValues(label: "Phone", add: "Add phone", entries: $draft.phones)
        VaultContactValues(label: "Email", add: "Add email", entries: $draft.emails)
    }
}

struct VaultAddressEditor: View {
    @Binding var address: VaultAddressFields

    var body: some View {
        TextField("Street address", text: $address.line1)
        TextField("Address line 2", text: $address.line2)
        TextField("City", text: $address.city)
        TextField("State or region", text: $address.region)
        TextField("Postal code", text: $address.postalCode)
        TextField("Country", text: $address.country)
    }
}

private struct VaultContactValues: View {
    let label: String
    let add: String
    @Binding var entries: [VaultField]

    var body: some View {
        Section {
            ForEach($entries) { $entry in
                HStack {
                    TextField(label, text: $entry.text).autocorrectionDisabled()
                    if entries.count > 1 {
                        Button {
                            let id = entry.id
                            entries.removeAll { $0.id == id }
                        } label: {
                            InterfaceIconView(icon: .trash, size: 15)
                        }
                        .accessibilityLabel("Remove \(label.lowercased())")
                        .buttonStyle(.plain)
                    }
                }
            }
            Button { entries.append(VaultField()) } label: {
                Label { Text(add) } icon: { InterfaceIconView(icon: .add, size: 15) }
            }
        }
    }
}
