let sharing
const delay = (ms) => new Promise((resolve) => setTimeout(resolve, ms))
const source = fetch(chrome.runtime.getURL("PrivateForm.js")).then((response) => response.text())
const guest = (url) =>
    url.protocol === "https:" ||
    (url.protocol === "http:" && ["localhost", "127.0.0.1", "[::1]"].includes(url.hostname))

function requireState(condition) {
    if (!condition) throw new Error("Page changed")
}

function send(state, method, params = {}) {
    requireState(sharing === state)
    return chrome.debugger.sendCommand(state.target, method, params)
}

async function stop(state) {
    if (!state || state.stopping || sharing !== state) return
    state.stopping = true
    if (state.context) await Promise.race([run(state, "binding.clear()").catch(() => {}), delay(100)])
    sharing = undefined
    if (state.held) {
        await chrome.debugger
            .sendCommand(state.target, "Fetch.failRequest", { requestId: state.held.requestId, errorReason: "Aborted" })
            .catch(() => {})
    }
    await chrome.debugger.detach(state.target).catch(() => {})
    state.port?.disconnect()
    await chrome.action.setBadgeText({ tabId: state.target.tabId, text: "" }).catch(() => {})
    await chrome.action.setTitle({ tabId: state.target.tabId, title: "Share this tab with Tandem" }).catch(() => {})
}

function address(state, value) {
    const url = new URL(value)
    requireState(url.origin === state.origin && !url.username && !url.password && guest(url))
    return url.href
}

async function frame(state) {
    const { frameTree } = await send(state, "Page.getFrameTree")
    address(state, frameTree.frame.url)
    return frameTree.frame
}

async function run(state, expression) {
    const tab = await frame(state)
    requireState(state.frame === tab.id && state.loader === tab.loaderId && state.context)
    const result = await send(state, "Runtime.evaluate", {
        contextId: state.context,
        expression,
        returnByValue: true,
        silent: true,
    })
    requireState(!result.exceptionDetails && result.result && sharing === state)
    return result.result.value
}

async function recipient(state, page) {
    if (!page.frame) return null
    const node = await send(state, "Runtime.evaluate", {
        contextId: state.context,
        expression: "binding.paymentFrame",
        silent: true,
    })
    const objectId = node.result?.objectId
    requireState(objectId)
    try {
        const { node: owner } = await send(state, "DOM.describeNode", { objectId })
        const { frameTree } = await send(state, "Page.getFrameTree")
        const child = frameTree.childFrames?.find((child) => child.frame.id === owner.frameId)?.frame
        requireState(child?.loaderId && child.url === page.frame && child.parentId === state.frame)
        return { id: child.id, loader: child.loaderId }
    } finally {
        await send(state, "Runtime.releaseObject", { objectId })
    }
}

async function inCard(state, expression) {
    requireState(state.recipient?.context && !state.invalid)
    const answer = await send(state, "Runtime.evaluate", {
        contextId: state.recipient.context,
        expression,
        returnByValue: true,
        silent: true,
    })
    requireState(!answer.exceptionDetails && !state.invalid)
    return answer.result.value
}

async function observe(state, goal, previous) {
    const deadline = Date.now() + 12000
    let last
    while (Date.now() < deadline && sharing === state) {
        try {
            const current = await frame(state)
            if (!state.context || state.loader !== current.loaderId || state.frame !== current.id) {
                state.frame = current.id
                state.loader = current.loaderId
                const world = await send(state, "Page.createIsolatedWorld", {
                    frameId: current.id,
                    worldName: "Tandem private form",
                })
                state.context = world.executionContextId
                await run(state, (await source) + "\n;true")
            }
            const page = await run(
                state,
                "(globalThis.binding=tandemPrivateForm(true," + JSON.stringify(goal) + ")).page",
            )
            requireState(page.origin === state.origin)
            const snapshot = JSON.stringify(page)
            if (page.ready && last === snapshot && snapshot !== previous) {
                state.recipient = await recipient(state, page)
                state.document = crypto.randomUUID()
                state.page = page
                state.url = current.url
                return { page, document: state.document, url: current.url }
            }
            last = snapshot
        } catch {
            state.context = null
            last = undefined
        }
        await delay(70)
    }
    throw new Error("Unverified page")
}

