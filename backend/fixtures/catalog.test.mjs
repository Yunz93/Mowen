// SPDX-License-Identifier: MPL-2.0
import test from "node:test";
import {measureReply} from "../src/pricing.mjs";
import assert from "node:assert/strict";
import {spawnSync} from "node:child_process";
import {copyFileSync, mkdtempSync, rmSync, symlinkSync} from "node:fs";
import {tmpdir} from "node:os";
import {join} from "node:path";

const runtime = process.env.MOWEN_PI_RUNTIME;
const mock = `globalThis.fetch = async (url, init) => {
    if (init.redirect !== "error") throw Error("unexpected redirect policy");
    const auth = init.headers.Authorization;
    if (auth === "Bearer rejected") return new Response("", {status:401});
    if (auth === "Bearer restricted") return new Response("", {status:403});
    if (String(url) === "https://api.deepseek.com/models" && auth === "Bearer test-only")
        return Response.json({data:[{id:"deepseek-v4-flash"}]});
    if (String(url) === "https://api.openai.com/v1/models" && auth === "Bearer test-only")
        return Response.json({data:[{id:"gpt-4o-mini"},{id:"unsupported-by-pi"}]});
    if (String(url) === "https://local.invalid/tenant/v1/models" && auth === "Bearer test-only")
        return Response.json({data:[{id:"sample"},{id:"sample"},{id:"text-embedding-ada"}]});
    if (url.host === "generativelanguage.googleapis.com" && init.headers["x-goog-api-key"] === "test-only") {
        if (url.searchParams.get("pageToken") === "next")
            return Response.json({models:[{name:"models/chat",supportedGenerationMethods:["generateContent"]}]});
        return Response.json({models:[{name:"models/other",supportedGenerationMethods:["embedContent"]}],nextPageToken:"next"});
    }
    throw Error("unexpected address or key");
};`;

test("catalog is metadata only, discovery scopes models to the selected provider and credential",
    {skip:!runtime}, t => {
    const dir = mkdtempSync(join(tmpdir(), "mowen directory-"));
    t.after(() => rmSync(dir, {recursive:true, force:true}));
    symlinkSync(join(runtime, "node_modules"), join(dir, "node_modules"));
    copyFileSync(new URL("../pi-admin.mjs", import.meta.url), join(dir, "pi-admin.mjs"));
    function run(op, provider, body) {
        const child = spawnSync(join(runtime,"bin/node"),["--import","data:text/javascript,"+encodeURIComponent(mock),
            "pi-admin.mjs",op,provider], {cwd:dir,env:{HOME:dir,PI_CODING_AGENT_DIR:dir,CI:"1"},
            input:JSON.stringify(body),encoding:"utf8",timeout:15000});
        assert.equal(child.status,0,child.stderr);
        assert.doesNotMatch(child.stdout,/test-only|rejected/);
        return JSON.parse(child.stdout);
    }
    const providers = run("catalog","").providers;
    assert.ok(providers.some(p=>p.id === "openai" && !p.signed));
    assert.ok(providers.every(p=>!("models" in p)));
    const key = "test-only";
    const list = (provider, body) => run("available",provider,body);
    assert.equal(list("openai",{oauth:true}).error,"credentials");
    assert.equal(list("openai",{key:"rejected"}).error,"credentials");
    assert.equal(list("deepseek",{key:"restricted"}).error,"forbidden");
    assert.deepEqual(list("deepseek",{key}).models.map(m=>m.id),["deepseek-v4-flash"]);
    assert.deepEqual(list("",{key,endpoint:"https://api.deepseek.com/chat/completions"}).models.map(m=>m.id),["deepseek-v4-flash"]);
    const models = list("openai",{key}).models;
    assert.deepEqual(models.map(m=>m.id),["gpt-4o-mini"]);
    assert.ok(models[0].levels.length && models[0].endpoint.startsWith("https://"));
    assert.deepEqual(list("",{key,endpoint:"https://local.invalid/tenant/v1/chat/completions"}).models.map(m=>m.id),["sample"]);
    assert.deepEqual(list("",{key,endpoint:"https://generativelanguage.googleapis.com/v1beta/openai/chat/completions"}).models.map(m=>m.id),["chat"]);
    assert.equal(list("",{key,endpoint:"http://local.invalid/v1/chat/completions"}).error,"directory");
    assert.equal(list("",{key,endpoint:"https://local.invalid/no-list"}).error,"directory");
});

function quote(provider, model, usage, fast = false, when = "2026-12-28T01:00:00Z") {
    return measureReply({catalog:{provider}, model, fast}, usage, new Date(when));
}

