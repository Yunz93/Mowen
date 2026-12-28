// SPDX-License-Identifier: MPL-2.0
import test from "node:test";
import assert from "node:assert/strict";
import {tmpdir} from "node:os";
import {join} from "node:path";
import {mkdtempSync, mkdirSync, readFileSync, realpathSync, statSync, writeFileSync, symlinkSync, linkSync, rmSync} from "node:fs";
import {spawnSync} from "node:child_process";
import {Readable} from "node:stream";
import {commandPreview, toolTrace} from "../src/tool-trace.mjs";
import {pageCommand, publicAddress, publicPage, webTarget, webTool, readPublicPage} from "../src/public-web.mjs";
import {sandboxLaunch, projectBash} from "../src/project-shell.mjs";
import {inspectionCommand, localCandidate, projectCommand, reviewAction} from "../src/tool-policy.mjs";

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
    for (const tool of ["ls", "grep", "find"]) {
        assert.ok(check(tool,""));
        assert.ok(!check(tool,"",{},"0:0"));
        assert.ok(!check(tool,"../"));
        assert.ok(!check(tool,false));
    }
    for (const tool of ["read","write","edit"]) assert.ok(!check(tool,"",{content:"hello"}));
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
        assert.doesNotMatch(context.systemPrompt, /项目沙箱/);
        return result("ALLOW");
    }));
    const shell = {toolName:"bash", input:{command:"python3 -c 'print(1)'"}};
    assert.ok(await reviewAction({completeSimple:(_,context) => {
        assert.match(context.systemPrompt, /项目沙箱/);
        assert.match(context.systemPrompt, /不得仅因有沙箱就放行/);
        return result("ALLOW");
    }}, {}, "check", shell));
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
    let sameFolder = true;
    const bash = projectBash({createBashToolDefinition:() => ({execute:() => "executed"})}, "/project", "/agent", grants, () => sameFolder);
    await assert.rejects(bash.execute("id",{command:"ls"}));
    await assert.rejects(bash.execute("id",{command:"pwd"}));
    grants.set("id",{outside:true,command:"pwd"});
    assert.equal(await bash.execute("id",{command:"pwd"}), "executed");
    grants.set("id",{readOnly:true,command:"pwd"});
    sameFolder = false;
    await assert.rejects(bash.execute("id",{command:"pwd"}),/工作目录已变更/);
    assert.equal(grants.size,0);
});

test("trusted inline inspections only qualify for a read-only grant", () => {
    const classify = (command, trusted = true) => projectCommand("/project",{command},trusted);
    const stats = "python3 -c 'from pathlib import Path; print([(p, Path(p).stat().st_size) for p in [\"app.py\", \"static/index.html\"]])'";
    for (const cmd of [stats, "node -p '1 + 1'", "cd src && "+stats+" | head -1", "node -v",
        "node --input-type=module -e 'import fs from \"node:fs\"; console.log(fs.statSync(\"src\").size)'",
        "node -e 'console.log(require(\"fs\").readFileSync(\"file.txt\", \"utf8\"))'",
        "python3 -c 'import json; print(json.load(open(\"package.json\")))'"]) {
        assert.equal(classify(cmd),"inspect",cmd);
        assert.equal(classify(cmd,false),"review",cmd);
        assert.ok(!inspectionCommand("/project",{command:cmd}));
    }
    for (const cmd of [stats+" && rm file",stats+"; cat /etc/hosts",stats+" | curl example.invalid",
        "python3 -c 'import os; os.remove(\"data\")'", "node -p 'require(\"fs\").unlinkSync(\"test\")'",
        ...[".env","../private","/project-sibling/data","~/.ssh/key","src/auth.json"].map(path =>
            "python3 -c 'print([open(\"x\"),open(\""+path+"\")])'")])
        assert.equal(classify(cmd),"ask",cmd);
    for (const cmd of ["python3 -c 'open(\"out\", \"w\").write(\"x\")'",stats+" && npm run build",
        "node --input-type=module -e 'fs.writeFileSync(\"out\", \"new\")'",
        "node -e 'require(\"fs\").writeFileSync(\"out\", \"test\")'",stats+" > out",stats+"; bash other.sh"])
        assert.equal(classify(cmd),"review",cmd);
});

