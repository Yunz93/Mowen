// SPDX-License-Identifier: MPL-2.0
import test from "node:test";
import assert from "node:assert/strict";
import {spawn} from "node:child_process";
import {once} from "node:events";
import {copyFileSync, mkdtempSync, rmSync, symlinkSync} from "node:fs";
import {createInterface} from "node:readline";
import {tmpdir} from "node:os";
import {join} from "node:path";

// Exercise the pinned SDK and its real loopback server. No account or external requests.
const runtime = process.env.MOWEN_PI_RUNTIME;
const mock = `globalThis.fetch = async (url, init) => {
    if (String(url) === "https://auth.openai.com/oauth/token") {
        if (init.body.get("redirect_uri") !== "http://localhost:1455/auth/callback" ||
            init.body.get("code") !== "test-code" || !init.body.get("code_verifier")) throw Error("Invalid Codex exchange");
        if (process.env.RESULT === "expired") return new Response('{"error":"invalid_grant","detail":"test-code"}',{status:400});
        if (process.env.RESULT === "denied") return new Response("test-access",{status:403});
        if (process.env.RESULT === "tls") throw new TypeError("fetch failed",{cause:{code:"CERT_HAS_EXPIRED"}});
        const claims = {"https://api.openai.com/auth":{chatgpt_account_id:"test-account"}};
        return Response.json({access_token:"test-access."+Buffer.from(JSON.stringify(claims)).toString("base64url")+".test",
            refresh_token:"test-refresh", expires_in:3600});
    }
    if (String(url) !== "https://auth.openai.com/api/accounts/oauth/token" ||
        init.body.get("code") !== "test-code" || init.body.get("client_id") !== "test-client" ||
        !init.body.get("code_verifier")) throw Error("Unexpected OAuth request");
    return Response.json({access_token:"test-access", refresh_token:"test-refresh", id_token:"test-id",
        expires_in:3600, scope:"chatgpt.tokens.use.direct"});
};`;

