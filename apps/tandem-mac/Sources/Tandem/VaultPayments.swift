import SwiftUI

struct VaultPurchaseChange {
    var advanced = RulesAdvancedState()
    private var target: NativeRuleChoice?
    private var original: NativeRuleChoice?

    mutating func start(_ choice: NativeRuleChoice, rules: NativeRules) -> NativeRuleChoice? {
        cancel()
        let current = rules.choice(for: .payments)
        guard choice != current else { return nil }
        if choice == .handOff || (current == .act && choice == .ask) { return choice }
        target = choice
        original = current
        advanced.askToOpen()
        return nil
    }

    mutating func cancel() {
        advanced.leave()
        target = nil
        original = nil
    }

    mutating func confirm(_ rules: NativeRules) -> NativeRuleChoice? {
        guard let target, rules.choice(for: .payments) == original else { cancel(); return nil }
        switch advanced.confirm() {
        case nil:
            if advanced.isOpen {
                if original == .handOff { advanced.ask(.payments) }
                else { _ = advanced.choose(target, for: .payments) }
            }
            return nil
        case .allow where target == .act:
            _ = advanced.choose(.act, for: .payments)
            return nil
        case .allow, .withoutAsking:
            cancel()
            return target
        }
    }

    @MainActor
    static func apply(_ choice: NativeRuleChoice, config: ConfigStore, store: ChatStore) {
        if choice == .handOff { config.leaveToMe(.payments, store: store) }
        else if config.nativeSettings.rules.isLifted(.payments) { config.setChoice(choice, for: .payments, store: store) }
        else { config.letThrough(.payments, store: store, choice: choice) }
    }
}

struct VaultPayments: View {
    @EnvironmentObject private var config: ConfigStore
    @EnvironmentObject private var store: ChatStore
    @ObservedObject var model: VaultModel
    @State private var change = VaultPurchaseChange()

    private var rules: NativeRules { config.nativeSettings.rules }

    private var preferred: Binding<CompanionVault.Selection?> {
        Binding(get: { model.catalog.preferred }, set: { choice in
            model.perform(.prefer(choice, previous: model.catalog.preferred))
        })
    }

    private var confirmation: Binding<NativeRuleChoice> {
        Binding(get: { rules.choice(for: .payments) }, set: { choice in
            if let answer = change.start(choice, rules: rules) {
                VaultPurchaseChange.apply(answer, config: config, store: store)
            }
        })
    }

    var body: some View {
        Section {
            let cards = model.catalog.rows(.card)
            if !cards.isEmpty {
                Picker("Default card", selection: preferred) {
                    Text("No default").tag(CompanionVault.Selection?.none)
                    ForEach(cards, id: \.selection) { row in
                        Text(row.heading(model.catalog) + "  " + row.detail(model.catalog)).tag(Optional(row.selection))
                    }
                }
            }
            Picker("Confirm purchases", selection: confirmation) {
                ForEach([NativeRuleChoice.handOff, .ask, .act], id: \.self) { choice in
                    Text(choice.purchaseTitle).tag(choice)
                }
            }
            if let notice = config.unsavedPurchaseNotice { Text(notice).foregroundStyle(.secondary) }
        } footer: {
            switch rules.choice(for: .payments) {
            case .act: Text("Your companion can place orders you request without asking again.")
            case .ask: Text("You review the order and total before each purchase.")
            case .handOff: Text("Only you can place orders.")
            }
        }
        .onDisappear { change.cancel() }
        .sheet(isPresented: Binding(get: { change.advanced.question != nil }, set: { if !$0 { change.cancel() } })) {
            RulesAdvancedQuestionView(question: change.advanced.question, onCancel: { change.cancel() }) {
                if let answer = change.confirm(rules) {
                    VaultPurchaseChange.apply(answer, config: config, store: store)
                }
            }
        }
    }
}