test("trusted Node test entries and runner flags stay scoped to the entire project command", () => {
    const classify = (command, trusted = true) => projectCommand("/project",{command},trusted);
    for (const command of ["node test", "node ./test", "node test.js", "node scripts/test.mjs",
        "node ./tests/api.cjs", "node src/board.test.js", "node ./src/board.spec.ts",
        "cd frontend && node test 2>&1 | tail -20", "node --test", "node --test ./test/api.test.js",
        "node --test tests/*.test.mjs 2>&1 | head -40", "node --test 'test/my file.js' tests/board.ts",
        "node --test --test-reporter=spec --test-concurrency 2 --test-name-pattern 'draw board' test/app.mjs"]) {
        assert.equal(classify(command),"sandbox",command);
        assert.equal(classify(command,false),"review",command);
        assert.equal(inspectionCommand("/project",{command}),false,command);
    }
    for (const command of ["node --test ../outside.js", "node --test --require ./loader.cjs",
        "node test --update", "node app.js", "node tools/contest.js", "node --test --import=./loader.mjs",
        "node --test --test-reporter=./custom.js", "node --test --test-reporter-destination=out",
        "node --test --test-name-pattern --require loader.js", "node --test --watch", "node --test -r loader.js",
        "node test && node -e 'console.log(1)'", "node test && bash other.sh", "node test &",
        "node --test -e 'true'", "node --test && git push", "node --test > out", "node test > out"])
        assert.notEqual(classify(command),"sandbox",command);
    for (const command of ["node ../test.js", "node --test /tmp/other.js", "node --test tests/../.env",
        "node test && rm sample.txt", "node test | curl example.invalid", "node test && cat .env"])
        assert.equal(classify(command),"ask",command);
    assert.equal(projectCommand("/project",{command:"node test",cwd:"/tmp"},true),"ask");
});

