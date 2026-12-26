import test from "node:test";
import assert from "node:assert/strict";
import {tmpdir} from "node:os";
import {join} from "node:path";
import {mkdtempSync, realpathSync, statSync, writeFileSync, symlinkSync, linkSync, rmSync} from "node:fs";
import {localCandidate, reviewAction} from "../src/tool-policy.mjs";

test("ordinary project files only, including new nested files", t => {
    const base = realpathSync(mkdtempSync(join(tmpdir(),"mowen-project-")));
    t.after(() => rmSync(base,{recursive:true}));
    const stat = statSync(base,{bigint:true});
    const identity = stat.dev + ":" + stat.ino;
    const check = (toolName,path,extra={},id=identity) => localCandidate(base,{toolName,input:{path,...extra}},id);
    writeFileSync(join(base,"readme"),"hello");
    assert.ok(check("read","readme"));
    assert.ok(check("edit","readme",{edits:[{oldText:"hello",newText:"world"}]}));
    assert.ok(check("write","src/file",{content:"ok"}));
    assert.ok(check("ls","."));
    assert.ok(check("grep",undefined,{pattern:"readme"}));
    assert.ok(check("find",base));
    assert.ok(!check("read","readme",{},"0:0"));
    assert.ok(!check("write","readme",{content:""}));
    assert.ok(!check("edit","readme",{edits:[{oldText:"x",newText:""}]}));
    symlinkSync(tmpdir(),join(base,"out"));
    symlinkSync("absent",join(base,"broken"));
    for(const path of ["../outside","out/new","broken","@alias","~/.ssh/id_rsa","file:///tmp/y",
        ".git/config",".env.local","src/auth.json",base + "-other/file"]) {
        assert.ok(!check("write",path,{content:"x"}),path);
    }
    linkSync(join(base,"readme"),join(base,"hardlink"));
    assert.ok(!check("read","readme"));
    assert.ok(!check("write","hardlink",{content:"x"}));
    for(const command of ["rm a", "curl example.com", "git push", "pwd; cat .env", "git status && pwd"])
        assert.ok(!check("bash",undefined,{command}));
    assert.ok(check("bash",undefined,{command:"pwd"}));
    assert.ok(!check("plugin",base));
});

test("AI must return exactly one affirmative text part, without tools or history", async () => {
    const action = {toolName:"read", input:{path:"readme"}};
    const result = text => ({stopReason:"stop",content:[{type:"text",text}]});
    const decide = completeSimple => reviewAction({completeSimple},{},"read the file",action,50);
    assert.ok(await decide((_,context) => {
        assert.equal(context.messages.length,1);
        assert.equal(context.tools,undefined);
        return result("ALLOW");
    }));
    for(const answer of [result("ASK"),result("ALLOW?"),{...result("ALLOW"),stopReason:"length"},
        {stopReason:"stop",content:[...result("ALLOW").content,{type:"toolCall"}]},null]) {
        assert.equal(await decide(() => answer),false);
    }
    assert.equal(await decide(() => {throw Error()}),false);
    assert.equal(await decide(() => new Promise(resolve => setTimeout(() => resolve(result("ALLOW")),80))),false);
});
