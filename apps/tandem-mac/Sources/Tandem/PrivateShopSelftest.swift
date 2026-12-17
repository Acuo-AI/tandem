import Foundation

extension PrivateMerchantSelftest {
    var shopScript: String {
        #"""
        const target = document.querySelector('main')
        const route = location.pathname.slice(1)
        const mount = async (page = route) => {
            const response = await fetch('/view/' + page)
            const html = await response.text()
            target.innerHTML = html
            const form = target.querySelector('form')
            if (!form) return
            const seen = new Set()
            if (route === 'shop-extra') form.addEventListener('formdata', event => event.formData.set('quantity', '3'))
            form.addEventListener('input', event => {
                seen.add(event.target.name)
                if (route === 'shop-replace') event.target.replaceWith(event.target.cloneNode(true))
            })
            form.addEventListener('submit', async event => {
                event.preventDefault()
                if (route === "shop-optional") await new Promise(done => setTimeout(done,120))
                const body = Object.fromEntries(new FormData(form))
                if (Object.keys(body).some(name => !seen.has(name))) return
                const destination = route === 'shop-cross' ? '\#(foreign)/blocked' :
                    form.hasAttribute('action') ? form.action : '/auth/'+route
                if (route === 'shop-change') target.querySelector('[itemprop=price]').content = '70.00'
                if (route === 'shop-tamper') body.bill = 'changed'
                if (route === 'shop-xhr') {
                    const request = new XMLHttpRequest()
                    request.open('POST',destination)
                    request.setRequestHeader('Content-Type','application/json')
                    request.onload = () => { target.innerHTML = request.responseText }
                    request.send(JSON.stringify(body))
                    return
                }
                const result = await fetch(destination, {
                    method: 'POST',
                    headers: {'Content-Type':'application/json'},
                    body: JSON.stringify(body)
                })
                target.innerHTML = await result.text()
                if (page === 'shop-inline') return mount('shop-select')
                if (route === 'shop-factor') {
                    target.querySelector('form').addEventListener('submit', async event => {
                        event.preventDefault()
                        const check = await fetch('/verify', {method:'POST',body:new URLSearchParams(new FormData(event.target))})
                        target.innerHTML = await check.text()
                    })
                }
            })
        }
        setTimeout(mount, route === 'shop-late' ? 560 : 80)
        """#
    }

    func shopPage(_ hit: Hit) -> String? {
        let path = hit.path
        if path == "/shop" || path.hasPrefix("/shop-") {
            let header = path == "/shop-late" ? "<meta name='account' content='\(marker)'>" : ""
            return header + "<main></main><script type='module' src='/shop.js'></script>"
        }
        if path == "/view/shop" || path == "/view/shop-inline" || path.hasPrefix("/view/shop-factor") || path == "/view/shop-bad" {
            return """
                <form>
                <input autocomplete="username" name="user" required>
                <input autocomplete="current-password" type="password" name="pass" required>
                <button>Sign in</button></form>
                """
        }
        if path == "/auth/shop-factor-post" {
            return
                "<form method='post' action='/verify'><input name='challenge' autocomplete='one-time-code'><button>Verify</button></form>"
        }
        if path == "/auth/shop-factor" {
            return "<form><input name='challenge' autocomplete='one-time-code'><button>Verify</button></form>"
        }
        if path == "/verify" { return "<p>Verified</p>" }
        if path == "/auth/shop-bad" { return "<meta name='status' content='rejected'>" }
        if path == "/auth/shop-inline" { return "<p>Opening your cart</p>" }
        if path == "/auth/shop" {
            return """
                <meta name="account" content="\(marker)"><p>\(String(marker.reversed()))</p>
                <a href="/shop-cart" rel="checkout">Checkout</a>
                """
        }
        if path.hasPrefix("/view/shop-") || path == "/receive/shop" || path == "/receive/select" || path == "/lookup/shop" {
            guard hit.signedIn else { return "<p>Sign in</p>" }
            let facts = """
                <section itemscope itemtype="https://schema.org/Order">
                <div itemprop="customer"><span itemprop="email">\(marker)</span></div>
                <div itemprop="orderedItem"><span itemprop="name">Notebook</span><span itemprop="orderQuantity">2</span></div>
                <meta itemprop="price" content="21.50"><meta itemprop="priceCurrency" content="USD">
                <span itemprop="orderNumber">\(marker)</span></section>
                """
            if path == "/view/shop-select" {
                return facts + """
                    <form method="post" action="/receive/select">
                    <input name="number" autocomplete="cc-number" required>
                    <select name="month" autocomplete="cc-exp-month" required><option value=""></option><option>01</option><option>11</option></select>
                    <select name="year" autocomplete="cc-exp-year" required><option disabled>2024</option><option>2032</option><option>2035</option></select>
                    <button>Place order</button></form>
                    """
            }
            if path.hasPrefix("/view/") {
                let endpoint = path == "/view/shop-lost" ? "/receive/lost" : "/receive/shop"
                return facts + """
                    <link rel="status" href="/lookup/shop">
                    <form method="post" action="\(endpoint)">
                    <input name="ship" autocomplete="shipping address-line1" required>
                    <input name="bill" autocomplete="billing address-line1" required>
                    <input name="number" autocomplete="cc-number" required>
                    <input name="expiry" autocomplete="cc-exp" required>
                    <input name="verify" autocomplete="cc-csc" \(path == "/view/shop-optional" ? "" : "required")>
                    <button>Place order</button></form>
                    """
            }
            guard orders.contains(where: { $0.operation == hit.operation }) else { return facts }
            return facts + "<meta itemprop='orderStatus' content='https://schema.org/OrderProcessing'>"
        }
        return nil
    }
}
