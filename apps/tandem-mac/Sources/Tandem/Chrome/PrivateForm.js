globalThis.tandemPrivateForm = (live = false, goal = "login") => {
    const all = (s, root = document) => Array.from(root.querySelectorAll(s))
    const text = (node) => String(node?.content ?? node?.value ?? node?.textContent ?? "").trim()
    const first = (s, root) => text((root || document).querySelector(s))
    const attr = (name) =>
        document
            .querySelector("[data-" + name + "]")
            ?.getAttribute("data-" + name)
            ?.trim() || ""
    const field = (e) => {
        const parts = e.autocomplete?.toLowerCase().split(/\s+/) || []
        const key = (e.name || "")
            .toLowerCase()
            .replace(/[\[\]_.-]+/g, " ")
            .trim()
        const section =
            parts.includes("billing") || key.startsWith("billing ")
                ? "billing"
                : parts.includes("shipping") || key.startsWith("shipping ")
                  ? "shipping"
                  : ""
        const role = parts.at(-1)
        const aliases = {
            password: "current-password",
            username: "username",
            "user name": "username",
            user: "username",
            email: "email",
            "card number": "cc-number",
            "card name": "cc-name",
            cvc: "cc-csc",
            cvv: "cc-csc",
            "card cvc": "cc-csc",
            name: "name",
            "full name": "name",
            address: "address-line1",
            "address 1": "address-line1",
            "address 2": "address-line2",
            city: "address-level2",
            "postal code": "postal-code",
            postcode: "postal-code",
            zip: "postal-code",
            state: "address-level1",
            country: "country",
            phone: "tel",
        }
        const purpose =
            role && role !== "on" && role !== "off"
                ? role
                : e.type === "password"
                  ? "current-password"
                  : aliases[key.replace(/^(billing|shipping) /, "")] || ""
        return {
            name: e.name,
            purpose,
            group: section,
            required: e.required || e.getAttribute("aria-required") === "true",
            options:
                e instanceof HTMLSelectElement
                    ? Array.from(e.options)
                          .filter((o) => !o.matches(":disabled"))
                          .map((o) => o.value)
                    : undefined,
        }
    }
    const controls = (f) => Array.from(f.elements)
    const candidates = Array.from(document.forms).filter((f) =>
        controls(f).some(
            (e) =>
                e.type === "password" ||
                /^(?:cc-|one-time-code)/.test(field(e).purpose) ||
                field(e).group ||
                (e.type === "submit" &&
                    /(?:place order|pay now|complete purchase|buy now|confirm order)/i.test(text(e) || e.innerText)),
        ),
    )
    const form = candidates.length === 1 ? candidates[0] : null
    const nodes = form ? controls(form) : []
    const buttons = nodes.filter((e) => e.type === "submit" && !e.disabled)
    const submit = buttons.length === 1 ? buttons[0] : null
    const inputs = nodes.filter(
        (e) =>
            !!e.name &&
            !e.disabled &&
            !["hidden", "checkbox", "radio", "submit", "button", "reset", "image", "file"].includes(e.type),
    )
    const fields = inputs.map(field).filter((x) => (x.purpose || x.group) && (x.purpose !== "cc-csc" || x.required))
    const destination = () => (submit?.hasAttribute("formaction") ? submit.formAction : form?.action || "")
    const method = () => (submit?.hasAttribute("formmethod") ? submit.formMethod : form?.method)
    const enc = () => (submit?.hasAttribute("formenctype") ? submit.formEnctype : form?.enctype)
    const target = () => (submit?.hasAttribute("formtarget") ? submit.formTarget : form?.target)
    const paymentFrames = () =>
        all("iframe[src]").filter((e) =>
            /payment|card|checkout/i.test([e.title, e.name, e.getAttribute("data-purpose")].join(" ")),
        )
    const frames = paymentFrames()
    const frame = frames.length === 1 ? frames[0] : null
    const read = () => {
        const lookup = document.querySelector("link[rel~=status],a[rel~=status]")
        const next = document.querySelector("link[rel~=checkout],a[rel~=checkout],a[rel~=login]")
        const account =
            attr("account") ||
            first('[itemprop="customer"] [itemprop="email"],[name="account_id"],meta[name="account"]')
        const items = all('[data-order-item],[itemprop="orderedItem"],[itemprop="itemListElement"]').map((e) => ({
            name: e.getAttribute("data-order-item") || first('[itemprop="name"],[name="product"]', e),
            quantity: Number(
                e.getAttribute("data-quantity") || first('[itemprop="orderQuantity"],[name="quantity"]', e) || "1",
            ),
        }))
        const order = {
            items,
            account,
            currency: attr("currency") || first('[itemprop="priceCurrency"],[name="currency"]'),
            total: attr("order-total") || first('[name="order_total"],[itemtype$="/Order"] [itemprop="price"]'),
            reservedOrder: first('[name="order_number"],[itemprop="orderNumber"]'),
            version: attr("cart-version") || first('[name="cart_id"],[name="order_key"]'),
            payment:
                attr("payment-method") || first('[name="payment_method"]:checked,[name="payment_method"][type=hidden]'),
            delivery: attr("shipping-address") || first('[itemprop="shippingAddress"],[name="shipping_id"]'),
            billing: attr("billing-address") || first('[itemprop="billingAddress"],[name="billing_id"]'),
        }
        const state = attr("status") || first('[itemprop="orderStatus"],meta[name="status"]')
        const status = /^(?:https?:\/\/schema.org\/)?(?:OrderProcessing|OrderInTransit|OrderDelivered)$/.test(state)
            ? "confirmed"
            : state
        return {
            origin: location.origin,
            account,
            order,
            status,
            action: destination(),
            method: method(),
            target: target(),
            enc: enc(),
            frame: frame?.src || "",
            lookup: lookup?.href || "",
            next: next?.href || "",
            button: submit?.innerText || submit?.value || "",
            token: form ? "" : first('[name="payment_token"]'),
            operation: attr("operation") || first('[name="operation_id"]'),
            receipt: attr("order-id") || first('[itemprop="orderNumber"]'),
        }
    }
    const info = read()
    const formState = JSON.stringify(nodes.map((e) => [e.name, e.type, e.disabled, e.checked, e.value, field(e)]))
    const initial = JSON.stringify(info)
    const login = fields.some((x) => x.purpose === "current-password")
    const orderButton =
        /^(?:(?:place|submit|confirm|complete) (?:my |the |your )?(?:purchase|order)|pay(?: now)?|buy now|order now)(?:\s|$)/i.test(
            info.button.trim(),
        )
    const kind =
        fields.some((x) => x.purpose === "one-time-code") ||
        !!document.querySelector('input[autocomplete~="one-time-code"]')
            ? "challenge"
            : login
              ? "login"
              : orderButton
                ? "purchase"
                : fields.some((x) => x.purpose === "cc-number")
                  ? "card"
                  : "unknown"
    const names = nodes
        .filter((e) => e.name && !e.disabled && (!["radio", "checkbox"].includes(e.type) || e.checked))
        .map((e) => e.name)
    const scriptOnly =
        live &&
        form &&
        submit &&
        !form.hasAttribute("method") &&
        !form.hasAttribute("action") &&
        !submit.hasAttribute("formmethod") &&
        !submit.hasAttribute("formaction")
    const unsafe =
        !form ||
        !submit ||
        frames.length > 1 ||
        (method() !== "post" && !scriptOnly) ||
        enc() !== "application/x-www-form-urlencoded" ||
        !["", "_self"].includes(target()) ||
        names.length !== new Set(names).size ||
        new Set(fields.map((x) => x.group + ":" + x.purpose)).size !== fields.length ||
        nodes.some(
            (e) =>
                e.form !== form ||
                !form.contains(e) ||
                e.type === "file" ||
                (!e.disabled &&
                    e.type === "hidden" &&
                    (field(e).purpose.startsWith("cc-") || field(e).purpose === "current-password")) ||
                (field(e).purpose === "current-password" && e.type !== "password") ||
                (e.type === "password" && !["current-password", "cc-csc"].includes(field(e).purpose)) ||
                (e.checked && /(?:save|remember|same|link|store|subscribe)/i.test(e.name)),
        ) ||
        inputs.some((e) => !!field(e).purpose && (!e.checkVisibility() || e.readOnly)) ||
        inputs.some((e) => e.required && !field(e).purpose && !e.value) ||
        (login && (orderButton || fields.some((x) => x.group || x.purpose.startsWith("cc-")))) ||
        (login && !/^(?:log ?in|sign ?in|continue|submit|next)$/i.test(info.button.trim()))
    const shape = (e) => JSON.stringify([e.name, e.type, e.disabled, e.readOnly, e.checked, field(e)])
    const shapes = nodes.map(shape)
    const saved = nodes.map((e) => e.value)
    const original = saved.slice()
    const active = document
    const href = location.href
    const valid = () =>
        !unsafe &&
        active === document &&
        location.href === href &&
        form.isConnected &&
        (!scriptOnly ||
            (!form.hasAttribute("method") &&
                !form.hasAttribute("action") &&
                !submit.hasAttribute("formmethod") &&
                !submit.hasAttribute("formaction"))) &&
        JSON.stringify(read()) === initial &&
        controls(form).length === nodes.length &&
        paymentFrames().length === frames.length &&
        (!frame ||
            (frame.isConnected &&
                paymentFrames()[0] === frame &&
                !frame.hasAttribute("srcdoc") &&
                frame.checkVisibility())) &&
        nodes.every(
            (e, i) =>
                e.isConnected &&
                e.form === form &&
                controls(form)[i] === e &&
                shape(e) === shapes[i] &&
                saved[i] === e.value &&
                (!inputs.includes(e) || !field(e).purpose || e.checkVisibility()),
        )
    const deliver = (values) => {
        let count = 0
        for (const [name, value] of Object.entries(values)) {
            if (!valid()) return count ? "partial" : "changed"
            const e =
                inputs.find((x) => x.name === name) ||
                nodes.find((x) => x.type === "hidden" && x.name === "payment_token" && x.name === name)
            if (!e) return count ? "partial" : "changed"
            const prototype =
                e instanceof HTMLInputElement
                    ? HTMLInputElement.prototype
                    : e instanceof HTMLSelectElement
                      ? HTMLSelectElement.prototype
                      : e instanceof HTMLTextAreaElement
                        ? HTMLTextAreaElement.prototype
                        : null
            const setter = prototype && Object.getOwnPropertyDescriptor(prototype, "value")?.set
            if (!setter) return count ? "partial" : "changed"
            setter.call(e, value)
            saved[nodes.indexOf(e)] = value
            count++
            e.dispatchEvent(new Event("input", { bubbles: true }))
            if (!valid()) return "partial"
            e.dispatchEvent(new Event("change", { bubbles: true }))
            if (!valid()) return "partial"
        }
        return valid() ? "ok" : "changed"
    }
    const optionalCodes = inputs.filter((e) => field(e).purpose === "cc-csc" && !field(e).required)
    const omitCodes = (event) => {
        for (const e of optionalCodes) event.formData.delete(e.name)
    }
    const pack = () => {
        if (!valid() || !form.checkValidity()) return ""
        const data = new FormData(form, submit)
        for (const e of optionalCodes) data.delete(e.name)
        const expected = nodes.filter(
            (e) =>
                e.name &&
                !optionalCodes.includes(e) &&
                !e.matches(":disabled") &&
                !["reset", "button", "image", "file"].includes(e.type) &&
                (e.type !== "submit" || e === submit) &&
                (!["radio", "checkbox"].includes(e.type) || e.checked),
        )
        if (
            !valid() ||
            Array.from(data.keys()).length !== expected.length ||
            expected.some((e) => data.getAll(e.name).length !== 1 || data.get(e.name) !== saved[nodes.indexOf(e)])
        )
            return ""
        return "ok:" + new URLSearchParams(data).toString()
    }
    const activate = (allowNavigation = false) => {
        if (!live || !valid() || !form.checkValidity() || !valid()) return "changed"
        let mode = "script"
        const intercept = (event) => {
            if (event.target !== form || event.submitter !== submit || event.defaultPrevented) return
            if (!allowNavigation || scriptOnly) event.preventDefault()
            mode = scriptOnly ? "changed" : "native"
        }
        if (optionalCodes.length) form.addEventListener("formdata", omitCodes)
        window.addEventListener("submit", intercept)
        try {
            submit.click()
        } finally {
            window.removeEventListener("submit", intercept)
        }
        return mode
    }
    const complete =
        info.order.items.length > 0 &&
        info.order.items.every((item) => item.name && item.quantity > 0) &&
        /^[A-Z]{3}$/.test(info.order.currency) &&
        /^\d+(?:\.\d+)?$/.test(info.order.total)
    const ready = !!(
        kind === "challenge" ||
        kind === "login" ||
        info.status ||
        info.next ||
        (goal === "login" && info.account) ||
        (goal === "card" && kind === "card") ||
        (goal === "status" && info.lookup) ||
        (complete && (kind === "purchase" || goal === "estimate"))
    )
    const page = { ...info, fields, unsafe, kind, formState: live ? "" : formState, scriptOnly: !!scriptOnly, ready }
    const startCard = () => {
        const mode = activate()
        if (mode === "native") {
            const encoded = pack()
            if (!encoded.startsWith("ok:") || new URL(info.action).origin !== location.origin)
                return { mode: "changed" }
            fetch(info.action, { method: "POST", body: new URLSearchParams(encoded.slice(3)), redirect: "error" })
                .then(async (result) => {
                    if (!result.ok) return
                    const parsed = new DOMParser().parseFromString(await result.text(), "text/html")
                    globalThis.cardResult = {
                        status:
                            parsed.querySelector("[data-status]")?.getAttribute("data-status") ||
                            first('meta[name="status"]', parsed),
                        token: first('[name="payment_token"]', parsed),
                    }
                })
                .catch(() => {})
        }
        return { mode }
    }
    let timer, monitor
    const observeNavigation = (key) => {
        const report = () => {
            if (typeof globalThis.tandemCheck !== "function") return disconnect()
            const ok = valid()
            globalThis.tandemCheck(key + (ok ? ":valid" : ":changed"))
            if (!ok) disconnect()
        }
        monitor = new MutationObserver(report)
        monitor.observe(document, { attributes: true, childList: true, characterData: true, subtree: true })
        timer = setInterval(report, 40)
        report()
        return pack()
    }
    const disconnect = () => {
        clearInterval(timer)
        monitor?.disconnect()
    }
    const clear = () => {
        disconnect()
        form?.removeEventListener("formdata", omitCodes)
        nodes.forEach((node, index) => {
            if (node.isConnected && node.value === saved[index] && original[index] !== saved[index])
                node.value = original[index]
        })
        return true
    }
    return { page, valid, deliver, pack, activate, clear, startCard, observeNavigation, paymentFrame: frame }
}
