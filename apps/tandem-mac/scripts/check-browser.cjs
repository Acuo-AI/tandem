const { chromium } = require("playwright")
const fs = require("node:fs")
const path = require("node:path")
const net = require("node:net")
const { spawn } = require("node:child_process")
const { once } = require("node:events")
const assert = require("node:assert/strict")
const os = require("node:os")
const { randomUUID } = require("node:crypto")

async function run(closeTab) {
    const binary = path.resolve(process.argv[2])
    const extension = fs.realpathSync(process.argv[3])
    const scratch = fs.mkdtempSync(path.join(os.tmpdir(), "shared-chrome-"))
    const hosts = path.join(scratch, "NativeMessagingHosts")
    fs.mkdirSync(hosts)
    const socket = path.join("/private/tmp", "tandem-" + randomUUID() + ".sock")
    const forwarding = net.createServer()
    forwarding.listen(socket)
    await once(forwarding, "listening")
    fs.chmodSync(socket, 0o600)
    const bridge = path.join(scratch, "bridge.cjs")
    fs.writeFileSync(
        bridge,
        "#!" +
            process.execPath +
            '\nconst peer=require("node:net").connect(' +
            JSON.stringify(socket) +
            ')\nprocess.stdin.pipe(peer).pipe(process.stdout)\npeer.on("close",()=>process.exit())\n',
        { mode: 0o700 },
    )
    let browser, app, peer
    try {
        browser = await chromium.launchPersistentContext(scratch, {
            channel: "chromium",
            headless: true,
            args: ["--disable-extensions-except=" + extension, "--load-extension=" + extension],
        })
        const worker = browser.serviceWorkers()[0] || (await browser.waitForEvent("serviceworker", { timeout: 10000 }))
        const origin = new URL(worker.url()).host
        fs.writeFileSync(
            path.join(hosts, "app.tandem.browser.json"),
            JSON.stringify({
                name: "app.tandem.browser",
                description: "Tandem",
                path: bridge,
                type: "stdio",
                allowed_origins: ["chrome-extension://" + origin + "/"],
            }),
        )
        const untouched = browser.pages()[0]
        const page = await browser.newPage()
        const firstURL = untouched.url()
        const check = () => assert.equal(untouched.url(), firstURL)
        app = spawn(binary, ["--selftest"], {
            env: { ...process.env, TANDEM_PRIVATE_SITE_SELFTEST: "1", TANDEM_CHROME_SELFTEST: "1" },
            stdio: ["ignore", "inherit", "inherit", "pipe"],
        })
        const result = once(app, "exit")
        const pipe = app.stdio[3]
        let bytes = Buffer.alloc(0)
        const timer = setTimeout(() => {
            app.kill()
        }, 120000)
        try {
            for await (const data of pipe) {
                bytes = Buffer.concat([bytes, data])
                while (bytes.length >= 4 && bytes.length >= bytes.readUInt32LE(0) + 4) {
                    const size = bytes.readUInt32LE(0) + 4
                    const packet = bytes.subarray(0, size)
                    bytes = bytes.subarray(size)
                    const frame = JSON.parse(packet.subarray(4))
                    if (frame.navigateChild) {
                        const child = page.frames().find((candidate) => candidate.parentFrame())
                        const owner = page.locator("iframe")
                        const original = await owner.getAttribute("src")
                        assert.equal(child.url(), original)
                        if (frame.navigateChild === "navigate") await child.goto(new URL("/moved", original).href)
                        else
                            await child
                                .locator('[name="number"]')
                                .evaluate((field) => field.replaceWith(field.cloneNode(true)))
                        assert.equal(await owner.getAttribute("src"), original)
                        pipe.write(Buffer.from([5, 0, 0, 0, ...Buffer.from("moved")]))
                        continue
                    }
                    if (frame.stop) {
                        if (closeTab) {
                            await page.close()
                            await worker.evaluate(async () => {
                                const until = Date.now() + 5000
                                while (sharing && Date.now() < until) await delay(30)
                                requireState(!sharing)
                            })
                        } else
                            assert(
                                await worker.evaluate(async () => {
                                    const target = sharing.target
                                    await stop(sharing)
                                    try {
                                        await chrome.debugger.sendCommand(target, "Page.getFrameTree")
                                        return false
                                    } catch {
                                        return !sharing
                                    }
                                }),
                            )
                        pipe.write(Buffer.from([7, 0, 0, 0, ...Buffer.from("stopped")]))
                        continue
                    }
                    if (!frame.share) {
                        assert(peer)
                        peer.write(packet)
                        continue
                    }
                    assert.equal(frame.origin, "chrome-extension://" + origin + "/")
                    const address = new URL(frame.share)
                    assert.equal(address.hostname, "127.0.0.1")
                    check()
                    if (peer) {
                        await worker.evaluate(async () => {
                            await stop(sharing)
                        })
                        peer.unpipe(pipe)
                        peer.destroy()
                        peer = undefined
                    }
                    await page.goto(address.href)
                    if (address.pathname !== "/shop-late")
                        await page.locator("form").waitFor({ state: "attached", timeout: 8000 })
                    const ready = once(forwarding, "connection", { signal: AbortSignal.timeout(7000) })
                    await worker.evaluate(async (url) => {
                        const [tab] = await chrome.tabs.query({ active: true, currentWindow: true })
                        await share({ id: tab.id, url })
                    }, address.href)
                    ;[peer] = await ready
                    const exclusive = await worker.evaluate(async () => {
                        const others = (await chrome.tabs.query({ currentWindow: true })).filter(
                            (tab) => tab.id !== sharing.target.tabId,
                        )
                        if (!others.length) return false
                        for (const tab of others) {
                            try {
                                await chrome.debugger.sendCommand({ tabId: tab.id }, "Page.getFrameTree")
                                return false
                            } catch {}
                        }
                        return true
                    })
                    assert(exclusive)
                    peer.pipe(pipe, { end: false })
                    console.log("Shared", address.pathname)
                }
            }
            const [status] = await result
            assert.equal(status, 0)
            check()
            assert(await worker.evaluate(() => !sharing))
        } finally {
            clearTimeout(timer)
        }
    } finally {
        if (app && app.exitCode === null) app.kill()
        peer?.destroy()
        forwarding.close()
        await browser?.close()
    }
}

run(false)
    .then(() => run(true))
    .catch((error) => {
        console.error(error.message)
        process.exitCode = 1
    })