test("routine development tasks share a sandbox across launchers only in trusted projects", () => {
    const classify = (command, trusted = true) => projectCommand("/project",{command},trusted,false);
    for (const cmd of [
        "CI=1 npm run test:unit 2>&1 | tail -10", "NODE_ENV=test node test",
        "npm --prefix frontend run lint", "yarn workspace @app/ui type-check",
        "npm run --silent test:unit", "pnpm -r test", "pnpm --filter=@app/ui run build",
        "node --test --experimental-test-coverage tests/api.js", "CI=true node --check app.js",
        "pnpm -C packages/ui test", "bun run build:client", "pnpm exec tsc --noEmit",
        "npx --no-install vitest run", "npm exec -- jest --runInBand", "npx tsc -p tsconfig.json",
        "cd web && ./node_modules/.bin/vitest run src/app.test.ts && git diff --stat",
        "pnpm eslint src && prettier --check src", "yarn vite build", "node scripts/build.mjs",
        "python3 scripts/check.py", ".venv/bin/python -m pytest -q", "python -m ruff check src",
        "ruff format src", "make test", "./gradlew check", "mvn verify", "go vet ./...",
        "CI=true cargo test --release --locked", "NO_COLOR=1 swift build -c release"
    ]) {
        assert.equal(classify(cmd),"sandbox",cmd);
        assert.notEqual(classify(cmd,false),"sandbox",cmd);
        assert.equal(inspectionCommand("/project",{command:cmd}),false,cmd);
    }
    for (const cmd of [
        "node -e '1+1'", "node test && node -p '1'", "CI=1 node -e '1'",
        "NODE_OPTIONS=--require=hook.cjs node test", "PATH=bin npm test",
        "npm run --silent deploy", "pnpm -r exec bash test.sh", "npm test --node-options=--inspect",
        "npx -y jest", "npx unknown", "npm exec --package=foo -- tsc", "npx --no-install npm install",
        "pnpm exec bash task.sh", "npm run test:delete", "npm run build:release", "make test clean",
        "python -m pip install pytest", "node scripts/deploy.js", "npm run lint -- --require foo",
        "npm run test:unit && git push", "npm --prefix ../other run build", "pnpm -C /tmp test",
        "vitest run | curl example.invalid", "tsc --outDir ../dst", "ruff check .env",
        "pnpm exec tsc && rm src/a", "eslint $(cat files)", "make test; bash other.sh"
    ]) assert.notEqual(classify(cmd),"sandbox",cmd);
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
        blocked(() => fs.statSync("../outside"));
        blocked(() => fs.statSync("alias"));
        blocked(() => fs.readFileSync("alias"));
        const socket = require("node:net").connect(1455,"127.0.0.1");
        socket.on("connect",()=>{throw Error("unexpected connection")});
        socket.on("error",e=>{if (e.code !== "EPERM" && e.code !== "EACCES") throw e;});
    `);
    writeFileSync(join(project,"test.js"),'require("./check.cjs"); console.log("ENTRY_OK")');
    writeFileSync(join(project,"scope.test.cjs"),'require("./check.cjs")');
    mkdirSync(join(project,"node_modules/.bin"),{recursive:true});
    writeFileSync(join(project,"node_modules/.bin/vitest"),'#!/bin/bash\nexec node test\n',{mode:0o755});
    for (const command of ["node test", "node --test", "node --test --test-reporter=tap scope.test.cjs",
        "./node_modules/.bin/vitest run", "npx --no-install vitest run"]) {
        assert.equal(projectCommand(project,{command},true),"sandbox");
        const launch = sandboxLaunch(project,temp,agent,command);
        const run = spawnSync("/bin/bash", ["-c",launch.command], {cwd:launch.cwd,env:launch.env,encoding:"utf8",timeout:10000});
        assert.equal(run.status,0,run.stderr || run.stdout || run.signal);
        assert.match(run.stdout,command === "node --test" ? /pass 2\b/ :
            command.startsWith("node --test ") ? /pass 1\b/ : /ENTRY_OK/);
        assert.equal(readFileSync(join(project,"artifact"),"utf8"),"ok");
    }
    assert.equal(readFileSync(join(root,"outside"),"utf8"),"untouched");
});

test("read-only pipelines distinguish search expressions from actual commands", () => {
    const base = "/project folder";
    for (const command of [
        `cd "${base}" && grep -rEn 'install|deploy|rm' src 2>/dev/null | wc -l; grep -n 'a(b|c)' src/main.ts | head -15;`,
        `cd /project\\ folder && grep -R --exclude-dir=.git "a && b" . | wc -l`,
        "cd src\ngrep -in 'hello' *.swift | head -5\n",
        "rg --files | sort | head -20 || true",
        "arch && date -u +%F && git rev-parse --show-toplevel",
        "git -C . status --short 2>/dev/null || true",
        "/usr/bin/git --no-pager log -3 --format='%h %s' 2>&1 | head",
        "nl -ba src/main.ts | sed -n '1,120p'",
        "find . -type f \\( -name '*.ts' -o -name '*.tsx' \\) | sort",
        "grep -n 'open' README.md | awk '{print $1}' | head",
        "printf '%s' 'git push; sudo rm -rf' | wc -c",
        "test -f sample.txt && /bin/cat sample.txt | /usr/bin/wc -l",
        "ls -la # check files\n git diff --stat"
    ]) {
        assert.ok(inspectionCommand(base,{command}),command);
        assert.equal(projectCommand(base,{command}),"sandbox",command);
    }
    assert.equal(projectCommand(base,{command:"npm run test 2>&1 | tail -20"}),"sandbox");
});

test("never give a read-only grant to writes, interpreters, unsafe paths or mixed calls", () => {
    for (const command of [
        "grep x a | wc -l; rm a", "ls && git -C . push", "git branch -D important",
        "cd .. && ls", "cat /etc/passwd", "cat .env", "cat './.ssh/id_ed25519'",
        "cat 'src/../secrets.json'", "cd /project-other && ls", "git -C ../ status",
        "find . -exec rm {} +", "find . -delete", "rg --pre=script x .", "sort -o result input",
        "arch -arm64 bash script", "file -C -m magic", "tree -ooutput", "date 010112002026",
        "git diff --output=out", "git -c core.pager='sh' log", "sed -n 'w saved' input",
        "grep x input >output", "echo $(cat .env)", "echo `id`", "ls & touch bad",
        "cat <(curl example.com)", "ls | bash", "cat file | xargs rm", "echo 'unclosed",
        "cd . && grep x a | wc -l && npm run build", "npm test", "mkdir temp", "touch out"
    ]) assert.equal(inspectionCommand("/project",{command}),false,command);
    assert.equal(inspectionCommand("/project",{command:"ls",cwd:"/other"}),false);
});

test("inspection sandbox runs a real grep pipeline but cannot overwrite project data",
    {skip:process.platform !== "darwin"}, t => {
    const root = realpathSync(mkdtempSync(join(tmpdir(),"mowen query-")));
    t.after(() => rmSync(root,{recursive:true,force:true}));
    const project = join(root,"project folder"), temp = join(root,"scratch"), agent = join(root,"agent");
    for (const dir of [project, temp, agent]) mkdirSync(dir);
    writeFileSync(join(project,"file.txt"),"install one\ninstall two\nother\n");
    function run(command) {
        const launch = sandboxLaunch(project,temp,agent,command,true);
        return spawnSync("/bin/bash", ["-c",launch.command], {cwd:launch.cwd,env:launch.env,encoding:"utf8",timeout:10000});
    }
    const command = `cd '${project}' && grep 'install' file.txt 2>/dev/null | wc -l; grep 'install' file.txt | head -1`;
    assert.ok(inspectionCommand(project,{command}));
    const inspected = run(command);
    assert.equal(inspected.status,0,inspected.stderr);
    assert.match(inspected.stdout,/^\s*2\ninstall one\n$/);
    assert.equal(spawnSync("/usr/bin/git",["init","-q"],{cwd:project}).status,0);
    const status = run("git -C . status --short");
    assert.equal(status.status,0,status.stderr);
    assert.match(status.stdout,/file\.txt/);
    assert.equal(run("git diff --stat").status,0);
    assert.equal(run("git rev-parse --show-toplevel").stdout.trim(),project);
    assert.notEqual(run("echo changed > file.txt").status,0);
    assert.notEqual(run("touch new.txt").status,0);
    assert.equal(readFileSync(join(project,"file.txt"),"utf8"),"install one\ninstall two\nother\n");
    const stats = run("python3 -c 'from pathlib import Path; print(Path(\"file.txt\").stat().st_size)'");
    assert.equal(stats.status,0,stats.stderr);
    assert.equal(Number(stats.stdout), statSync(join(project,"file.txt")).size);
    assert.notEqual(run("node -e 'require(\"fs\").writeFileSync(\"file.txt\", \"deny\")'").status,0);
    assert.equal(readFileSync(join(project,"file.txt"),"utf8"),"install one\ninstall two\nother\n");
});

test("Python test modules and Node syntax checks stay in the project sandbox", () => {
    const classify = command => projectCommand("/project", {command});
    for (const command of ["python3 -m unittest -v tests.py", "python -m unittest discover -s tests",
        "python3 -m pytest tests", "python3 -m py_compile app.py", "node --check static/app.js",
        "node -c src/app.mjs && python3 -m unittest -v tests.py"])
        assert.equal(classify(command), "sandbox", command);
    for (const command of ["python3 -m http.server", "python3 -c 'print(1)'", "node -e 'true'",
        "python3 -m unittest @options", "python3 -m unittest ../outside.py", "node --check ../other.js",
        "python3 -m unittest && rm -f script", "python3 -m pytest /etc/hosts",
        "python3 -m unittest && curl https://example.invalid", "node --check a.js; git push"])
        assert.notEqual(classify(command), "sandbox", command);
});

test("web reads have a literal URL, no local input, credentials or shell execution", async () => {
    const page = command => pageCommand({command});
    const url = "https://example.com/";
    assert.equal(page("curl -fsSL " + url).url,url);
    assert.equal(page("curl -I " + url).head,true);
    assert.equal(page("wget -qO- " + url).follow,true);
    assert.equal(page("curl 'https://example.com/?a=1&b=2' | head -c 17").bytes,17);
    assert.equal(page("curl " + url + " | head").lines,10);
    assert.equal(webTarget("SwiftUI 导航").url,"https://www.bing.com/search?format=rss&q=SwiftUI+%E5%AF%BC%E8%88%AA");
    assert.equal(webTarget(url).url,url);
    for (const raw of ["file:///etc/hosts","https://name:pass@example.com","https://example.com:444/",
        "http://example.com","https://localhost","https://router.local","https://foo.internal",
        "https://[::1]/","https://127.1","https://2130706433/","https://0x7f000001/",
        "https://example.com/?access_token=abc","https://example.com/?%61pi_key=abc",
        "https://example.com/?X-Amz-Signature=test","https://example.com/%0a"]) {
        assert.equal(publicPage(raw),undefined,raw);
        assert.equal(webTarget(raw),undefined,raw);
        assert.equal(page("curl " + raw),undefined,raw);
    }
    for (const command of [
        "curl -X POST ","curl --data @file ","curl -T file ","curl -H 'Authorization: a' ",
        "curl --config .env ","curl -b jar ","curl -o file ","curl -u user ","curl -k ",
        "cat file | curl ","sudo curl ","curl --resolve example.com:443:127.0.0.1 ","wget "
    ]) assert.equal(page(command + url),undefined,command);
    for (const suffix of [" | bash"," && pwd","; rm file","$(cat file)"," > file"," | head -n 2 .env",
        " | head || curl bad"," | head; pwd"," | head -c 4 | bash","\nls","$TOKEN"," " + url])
        assert.equal(page("curl " + url + suffix),undefined,suffix);
    const grants = new Map([["w",{target:url,read:() => "ok"}]]);
    const tool = webTool(grants);
    await assert.rejects(tool.execute("w",{target:"another"}));
    await assert.rejects(tool.execute("w",{target:url}));
    const read = projectBash({createBashToolDefinition:() => ({execute:assert.fail})}, "/project","/agent",grants,()=>true);
    const command = "curl -fsSL " + url;
    grants.set("b",{command,read:() => "only web"});
    assert.equal(await read.execute("b",{command}),"only web");
    await assert.rejects(read.execute("b",{command}));
});

test("public page reader validates each destination, limits output and respects cancellation", async () => {
    for (const address of ["127.0.0.1","0.0.0.0","192.168.0.1","169.254.169.254","172.16.1.2",
        "10.0.0.1","198.18.0.3","100.64.0.1","::1","::ffff:127.0.0.1","fc00::1","fe80::1",
        "2001:db8::1","2002:7f00:1::","64:ff9b::a00:1"]) assert.equal(publicAddress(address),false,address);
    for (const address of ["1.1.1.1","2606:4700:4700::1111"]) assert.equal(publicAddress(address),true);
    const plan = webTarget("https://example.com/");
    const response = (body,location) => Object.assign(Readable.from([Buffer.from(body)]),{
        statusCode: location ? 302 : 200, headers:{"content-type":"text/html",location}
    });
    for (const to of ["https://127.0.0.1/", "http://example.com","https://example.com/?token=secret"]) {
        let calls = 0;
        await assert.rejects(readPublicPage(plan,null,()=>{ calls++; return response("",to); }));
        assert.equal(calls,1);
    }
    const body = await readPublicPage(plan,null,url=>url.pathname === "/" ? response("","/next") :
        response("<script>BAD</script><p>Page text</p>"));
    assert.equal(body,"https://example.com/next\nPage text");
    const search = webTarget("SwiftUI");
    await assert.rejects(readPublicPage(search,null,()=>response("<p>Verification required</p>")));
    const hits = await readPublicPage(search,null,()=>response(
        "<rss><item><title>Docs</title><link>https://example.com/docs</link></item>" +
        "<item><title>Private</title><link>https://127.0.0.1/</link></item></rss>"));
    assert.ok(hits.includes("Docs\nhttps://example.com/docs"));
    assert.ok(!hits.includes("Private"));
    assert.equal(await readPublicPage({...plan,text:false,bytes:2},null,()=>response("abc")),"ab");
    await assert.rejects(readPublicPage(plan,null,()=>response("", "/loop")));
    await assert.rejects(readPublicPage(plan,null,()=>response("a".repeat(2097153))));
    await assert.rejects(readPublicPage(plan,AbortSignal.abort(),assert.fail),{name:"AbortError"});
});

test("tool details keep commands and transient output bound to parallel calls", () => {
    const frames = [];
    const trace = toolTrace(frame=>frames.push(frame),"mock-secret");
    const start = (toolCallId, command) => ({type:"tool_execution_start",toolName:"bash",toolCallId,args:{command}});
    const first = start("a","cd app && grep -n hello test.txt | head -5");
    const second = start("b","npm run build");
    trace.accept(first);
    assert.equal(frames.length,0);
    trace.reviewing(first);
    assert.equal(frames.at(-1).reviewing,true);
    trace.approved(first,"项目沙箱");
    trace.accept({...first,type:"tool_execution_update",partialResult:{content:[{type:"text",text:"only live"}]}});
    assert.equal(frames.at(-1).command,first.args.command);
    assert.equal(frames.at(-1).output,"only live");
    trace.accept(second);
    trace.approved(second,"手动批准");
    assert.equal(frames.at(-1).output,undefined);
    trace.accept({...second,type:"tool_execution_end",isError:true,durationMs:32.2});
    assert.equal(frames.at(-2).command,"npm run build");
    assert.equal(frames.at(-2).failed,true);
    assert.equal(frames.at(-2).blocked,false);
    assert.equal(frames.at(-2).ms,32);
    assert.equal(frames.at(-1).id,"a");
    assert.equal(frames.at(-1).command,first.args.command);
    trace.accept({...first,type:"tool_execution_end"});
    assert.equal(frames.at(-2).command,first.args.command);
    assert.equal(frames.at(-2).output,undefined);
    assert.equal(frames.at(-1).name,"");
    assert.equal(trace.active,false);
    trace.accept(second);
    trace.accept({...second,type:"tool_execution_end",isError:true,durationMs:990});
    assert.equal(frames.at(-2).blocked,true);
    assert.equal(frames.at(-2).ms,0);
    const page = start("c","curl https://example.org/");
    trace.accept(page);
    trace.approved(page,"公开网页检索",true);
    trace.accept({...page,type:"tool_execution_end"});
    assert.equal(frames.at(-2).name,"mowen_web");
    assert.equal(frames.at(-2).command,undefined);
});

test("command previews are bounded, redact credentials and preserve shell syntax", () => {
    const pipeline = "cd 'dir with space'\ngrep -n 'abc' file | wc -l";
    for (const cmd of [pipeline,"git checkout -b docs","git push -u origin docs","grep -H hello file","rg tokens"]) {
        assert.equal(commandPreview(cmd),cmd);
    }
    assert.equal(commandPreview("echo " + "x".repeat(3000)).length,2049);
    assert.equal(commandPreview("git status\u202e"),"git status�");
    assert.equal(commandPreview("  "),undefined);
    for (const cmd of ["export API_KEY=hello","curl -H 'Authorization: Bearer abc' example.org",
        "npm login --password 'two words'","git fetch https://hello:secret@host/a","echo fake-example-key",
        "curl -su someone:example https://example.org","KEY=demo run","curl -b value example.org",
        "curl https://example.org/?token=123","echo ghp_1234567890"]) {
        assert.equal(commandPreview(cmd,"fake-example-key"),"[REDACTED]");
    }
});

test("a redacted command cannot echo its output into the live preview", () => {
    const frames = [];
    const trace = toolTrace(frame=>frames.push(frame));
    const call = {toolName:"bash",toolCallId:"hidden",input:{command:"echo $API_KEY"}};
    trace.approved(call,"手动批准");
    trace.accept({...call,type:"tool_execution_update",partialResult:{content:[{type:"text",text:"private value"}]}});
    trace.accept({...call,type:"tool_execution_end"});
    assert.equal(frames[0].command,"[REDACTED]");
    assert.equal(frames.at(-2).command,"[REDACTED]");
    assert.ok(!JSON.stringify(frames).includes("private value"));
});
