// SPDX-License-Identifier: MPL-2.0
import test from "node:test";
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
    const models = list("openai",{key}).models;
    assert.deepEqual(models.map(m=>m.id),["gpt-4o-mini"]);
    assert.ok(models[0].levels.length && models[0].endpoint.startsWith("https://"));
    assert.deepEqual(list("",{key,endpoint:"https://local.invalid/tenant/v1/chat/completions"}).models.map(m=>m.id),["sample"]);
    assert.deepEqual(list("",{key,endpoint:"https://generativelanguage.googleapis.com/v1beta/openai/chat/completions"}).models.map(m=>m.id),["chat"]);
    assert.equal(list("",{key,endpoint:"http://local.invalid/v1/chat/completions"}).error,"directory");
    assert.equal(list("",{key,endpoint:"https://local.invalid/no-list"}).error,"directory");
});