async function gate(state) {
    if (state.gated) return
    await send(state, "Network.enable")
    await send(state, "Network.setBypassServiceWorker", { bypass: true })
    await send(state, "Fetch.enable", { patterns: [{ urlPattern: "*", requestStage: "Request" }] })
    state.gated = true
}

async function release(state) {
    state.phase = "releasing"
    if (state.held) {
        const interrupted = state.held
        state.held = null
        await send(state, "Fetch.failRequest", { requestId: interrupted.requestId, errorReason: "Aborted" })
        if (interrupted.resourceType === "Document") await send(state,"Page.stopLoading")
    }
    if (state.recipient?.context) await Promise.race([inCard(state, "binding.clear()").catch(() => {}),delay(250)])
    if (state.context) await Promise.race([run(state, "binding.clear()").catch(() => {}),delay(250)])
    if (state.gated) {
        await send(state, "Fetch.disable")
        await send(state, "Network.setBypassServiceWorker", { bypass: false })
        await send(state, "Network.disable")
    }
    state.gated = false
    state.phase = "reading"
    state.page = null
    state.recipient = null
    state.card = false
    state.document = null
    state.invalid = false
    state.lookup = null
    state.navigation = null
    state.initial = (await frame(state)).loaderId
}

function matchesDestination(page, url) {
    return url === page.action || (page.scriptOnly && new URL(url).origin === page.origin)
}

async function intercept(state, event) {
    const { requestId, request, frameId, resourceType } = event
    const reject = () => send(state, "Fetch.failRequest", { requestId, errorReason: resourceType === "Document" ? "Aborted" : "BlockedByClient" })
    if (state.stopping) return reject()
    if (
        state.lookup &&
        request.url === state.lookup.url &&
        resourceType === "Document" &&
        request.method === "GET" &&
        frameId === state.frame &&
        !event.redirectedRequestId
    ) {
        const headers = Object.entries(request.headers)
            .filter(([key]) => key.toLowerCase() !== "idempotency-key")
            .map(([name, value]) => ({ name, value }))
        headers.push({ name: "Idempotency-Key", value: state.lookup.operation })
        state.lookup = null
        return send(state, "Fetch.continueRequest", { requestId, headers })
    }
    if (
        state.phase === "armed" &&
        !state.held &&
        !state.invalid &&
        frameId === (state.card ? state.recipient.id : state.frame) &&
        (state.card ? ["Fetch", "XHR"] : ["Fetch", "XHR", "Document"]).includes(resourceType) &&
        request.method === "POST" &&
        !event.redirectedRequestId &&
        matchesDestination(state.card ? state.recipient.page : state.page, request.url) &&
        typeof request.postData === "string"
    ) {
        state.held = event
        return
    }
    if (
        ["reading", "sent"].includes(state.phase) &&
        request.method === "GET" &&
        new URL(request.url).origin === state.origin &&
        !new URL(request.url).username &&
        !new URL(request.url).password
    ) {
        return send(state, "Fetch.continueRequest", { requestId })
    }
    if (state.phase !== "sent" && (request.method !== "GET" || resourceType === "Document")) state.invalid = true
    return reject()
}

async function valid(state) {
    if (state.held?.resourceType === "Document") {
        if (!state.navigation || state.invalid || state.held.frameId !== state.frame) return false
        const fresh = new Promise((resolve) => {
            state.check = resolve
        })
        const ok = await Promise.race([fresh, delay(3500)])
        state.check = null
        return ok && !state.invalid && sharing === state && !state.stopping
    }
    const live = await recipient(state, state.page)
    if (live && (state.recipient?.id !== live.id || state.recipient?.loader !== live.loader)) return false
    if (state.recipient?.context && !(await inCard(state, "binding.valid()"))) return false
    return (await run(state, "binding.valid()")) && !state.invalid
}

