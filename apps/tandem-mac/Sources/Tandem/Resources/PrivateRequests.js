;(() => {
    const send = window.webkit.messageHandlers.privateRequest
    const post = send.postMessage.bind(send)
    const base = location.href
    const request = async (input, init) => {
        const resource = new Request(input, init)
        const url = new URL(resource.url, base)
        if (url.origin !== location.origin || url.username || url.password || url.hash) throw new TypeError()
        const method = resource.method
        const body = method === "GET" ? "" : await resource.text()
        const result = await post({ url: url.href, method, body, type: resource.headers.get("content-type") || "" })
        const response = new Response(result.body, { status: result.status, headers: { "content-type": result.type } })
        Object.defineProperty(response, "url", { value: result.url })
        return response
    }
    class PrivateXHR extends EventTarget {
        constructor() {
            super()
            this.readyState = 0
            this.status = 0
            this.responseType = ""
            this.headers = new Headers()
            this.upload = new EventTarget()
        }
        emit(type) {
            const event = new Event(type)
            this.dispatchEvent(event)
            this["on" + type]?.(event)
        }
        change(state) {
            this.readyState = state
            this.emit("readystatechange")
        }
        open(method, url, async = true) {
            if (!async) throw new TypeError()
            this.method = method
            this.address = new URL(url, base)
            this.change(1)
        }
        setRequestHeader(key, value) {
            this.headers.set(key, value)
        }
        getResponseHeader(name) {
            return this.replyHeaders?.get(name) ?? null
        }
        getAllResponseHeaders() {
            return this.replyHeaders ? "content-type: " + this.getResponseHeader("content-type") + "\r\n" : ""
        }
        abort() {
            this.aborted = true
            this.emit("abort")
        }
        async send(body) {
            try {
                const result = await request(this.address, { method: this.method, headers: this.headers, body })
                if (this.aborted) return
                this.status = result.status
                this.responseURL = result.url
                this.replyHeaders = result.headers
                this.change(2)
                this.responseText = await result.text()
                this.response = this.responseType === "json" ? JSON.parse(this.responseText) : this.responseText
                this.change(4)
                this.emit("load")
            } catch {
                this.status = 0
                this.change(4)
                this.emit("error")
            } finally {
                this.emit("loadend")
            }
        }
    }
    Object.assign(PrivateXHR, { UNSENT: 0, OPENED: 1, HEADERS_RECEIVED: 2, LOADING: 3, DONE: 4 })
    window.fetch = request
    window.XMLHttpRequest = PrivateXHR
    for (const key of ["RTCPeerConnection", "webkitRTCPeerConnection", "Worker", "SharedWorker", "WebTransport"]) {
        Object.defineProperty(window, key, { value: undefined, configurable: false })
    }
})()
