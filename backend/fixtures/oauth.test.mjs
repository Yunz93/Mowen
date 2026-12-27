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
    if (String(url) !== "https://auth.openai.com/api/accounts/oauth/token" ||
        init.body.get("code") !== "test-code" || init.body.get("client_id") !== "test-client" ||
        !init.body.get("code_verifier")) throw Error("Unexpected OAuth request");
    return Response.json({access_token:"test-access", refresh_token:"test-refresh", id_token:"test-id",
        expires_in:3600, scope:"chatgpt.tokens.use.direct"});
};`;

// Nine cold SDK starts share this flow. Bound each process separately so a slow
// Intel runner can finish the sequence without masking a stalled callback.
const processTimeout = 30_000;
test("OpenAI browser login persists its installation ID and credential across Pi processes",
    {skip:!runtime, timeout:120_000}, async t => {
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
    function start(op, provider = "openai") {
        const child = spawn(join(runtime, "bin/node"), ["--import", "data:text/javascript," + encodeURIComponent(mock),
            "pi-admin.mjs", op, provider], {cwd:dir, timeout:processTimeout, killSignal:"SIGKILL",
                env:{HOME:dir, PI_CODING_AGENT_DIR:dir, CI:"1"}});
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

    const logout = start("logout");
    assert.equal((await logout.next()).done, true);
    assert.equal((await logout.exit)[0], 0);
    const refreshed = start("catalog");
    assert.equal((await refreshed.next()).providers.find(p => p.id === "openai").signed, false);
    assert.equal((await refreshed.exit)[0], 0);
});