test("API equivalents use total prompt length including cache, Fast and write TTL", () => {
    const usage = {input:270000,output:1000,cacheRead:2000};
    assert.equal(quote("openai","gpt-6.3-astra",usage).cost, 2.2008);
    assert.equal(quote("openai-codex","gpt-6.3-astra",{...usage,cacheWrite:1},true).cost,
        (270000*32 + 1000*120 + 2000*1.6 + 40)/1e6);
    assert.equal(quote("openai","gpt-5.5",{output:1000000},true).cost,75);
    assert.equal(quote("google","gemini-3.1-pro-preview",{input:200000}).cost,.4);
    assert.equal(quote("google","gemini-3.1-pro-preview",{input:200000,cacheRead:1}).cost,.8000004);
    assert.equal(quote("google-ai-ultra","gemini-4-carbon",{output:1000000}).cost,20);
    assert.equal(quote("google","gemini-3.8-flash",{output:1000000}).cost,3.75);
    assert.equal(quote("google","gemini-3.8-flash",{output:1000000},false,"2027-01-01").cost,7.5);
    assert.equal(quote("google","gemini-2.5-flash",{output:1000000}).cost,2.5);
    assert.equal(quote("google","gemini-4-argon",{output:1000000}).cost,20);
    assert.equal(quote("openai","gpt-6.2-astra-healthcare",{output:1000000}).cost,40);
    assert.equal(quote("openai","gpt-6.2-astra-healthcare",{input:1},false,"2027-01-01").cost,null);
    assert.equal(quote("minimax","MiniMax-M3",{input:512000}).cost,.1536);
    assert.equal(quote("minimax-cn","MiniMax-M3",{input:512000,cacheRead:1}).cost,2.15040084);
    const claude = quote("anthropic","claude-sonnet-4-6",{input:1,output:2,cacheRead:10,cacheWrite:5,cacheWrite1h:1});
    assert.equal(claude.cost,(3+30+3+15+6)/1e6);
    assert.equal(claude.tokens,18);
    assert.equal(claude.cache,15);
    assert.equal(quote("anthropic","claude-haiku-5-5",{input:100000,output:1}).cost,.0100005);
    assert.equal(quote("anthropic","claude-haiku-5-5",{input:100001,output:1}).cost,.050003);
});

test("regional and subscription routes retain currency and distinct cache rates", () => {
    for (const [provider, model, currency, total] of [
        ["moonshotai","kimi-k3.1-pro","USD",12.2],
        ["moonshotai-cn","kimi-k3.1-pro","CNY",82.3],
        ["kimi-coding","k3.1-pro","USD",12.2],
        ["zai","glm-5.4","USD",6.06],
        ["zai-coding-cn","glm-5.4","CNY",38],
        ["minimax","MiniMax-M4","USD",3.95],
        ["minimax-cn","MiniMax-M4","CNY",25.3]
    ]) {
        const row = quote(provider,model,{input:1000,output:1000,cacheRead:1000,cost:{total:99}});
        assert.equal(row.currency,currency);
        assert.ok(Math.abs(row.cost*1000-total)<1e-10,provider);
    }
});

test("DeepSeek peak windows exclude weekends and holidays", () => {
    for (const [time,peak] of [
        ["2026-12-28T00:59Z",false],["2026-12-28T01:00Z",true],["2026-12-28T04:00Z",false],
        ["2026-12-28T06:00Z",true],["2026-12-28T10:00Z",false],["2026-12-27T02:00Z",false],
        ["2027-01-01T02:00Z",false]
    ]) {
        assert.equal(quote("deepseek","deepseek-v4-pro",{output:1e6},false,time).cost, peak ? 3.96 : 1.98);
        assert.equal(quote("minimax-cn","DeepSeek-Flash",{input:1e6},false,time).cost, peak ? 2 : 1);
    }
});

test("never invent prices from partial usage, proxy models, unsupported tiers or the Pi cost", () => {
    const usage = {input:1000, cost:{total:77}};
    assert.equal(quote("openrouter","gpt-5.5",usage).cost,null);
    assert.equal(quote("openai","gpt-5.5-unknown",usage).cost,null);
    assert.equal(quote("openai","gpt-5.4-pro",usage,true).cost,null);
    assert.equal(quote("openai","gpt-5.4",{totalTokens:23}).cost,null);
    assert.equal(quote("openai","gpt-5.4",{cacheWrite:1}).cost,null);
    assert.equal(quote("openai","gpt-5.4",{input:0}),undefined);
    assert.equal(measureReply({endpoint:"https://proxy.invalid/v1/chat/completions",model:"gpt-5.4"},usage).cost,null);
    assert.equal(measureReply({endpoint:"https://api.openai.com/v1/chat/completions",model:"gpt-5.4"},usage).cost,.0025);
});