// Multiple cold SDK starts share this flow. Bound each process separately so a slow
// Intel runner can finish the sequence without masking a stalled callback.
const processTimeout = 30_000;
test("OpenAI browser login persists its installation ID and credential across Pi processes",
    {skip:!runtime, timeout:180_000}, async t => {
    const dir = mkdtempSync(join(tmpdir(), "mowen login-"));
    const active = new Set();
    t.after(async () => {
        await Promise.all([...active].map(async child => {
            const closed = once(child, "close");
            child.kill("SIGKILL");
            await closed;
        }));
        rmSync(dir, {recursive:true, force:true});
    });
    symlinkSync(join(runtime, "node_modules"), join(dir, "node_modules"));
    copyFileSync(new URL("../pi-admin.mjs", import.meta.url), join(dir, "pi-admin.mjs"));
    function start(op, provider = "openai", result = "") {
        const child = spawn(join(runtime, "bin/node"), ["--import", "data:text/javascript," + encodeURIComponent(mock),
            "pi-admin.mjs", op, provider], {cwd:dir, timeout:processTimeout, killSignal:"SIGKILL",
                env:{HOME:dir, PI_CODING_AGENT_DIR:dir, CI:"1", RESULT:result}});
        active.add(child);
        child.once("close", () => active.delete(child));
        const lines = createInterface({input:child.stdout})[Symbol.asyncIterator]();
        return {child, exit:once(child, "exit"), async next() {
            const line = await lines.next();
            if (line.done) {
                const reason = child.killed ? `timed out after ${processTimeout}ms` : "exited without a result";
                assert.fail(`Pi ${op} (${provider}) ${reason}`);
            }
            assert.doesNotMatch(line.value, /test-access|test-refresh|test-code/);
            return JSON.parse(line.value);
        }};
    }
    async function begin() {
        const login = start("login");
        const auth = new URL((await login.next()).url);
        assert.equal(auth.origin, "https://auth.openai.com");
        assert.ok((await login.next()).prompt);
        const host = auth.searchParams.get("ext_agent_host_id");
        assert.match(host, /^urn:uuid:[a-f0-9-]{36}$/);
        const callback = new URL(auth.searchParams.get("redirect_uri"));
        assert.equal(callback.href, "http://127.0.0.1:1455/auth/callback");
        callback.searchParams.set("code", "test-code");
        callback.searchParams.set("client_id", "test-client");
        callback.searchParams.set("state", auth.searchParams.get("state"));
        return {login, host, callback};
    }
    const {login,host,callback} = await begin();
    const busy = start("login");
    assert.equal((await busy.next()).error, "callback_busy");
    assert.equal((await busy.exit)[0], 1);
    const response = await fetch(callback);
    assert.equal(response.status, 200);
    await response.text();
    assert.equal((await login.next()).done, true);
    assert.equal((await login.exit)[0], 0);
    const catalog = start("catalog");
    assert.equal((await catalog.next()).providers.find(p => p.id === "openai").signed, true);
    assert.equal((await catalog.exit)[0], 0);
    const available = start("available");
    available.child.stdin.end(JSON.stringify({oauth:true}));
    const {models} = await available.next();
    assert.ok(models.length && models.every(m => m.endpoint.startsWith("https://")));
    assert.equal((await available.exit)[0],0);
    // Cancel at the browser prompt, then make sure the callback port can be reused.
    const pending = await begin();
    pending.login.child.kill("SIGTERM");
    await pending.login.exit;
    const retry = await begin();
    assert.equal(retry.host, host);
    retry.callback.searchParams.set("state","wrong");
    retry.login.child.stdin.write(JSON.stringify({text:retry.callback.href})+"\n");
    assert.equal((await retry.login.next()).error, "callback_invalid");
    assert.equal((await retry.login.exit)[0], 1);

    const codex = start("login", "openai-codex");
    assert.match((await codex.next()).choices[0], /browser/i);
    codex.child.stdin.write(JSON.stringify({index:0})+"\n");
    const url = new URL((await codex.next()).url);
    assert.equal(url.origin,"https://auth.openai.com");
    assert.ok((await codex.next()).prompt);
    const invalid = new URL(url.searchParams.get("redirect_uri"));
    invalid.searchParams.set("state","wrong");
    invalid.searchParams.set("code","test-code");
    codex.child.stdin.write(JSON.stringify({text:invalid.href})+"\n");
    assert.equal((await codex.next()).error,"callback_invalid");
    assert.equal((await codex.exit)[0],1);

    // Codex sends a success page before exchanging the code. Only "done"
    // after persistence means the client is signed in.
    for (const [result, expected] of [["ok",null],["expired","code_expired"],["denied","token_403"],["tls","token_tls"]]) {
        const flow = start("login","openai-codex",result);
        assert.match((await flow.next()).choices[0], /browser/i);
        flow.child.stdin.write(JSON.stringify({index:0})+"\n");
        const auth = new URL((await flow.next()).url);
        assert.ok((await flow.next()).prompt);
        const back = new URL(auth.searchParams.get("redirect_uri"));
        back.hostname = "127.0.0.1";
        back.searchParams.set("state",auth.searchParams.get("state"));
        back.searchParams.set("code","test-code");
        const page = await fetch(back);
        assert.equal(page.status,200);
        await page.text();
        assert.deepEqual(await flow.next(), expected ? {error:expected} : {done:true});
        assert.equal((await flow.exit)[0], expected ? 1 : 0);
    }
    const previous = start("catalog");
    assert.equal((await previous.next()).providers.find(p => p.id === "openai-codex").signed, true);
    assert.equal((await previous.exit)[0], 0);

    const logout = start("logout");
    assert.equal((await logout.next()).done, true);
    assert.equal((await logout.exit)[0], 0);
    const refreshed = start("catalog");
    assert.equal((await refreshed.next()).providers.find(p => p.id === "openai").signed, false);
    assert.equal((await refreshed.exit)[0], 0);
});

test("Codex worker uses the pinned proxy client only for routed official URLs", {skip:!runtime, timeout:10000}, async t => {
    const {createServer} = await import("node:http");
    const {openAIFetch} = await import("../src/openai-network.mjs");
    const proxy = createServer();
    const requests = [];
    proxy.on("connect", (request, socket) => {
        requests.push(request.url);
        socket.end("HTTP/1.1 407 Proxy Authentication Required\r\nContent-Length: 0\r\n\r\n");
    });
    proxy.listen(0, "127.0.0.1");
    await once(proxy, "listening");
    t.after(() => proxy.close());
    const route = "http://127.0.0.1:" + proxy.address().port;
    const direct = () => "direct";
    const routed = openAIFetch(runtime, {"chatgpt.com":route,"auth.openai.com":route}, direct);
    assert.equal(openAIFetch(runtime, {}, direct), direct);
    assert.equal(routed("https://api.openai.com/v1/models"), "direct");
    assert.equal(routed("https://chatgpt.com.example.org/"), "direct");
    assert.equal(routed("http://127.0.0.1:1455/auth/callback"), "direct");
    for (const host of ["auth.openai.com","chatgpt.com"]) {
        await assert.rejects(routed("https://" + host, {signal:AbortSignal.timeout(3000)}));
    }
    assert.deepEqual(requests, ["auth.openai.com:443","chatgpt.com:443"]);
});
