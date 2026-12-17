function privateSource(values) {
    const parsed = new DOMParser().parseFromString(values.html, "text/html")
    const scripts = Array.from(parsed.querySelectorAll("script")).filter(
        (e) => !e.type || ["text/javascript", "application/javascript", "module"].includes(e.type.toLowerCase()),
    )
    if (!scripts.length) return ""
    for (const element of [...scripts, ...parsed.querySelectorAll("link[rel=stylesheet],link[rel=modulepreload]")]) {
        const attribute = element.tagName === "SCRIPT" ? "src" : "href"
        if (!element.hasAttribute(attribute)) continue
        const url = new URL(element.getAttribute(attribute), parsed.baseURI)
        if (url.origin !== location.origin || url.username || url.password) {
            element.remove()
            continue
        }
        element.setAttribute(attribute, "tandem-asset://" + url.host + url.pathname + url.search)
    }
    const policy = document.createElement("meta")
    policy.httpEquiv = "Content-Security-Policy"
    policy.content =
        "default-src 'none'; script-src 'unsafe-inline' tandem-asset:; style-src 'unsafe-inline' tandem-asset:; base-uri 'self'; form-action 'none'; frame-src 'none'; worker-src 'none'; connect-src 'none'"
    parsed.head.prepend(policy)
    return "<!doctype html>" + parsed.documentElement.outerHTML
}