async function submit(state, message) {
    requireState(state.phase === "held" && state.held && !state.invalid)
    requireState((await valid(state)) && !state.invalid)
    const event = state.held
    const request = event.request
    const headers = Object.entries(request.headers)
        .filter(([key]) => !["content-length", "content-type", "idempotency-key"].includes(key.toLowerCase()))
        .map(([name, value]) => ({ name, value }))
    headers.push({ name: "Content-Type", value: message.type }, { name: "Idempotency-Key", value: message.operation })
    requireState(state.held === event && event.networkId && !state.invalid && !state.stopping)
    state.response = { id: event.networkId }
    const previous = JSON.stringify(state.page)
    state.phase = "sent"
    state.held = null
    state.navigation = null
    await send(state, "Fetch.continueRequest", { requestId: event.requestId, headers, postData: message.body })
    const deadline = Date.now() + 10000
    while (!state.response.completed && !state.response.failed && Date.now() < deadline && sharing === state)
        await delay(30)
    requireState(state.response.completed && !state.response.failed && !state.stopping)
    state.response = null
    if (state.card) {
        let issued
        while (Date.now() < deadline && sharing === state && !state.invalid) {
            issued = await inCard(state, "globalThis.cardResult || tandemPrivateForm(true,'card').page")
            if (issued.status === "tokenized" && issued.token) break
            await delay(55)
        }
        requireState(issued?.status === "tokenized" && !!issued.token && !state.invalid)
        const child = state.recipient
        await inCard(state, "binding.clear();delete globalThis.cardResult")
        child.context = null
        state.card = false
        state.phase = "reading"
        requireState(await valid(state))
        return {
            page: { ...child.page, token: issued.token, status: issued.status },
            document: child.document,
            url: state.page.frame,
        }
    }
    const result = await observe(state, message.goal, previous)
    state.phase = "reading"
    return result
}

async function execute(state, message) {
    requireState(!state.stopping)
    if (message.op === "finish") {
        await release(state)
        return { ok: true }
    }
    if (message.op === "hello") {
        const tab = await frame(state)
        return { url: tab.url }
    }
    if (message.op === "open") {
        const tab = await frame(state)
        const url = address(state, message.url)
        if (!state.page) requireState(tab.url === url && tab.loaderId === state.initial)
        if (tab.url !== url) {
            await gate(state)
            if (message.operation && state.page?.lookup === url) state.lookup = { url, operation: message.operation }
            requireState(state.page && (state.page.next === url || state.page.lookup === url))
            state.phase = "reading"
            state.invalid = false
            const navigation = await send(state, "Page.navigate", { url, frameId: tab.id })
            requireState(!navigation.errorText)
            const until = Date.now() + 10000
            while ((await frame(state)).url !== url && Date.now() < until) await delay(40)
            requireState((await frame(state)).url === url)
        }
        return observe(state, message.goal)
    }
    const child = !!state.recipient?.document && message.document === state.recipient.document
    requireState(state.document && (child || message.document === state.document) && !state.invalid)
    const inspect = child ? inCard : run
    if (message.op === "check") return { ok: await valid(state) }
    if (message.op === "card") {
        requireState(state.recipient && message.url === state.page.frame && (await valid(state)))
        const world = await send(state, "Page.createIsolatedWorld", {
            frameId: state.recipient.id,
            worldName: "Tandem payment form",
        })
        state.recipient.context = world.executionContextId
        const page = await inCard(state, (await source) + "\n;(globalThis.binding=tandemPrivateForm(true,'card')).page")
        requireState(await valid(state))
        state.recipient.page = page
        state.recipient.document = crypto.randomUUID()
        return { page, document: state.recipient.document, url: message.url }
    }
    if (message.op === "fill") {
        await gate(state)
        state.phase = "private"
        return { status: await inspect(state, "binding.deliver(" + JSON.stringify(message.values) + ")") }
    }
    if (message.op === "pack") return { text: state.navigation || (await inspect(state, "binding.pack()")) }
    if (message.op === "prepare") {
        requireState(!state.held && ["private", "reading"].includes(state.phase))
        if (!child) address(state, state.page.action)
        await gate(state)
        state.phase = "armed"
        state.card = child
        const result = child
            ? await inCard(state, "binding.startCard()")
            : await run(
                  state,
                  "(() => {const mode=binding.activate(true);return {mode,body:mode==='native'?binding.observeNavigation(" +
                      JSON.stringify(state.document) +
                      "):null}})()",
              )
        requireState(result.mode !== "changed")
        state.navigation = result.body
        const deadline = Date.now() + 6000
        while (!state.held && !state.invalid && Date.now() < deadline && sharing === state) await delay(25)
        requireState(state.held && !state.invalid && (await valid(state)))
        state.phase = "held"
        const { request } = state.held
        const type = Object.entries(request.headers).find(([name]) => name.toLowerCase() === "content-type")?.[1] || ""
        return { request: { url: request.url, method: request.method, body: request.postData, type } }
    }
    if (message.op === "submit" && child === state.card) return submit(state, message)
    throw new Error("Unknown request")
}

