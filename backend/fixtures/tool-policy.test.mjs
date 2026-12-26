import test from "node:test";
import assert from "node:assert/strict";
import {tmpdir} from "node:os";
import {join} from "node:path";
import {mkdtempSync, mkdirSync, readFileSync, realpathSync, statSync, writeFileSync, symlinkSync, linkSync, rmSync} from "node:fs";
import {spawnSync} from "node:child_process";
import {sandboxLaunch, projectBash} from "../src/project-shell.mjs";
import {localCandidate, projectCommand, reviewAction} from "../src/tool-policy.mjs";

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

test("project commands classify the entire call before invoking a model", () => {
    const classify = command => projectCommand("/project", {command});
    for (const command of ["pwd && ls -lah && cat sample.txt", "cd /project && rg -i hello . | head -10",
        "git status --short && git diff --stat", "sed -n '2,15p' src/file", "find . -name '*.swift'",
        "npm run build", "pwd\nls -la", "pnpm test", "swift test", "cargo test --release", "mkdir -p dist"]) {
        assert.equal(classify(command),"sandbox",command);
    }
    for (const command of ["rm a", "git status && git clean -xdf", "git -C . push", "find . -delete",
        "ls; sudo echo ok", "pwd | curl x", "cat /etc/passwd", "ls && cat ../x", "cat ~/.ssh/id_rsa",
        "cat .env.local", "cat /project-other/x", "ls && /bin/rm x", "echo x > .git/config",
        "cat $(cat auth.json)", "git reset --hard", "ls\nrm a", "sed -i '' s/a/b/g f"]) {
        assert.equal(classify(command),"ask",command);
    }
    assert.equal(projectCommand("/project",{command:"pwd",cwd:"/tmp"}),"ask");
    assert.equal(classify("node -p '1+1'"),"review");
    assert.equal(classify("echo test > artifact.txt"),"review");
    assert.equal(classify("pwd & node local.js"),"review");
});

test("automatic shell grants are one-shot and bound to the reviewed command", async () => {
    const grants = new Map([["id",{outside:true,command:"pwd"}]]);
    const bash = projectBash({createBashToolDefinition:() => ({execute:() => "executed"})}, "/project", "/agent", grants);
    await assert.rejects(bash.execute("id",{command:"ls"}));
    await assert.rejects(bash.execute("id",{command:"pwd"}));
    grants.set("id",{outside:true,command:"pwd"});
    assert.equal(await bash.execute("id",{command:"pwd"}), "executed");
});

test("macOS confines a subprocess even when a project script requests more access",
    {skip:process.platform !== "darwin"}, t => {
    const root = realpathSync(mkdtempSync(join(tmpdir(),"mowen test-")));
    t.after(() => rmSync(root,{recursive:true,force:true}));
    const project = join(root,"project"), temp = join(root,"scratch"), agent = join(root,"agent");
    for (const path of [project, temp, agent, join(project,".git")]) mkdirSync(path);
    writeFileSync(join(root,"outside"),"untouched");
    writeFileSync(join(project,".env"),"example");
    symlinkSync(join(root,"outside"),join(project,"alias"));
    writeFileSync(join(project,"check.cjs"),`
        const fs = require("node:fs");
        fs.writeFileSync("artifact","ok");
        fs.writeFileSync(process.env.TMPDIR+"/tmp","ok");
        const blocked = fn => {
            try { fn(); } catch (e) { if (["EPERM","EACCES"].includes(e.code)) return; throw e; }
            throw Error("operation should have been blocked");
        };
        blocked(() => fs.writeFileSync("../outside","changed"));
        blocked(() => fs.writeFileSync("alias","changed"));
        blocked(() => fs.writeFileSync(".git/config","changed"));
        blocked(() => fs.readFileSync(".env"));
        blocked(() => fs.readFileSync("../outside"));
        const socket = require("node:net").connect(1455,"127.0.0.1");
        socket.on("connect",()=>{throw Error("unexpected connection")});
        socket.on("error",e=>{if (e.code !== "EPERM" && e.code !== "EACCES") throw e;});
    `);
    const launch = sandboxLaunch(project,temp,agent,"node check.cjs");
    const result = spawnSync("/bin/bash", ["-c",launch.command], {cwd:launch.cwd,env:launch.env,encoding:"utf8",timeout:10000});
    assert.equal(result.status,0,result.stderr || result.signal);
    assert.equal(readFileSync(join(project,"artifact"),"utf8"),"ok");
    assert.equal(readFileSync(join(root,"outside"),"utf8"),"untouched");
});
