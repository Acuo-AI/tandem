import AppKit
import SwiftUI
import WebKit

struct PrivateReviewView: View {
    let prompt: PrivatePrompt
    let respond: (PrivateAnswer) -> Void
    @State private var draft: VaultEntry?
    @StateObject private var model = VaultModel()
    @State private var code = ""
    @FocusState private var typing: Bool

    var body: some View {
        VStack(spacing: 0) {
            if let draft {
                VaultEditor(model: model, draft: draft, respond: respond)
            } else {
                VStack(alignment: .leading, spacing: 16) {
                    content
                }
                .padding(20)
                Divider()
                HStack(spacing: 10) {
                    if case .handoff = prompt {} else {
                        Button("Take over") { respond(.takeOver) }
                    }
                    Spacer()
                    if case .estimate = prompt {} else {
                        Button("Cancel") { respond(.decline) }.keyboardShortcut(.cancelAction)
                    }
                    actions
                }.padding(16)
            }
        }
        .frame(width: 506)
        .privacySensitive()
        .onDisappear { code = ""; draft = nil }
    }

    @ViewBuilder private var content: some View {
        switch prompt {
        case .review(let review):
            PrivateReviewSummary(review: review)
        case .estimate(let order, let origin):
            PrivateReviewSummary(review: .init(merchant: origin, action: .credentialEntry, purpose: "estimate", order: order))
        case .recipient(let site):
            Text("Allow card entry here?").font(.headline)
            Text(site).textSelection(.enabled)
            Text("This site handles the payment form. You can revoke its access in Vault.").foregroundStyle(.secondary)
        case .code(let mask, let site):
            Text("Security code for " + mask).font(.headline)
            Text(site).foregroundStyle(.secondary)
            SecureField("Security code", text: $code).focused($typing).onAppear { typing = true }
            Text("Only for this checkout. It won’t be saved.").font(.callout).foregroundStyle(.secondary)
        case .choose(let category, let rows, let origin):
            Text("Choose a " + category.singular).font(.headline)
            Text(origin).foregroundStyle(.secondary)
            if !rows.isEmpty {
                ScrollView {
                    VStack(spacing: 8) {
                        ForEach(rows, id: \.selection) { row in
                            Button { respond(.select(row.selection)) } label: {
                                HStack {
                                    InterfaceIconView(icon: category.icon, size: 17).foregroundStyle(Theme.accent)
                                    VStack(alignment: .leading) {
                                        if !row.title.isEmpty { Text(row.title) }
                                        Text(row.subtitle).foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    InterfaceIconView(icon: .next, size: 13).foregroundStyle(.tertiary)
                                }.padding(10).contentShape(Rectangle())
                            }.buttonStyle(.plain)
                        }
                    }
                }.frame(height: min(275, CGFloat(rows.count) * 68))
            }
        case .address(let locations):
            Text("Choose the delivery address").font(.headline)
            ScrollView {
                ForEach(locations.indices, id: \.self) { index in
                    Button(locations[index].line) { respond(.address(index)) }.frame(maxWidth: .infinity, alignment: .leading)
                }
            }.frame(height: min(270, CGFloat(locations.count) * 52))
        case .handoff(let url):
            Text("Continue privately").font(.headline)
            Text(url.host ?? "").foregroundStyle(.secondary)
            Text("You can finish this step yourself. Hand control back when you’re ready.")
        }
    }

    @ViewBuilder private var actions: some View {
        switch prompt {
        case .estimate:
            Button("Done") { respond(.approve) }.keyboardShortcut(.defaultAction)
        case .review(let review):
            Button(review.action == .payments ? "Place order" : "Allow once") { respond(.approve) }
                .buttonStyle(.borderedProminent)
        case .recipient:
            Button("Allow") { respond(.approve) }.buttonStyle(.borderedProminent)
        case .choose(let category, _, let origin):
            Button("Enter privately") {
                var entry = VaultEntry(category)
                if category == .login { entry.site = origin }
                draft = entry
            }.buttonStyle(.borderedProminent)
        case .code:
            Button("Continue") { respond(.code(code)); code = "" }
                .disabled(!code.contains(#/^[0-9]{3,4}$/#)).buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
        case .handoff:
            Button("Take over") { respond(.takeOver) }.buttonStyle(.borderedProminent)
        case .address: EmptyView()
        }
    }
}

struct PrivateReviewSummary: View {
    let review: PrivateReview

    var body: some View {
        HStack(spacing: 10) {
            InterfaceIconView(icon: review.action == .payments ? .paymentCard : .locked, size: 20).foregroundStyle(Theme.accent)
            Text(review.action == .payments ? "Review order" : review.purpose == "estimate" ? "Estimate" :
                    review.purpose == "login" ? "Sign in" : "Fill checkout details")
                .font(.headline)
        }
        Text(review.merchant).foregroundStyle(.secondary).textSelection(.enabled)
        Form {
            if let order = review.order {
                Section {
                    ForEach(order.items.indices, id: \.self) { index in
                        let item = order.items[index]
                        LabeledContent(item.name, value: "× \(item.quantity)")
                    }
                    LabeledContent("Total", value: "\(order.currency) \(order.total)").fontWeight(.semibold)
                }
            }
            Section {
                if !review.account.isEmpty { LabeledContent("Account", value: review.account) }
                if !review.payment.isEmpty { LabeledContent("Payment", value: review.payment) }
                if !review.delivery.isEmpty { LabeledContent("Deliver to", value: review.delivery) }
                if !review.billing.isEmpty { LabeledContent("Bill to", value: review.billing) }
            }
        }
        .formStyle(.grouped)
        .frame(height: review.order == nil && review.payment.isEmpty ? 98 : 304)
        if review.purpose == "fill" {
            Text("This allows entry only. Your purchase setting still applies.").foregroundStyle(.secondary).font(.callout)
        }
    }
}

private struct PersonalBrowser: NSViewRepresentable {
    let web: WKWebView
    func makeNSView(context: Context) -> WKWebView { web }
    func updateNSView(_ view: WKWebView, context: Context) {}
}

private struct PersonalPage: View {
    let web: WKWebView
    let finish: (PrivateAnswer) -> Void
    @State private var site = ""

    var body: some View {
        VStack(spacing: 0) {
            Text(site).lineLimit(1).truncationMode(.middle).padding(10)
            Divider()
            PersonalBrowser(web: web).frame(width: 820, height: 550)
            Divider()
            HStack {
                Text("You’re in control").foregroundStyle(.secondary)
                Spacer()
                Button("Finish") { finish(.decline) }.keyboardShortcut(.cancelAction)
                Button("Hand back") { finish(.approve) }.buttonStyle(.borderedProminent)
            }.padding()
        }
        .privacySensitive()
        .onReceive(web.publisher(for: \.url)) { url in
            site = url.flatMap { try? PrivateSiteRequest.origin($0) } ?? ""
        }
    }
}

@MainActor
final class PrivatePanel: NSObject, NSWindowDelegate {
    let window = NSPanel(contentRect: .zero, styleMask: [.titled,.closable], backing: .buffered, defer: false)
    private var answer: CheckedContinuation<PrivateAnswer, Never>?
    private var expiry: Task<Void, Never>?

    init(title: String) {
        super.init()
        window.isReleasedWhenClosed = false
        window.hidesOnDeactivate = false
        window.sharingType = .none
        window.title = title
        window.delegate = self
    }

    func stop(_ value: PrivateAnswer = .decline) {
        expiry?.cancel()
        expiry = nil
        let reply = answer
        answer = nil
        if VaultPrivacy.checkout === window { VaultPrivacy.checkout = nil }
        window.orderOut(nil)
        window.contentView = nil
        reply?.resume(returning: value)
    }

    func windowWillClose(_ notification: Notification) { stop() }

    private func show<V: View>(_ view: V) async -> PrivateAnswer {
        if Task.isCancelled || ScreenshotPicker.isCapturing { return .decline }
        return await withTaskCancellationHandler {
            await withCheckedContinuation { reply in
                answer = reply
                let content = NSHostingView(rootView: view)
                content.sizingOptions = [.minSize, .maxSize, .preferredContentSize]
                window.contentView = content
                window.setContentSize(content.fittingSize)
                window.center()
                VaultPrivacy.checkout = window
                window.makeKeyAndOrderFront(nil)
                NSApp.activate()
                expiry = Task { [weak self] in
                    do { try await Task.sleep(for: .seconds(NativeEffectProposal.lifetime)) } catch { return }
                    self?.stop()
                }
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.stop() }
        }
    }

    func ask(_ question: PrivatePrompt) async -> PrivateAnswer {
        await show(PrivateReviewView(prompt: question) { [weak self] value in self?.stop(value) })
    }

    func personal(_ web: WKWebView) async -> Bool {
        let value = await show(PersonalPage(web: web) { [weak self] in self?.stop($0) })
        if case .approve = value { return true }
        return false
    }
}