chrome.debugger.onEvent.addListener((target, method, params) => {
    const state = sharing
    if (!state || state.target.tabId !== target.tabId) return
    if (method === "Fetch.requestPaused") intercept(state, params).catch(() => stop(state))
    if (
        method === "Runtime.bindingCalled" &&
        params.executionContextId === state.context &&
        params.name === "tandemCheck" &&
        state.document &&
        params.payload.startsWith(state.document + ":") &&
        (state.phase === "armed" || state.phase === "held")
    ) {
        if (params.payload !== state.document + ":valid") state.invalid = true
        state.check?.(!state.invalid)
    }
    if (state.response && params.requestId === state.response.id) {
        if (method === "Network.responseReceived") state.response.completed = true
        if (method === "Network.loadingFailed") state.response.failed = true
    }
    if (
        state.recipient &&
        state.phase !== "sent" &&
        ((method === "Page.frameNavigated" && params.frame.id === state.recipient.id) ||
            (["Page.frameDetached", "Page.navigatedWithinDocument", "Page.frameStartedLoading"].includes(method) &&
                params.frameId === state.recipient.id))
    )
        state.invalid = true
    if (method === "Page.navigatedWithinDocument" && params.frameId === state.frame && state.phase === "held")
        state.invalid = true
    if (method === "Page.frameNavigated" && !params.frame.parentId) {
        try {
            address(state, params.frame.url)
            if (state.document && !["sent", "reading"].includes(state.phase)) state.invalid = true
        } catch {
            stop(state)
        }
    }
})
chrome.debugger.onDetach.addListener((target) => {
    if (sharing?.target.tabId === target.tabId) stop(sharing)
})
chrome.tabs.onRemoved.addListener((id) => {
    if (sharing?.target.tabId === id) stop(sharing)
})

async function share(tab) {
    if (sharing) return stop(sharing)
    const url = new URL(tab.url)
    requireState(guest(url) && !url.username && !url.password)
    const state = { target: { tabId: tab.id }, origin: url.origin, phase: "reading" }
    sharing = state
    try {
        await chrome.debugger.attach(state.target, "1.3")
        await send(state, "Page.enable")
        await send(state, "Runtime.enable")
        await send(state, "Runtime.addBinding", { name: "tandemCheck", executionContextName: "Tandem private form" })
        const selected = await frame(state)
        requireState(selected.url === url.href)
        state.initial = selected.loaderId
        const port = chrome.runtime.connectNative("app.tandem.browser")
        state.port = port
        port.onDisconnect.addListener(async () => {
            const failed = !!chrome.runtime.lastError
            await stop(state)
            if (failed && !sharing) {
                await chrome.action.setBadgeText({ tabId: tab.id, text: "!" }).catch(() => {})
                await chrome.action
                    .setTitle({ tabId: tab.id, title: "Open Vault in Tandem and choose Set Up Chrome" })
                    .catch(() => {})
            }
        })
        let chain = Promise.resolve()
        port.onMessage.addListener((message) => {
            chain = chain
                .then(async () => {
                    try {
                        const data = await execute(state, message)
                        requireState(sharing === state)
                        port.postMessage({ id: message.id, ...data })
                    } catch {
                        if (sharing === state) port.postMessage({ id: message.id, failed: true })
                    }
                })
                .catch(() => stop(state))
        })
        await chrome.action.setBadgeText({ tabId: tab.id, text: "ON" })
        await chrome.action.setTitle({ tabId: tab.id, title: "Stop sharing this tab" })
    } catch {
        await stop(state)
    }
}

chrome.action.onClicked.addListener((tab) => share(tab).catch(() => {}))
