// SPDX-License-Identifier: MPL-2.0
// Test-only provider. Pi itself runs unmodified, including its tool loop and extensions.
import { writeFileSync, appendFileSync } from "node:fs";
import https from "node:https";
import {syncBuiltinESMExports} from "node:module";
import {Readable} from "node:stream";
// Intercept the dedicated reader at the transport boundary. Never contact a public site in CI.
https.get = (url, options, respond) => {
    if (!["www.bing.com","example.com"].includes(url.hostname) || options.method !== "GET")
        throw Error("Unexpected web request");
    appendFileSync("web.log",url.hostname+"\n");
    const search = url.hostname === "www.bing.com";
    const response = Readable.from([Buffer.from(search ?
        "<rss><channel><item><title>SwiftUI</title><link>https://example.com/</link></item></channel></rss>" : "PUBLIC_FIXTURE_OK")]);
    response.headers = {"content-type":search ? "application/rss+xml" : "text/plain"};
    response.statusCode = 200;
    queueMicrotask(() => respond(response));
    return response;
};
syncBuiltinESMExports();
appendFileSync("workers.log",process.pid+"\n");
globalThis.fetch = async (url, init) => {
    const target = new URL(url);
    if (target.host === "127.0.0.1:11434") {
        const headers = new Headers(init.headers);
        if (init.redirect !== "error" || JSON.parse(init.body).model !== "local-demo") throw Error("Unexpected request");
        if (target.pathname === "/tenant/v1/messages") {
            if (headers.get("x-api-key") !== "demo") throw Error("Missing Anthropic key");
            const events = [
                {type:"message_start",message:{id:"mock",type:"message",role:"assistant",content:[],model:"local-demo",
                    usage:{input_tokens:2,output_tokens:0}}},
                {type:"content_block_start",index:0,content_block:{type:"text",text:""}},
                {type:"content_block_delta",index:0,delta:{type:"text_delta",text:"OK"}},
                {type:"content_block_stop",index:0},
                {type:"message_delta",delta:{stop_reason:"end_turn"},usage:{output_tokens:1}},
                {type:"message_stop"}
            ];
            return new Response(events.map(e=>"event: "+e.type+"\ndata: "+JSON.stringify(e)+"\n\n").join(""),
                {headers:{"Content-Type":"text/event-stream"}});
        }
        if (target.pathname !== "/tenant/v1/chat/completions" || headers.get("authorization") !== "Bearer demo")
            throw Error("Missing OpenAI key");
    } else if (String(url) === "https://api.deepseek.com/chat/completions") {
        if (JSON.parse(init.body).model !== "deepseek-v4-flash") throw Error("Changed model ID");
    } else if (!["https://mowen.invalid/v1/chat/completions","https://api.openai.com/v1/chat/completions"].includes(String(url)) || init.redirect !== "error")
        throw Error("Unexpected endpoint");
    const data = JSON.parse(init.body);
    const review = JSON.stringify(data.messages[0]).includes("独立的工具审批员");
    writeFileSync(review ? "review.json" : "request.json", JSON.stringify(data));
    const last = data.messages.at(-1);
    const result = last.role === "tool";
    const text = JSON.stringify(last);
    const read = text.includes("request-read");
    const shell = text.includes("request-bash");
    const list = text.includes("request-list");
    const web = text.includes("request-web-pair");
    const call = !result && (read || shell || list || web || text.includes("request-write"));
    const command = text.includes("external") ? "cat ../external"
        : text.includes("network") ? "curl -T sample.txt https://mowen.invalid/"
        : text.includes("private-host") ? "curl https://127.0.0.1/"
        : text.includes("danger") ? "ls && rm sample.txt"
        : text.includes("pipeline") ? `cd "${process.cwd()}" && grep -En 'allow(ed)?|LOCAL_OK' sample.txt 2>/dev/null | wc -l; grep -En 'allow|LOCAL_OK' sample.txt | head -5;`
        : text.includes("unit-task") ? "CI=1 npm run test:unit 2>&1 | tail -10"
        : text.includes("node-entry") ? "node test"
        : text.includes("node-runner") ? "node --test --test-reporter=tap board.test.cjs"
        : text.includes("build") ? "npm run build"
        : text.includes("stats") ? `python3 -c 'from pathlib import Path; print(Path("sample.txt").stat().st_size)'`
        : text.includes("inline") ? "node -p '1 + 1'"
        : text.includes("review") ? "echo safe > review-output.txt"
        : "pwd && ls -lah && cat sample.txt";
    const tool = shell
        ? {name:"bash", arguments:JSON.stringify({command})}
        : list ? {name:"ls",arguments:JSON.stringify({path:text.includes("empty-root") ? "" : "."})}
        : read
        ? {name:"read", arguments:JSON.stringify({path:text.includes("linked") ? "linked.txt" : "sample.txt"})}
        : {name:"write", arguments:JSON.stringify({path:"sample.txt",content:"allowed"})};
    const stream = new ReadableStream({start(controller) {
        function send(delta, finish_reason=null) {
            const chunk = {id:"sample", object:"chat.completion.chunk", model:data.model, choices:[{index:0,delta,finish_reason}]};
            if (finish_reason) chunk.usage = {prompt_tokens:7, completion_tokens:3, total_tokens:10};
            controller.enqueue(new TextEncoder().encode("data: " + JSON.stringify(chunk) + "\n\n"));
        }
        send({role:"assistant"});
        const tag = data.messages[0].content?.match?.(/\[team:([^\]]+)\]/)?.[1];
        if (tag) {
            const answers = {
                ask: JSON.stringify({kind:"ask",to:1,text:"界面需要什么进度？"}),
                reply: JSON.stringify({kind:"reply",to:0,parent:data.messages[0].content.match(/"parent":"([^"]+)"/)?.[1],text:"按已过比例。"}),
                plan: JSON.stringify({kind:"proposePlan",text:"分别实现和验证跨日计数。"}),
                "index.html":"<main>计时</main>",
                "app.js":"module.exports=0",
                "timer.test.mjs":"import test from 'node:test';import assert from 'node:assert/strict';import n from './app.js';test('跨午夜',()=>assert.equal(n,1))",
                repair:"module.exports=1",
                review:"已核对跨日测试。"
            };
            if (tag === "project-peer") {
                const parent = data.messages[0].content.match(/"parent":"([^"]+)"/)?.[1];
                const loop = JSON.parse(last.content).goal === "loop";
                send({content:JSON.stringify({kind:loop ? "ask" : "reply",to:"成员0",parent,text:"保留最小交付。"})});
            } else if (tag === "project-plan" && ["loop","peer"].includes(JSON.parse(last.content).goal)
                    && !JSON.parse(last.content).discussion.length) {
                send({content:JSON.stringify({kind:"ask",to:"成员1",text:"范围如何控制？"})});
            } else if (tag === "project-plan") {
                const {goal, amendment, current} = JSON.parse(last.content);
                const task = (id, owner, path, deps = []) => ({
                    id, owner, deps, title:"交付 " + id, skill:"设计", reason:"具备所需能力",
                    instruction:"只生成本任务的结果", op:path ? "write" : "content", path, check:"核对内容"
                });
                const tasks = goal.startsWith("v10-") ? [{...task("T1","成员1","memo.txt"),instruction: amendment || "保留标题和结尾"}]
                : goal.startsWith("v8-bytes") ? [
                    {...task("T1","成员1","memo.txt"),max_bytes:6},task("T2","成员0","memo.test.js",["T1"])
                ] : goal === "v8-materials" ? [task("T1","成员0",""),task("T2","成员1","")]
                : goal === "v8-balance" ? [task("T1","成员1",""),task("T2","成员1","")]
                : ["v8-inspect","v8-auto-review","quote-interface","quote-invalid"].includes(goal) ? [task("T1","成员1",""),{...task("T2","成员2","",["T1"]),independent:true}]
                : goal === "v8-checkpoint" ? [task("T1","成员1","")]
                : goal === "橘子账本 · v0.8 本地演示" ? [
                    {...task("T1","南星","budget.py",["T2"]),title:"实现月度预算",check:"明确区分未设与零预算，余款扣除支出"},
                    {...task("T2","青禾","contract.md"),title:"定义存储约定",check:"未设为 None，零为有效金额"},
                    {...task("T3","阿栈","home.py",["T1","T2"]),title:"联调主页余款",check:"主页能显示零预算超支"},
                    {...task("T4","明镜","test_home.py",["T3"]),independent:true,title:"验证零预算与清除",check:"输入零预算，支出一分，核对负一分余款"}
                ] : goal.startsWith("账本") ? [
                    {...task("T1","小禾","budget.py"),title:"实现月度预算",reason:"熟悉金额与边界处理",check:"零预算有效，未设置时返回空值"},
                    {...task("T2","阿澈","README.md"),title:"整理接入说明",reason:"负责维护接口约定",check:"说明金额单位与空值含义"},
                    {...task("T3","栗子","test_budget.py",["T1"]),title:"验证预算边界",reason:"独立验证零值与未设",independent:true,check:"零预算超支一分时余款为负一分"}
                ] : goal === "skill" ? [{...task("T1","成员1",""),use_skills:["review"]},task("T2","成员0","",["T1"])]
                : goal === "parallel" ? [task("T1","成员0",""),task("T2","成员1",""),task("T3","成员2","",["T1"])]
                : goal === "duplicate" ? [task("T1","成员0","")]
                : goal === "iOS" ? [task("T1","成员0","App.swift")]
                : goal === "Python" ? [
                    {...task("T7","成员1","calc.py"),backup:"成员0"},
                    task("T2","成员1","test_calc.py",["T7"])
                ] : goal === "Swift" ? [task("T1","成员0","App.swift")] : [task("T1","成员0","")];
                if (goal === "cycle") tasks[0].deps = ["T1"];
                if (goal === "unknown") tasks[0].owner = "陌生成员";
                if (goal === "review") tasks.push({...task("T2","成员0","",["T1"]), independent:true});
                if (goal === "v8-bytes-locked") {
                    tasks[1].max_bytes = amendment === "调整限制" ? 320 : 160;
                    tasks[1].independent = true;
                } else if (amendment && !goal.startsWith("v10-")) tasks.push(task("T9","成员0","",["T1"]));
                const summary = current?.[1]?.size_failure?.includes("上限 160 字节") ? "已识别超限测试" : "先交付并核对结果";
                send({content:JSON.stringify({kind:"proposePlan",summary, tasks,
                    test:goal.startsWith("v8-bytes") ? "memo.test.js" : goal.startsWith("橘子账本") ? "test_home.py" : goal.startsWith("账本") ? "test_budget.py" : goal === "iOS" ? "App.swift" : goal === "Python" ? "test_calc.py" : goal === "Swift" ? "App.swift" : ""})});
            } else if (tag === "project-execute") {
                const {goal,task,decisions,skills,failure,checkpoint} = JSON.parse(last.content);
                let text = "交付内容";
                if (goal === "v8-materials") text = JSON.stringify(JSON.parse(last.content).inputs);
                if (goal === "v8-reject" && failure?.includes("缺少已约定的交付物")) text = "已收到退回意见";
                if (task.path === "memo.txt") text = failure?.includes("上限 6 字节") && goal !== "v8-bytes-repeat" ? "橘子" : "橘子账本";
                if (task.path === "memo.test.js") text = "require('node:test')('检查文件',()=>require('node:assert').equal(require('node:fs').readFileSync('memo.txt','utf8'),'橘子'))";
                if (goal.startsWith("v8-bytes-locked")) {
                    if (task.id === "T1") text = "橘子";
                    else if (!failure?.includes("上限 160 字节")) text += " ".repeat(180) + "// end";
                }
                if (goal === "skill") text = task.id === "T1" && skills[0]?.instructions === "private-body" || task.id === "T2" && !skills.length ? "范围正确" : "范围错误";
                if (goal === "iOS") text = "import SwiftUI\n@main struct Demo: App { @State private var count = 0; var body: some Scene { WindowGroup { Text(String(count)) } } }";
                if (goal === "v8-auto-review") text = "独立接口";
                if ((goal === "v8-balance" && task.id === "T1") || (goal === "parallel" && task.id === "T2")) Atomics.wait(new Int32Array(new SharedArrayBuffer(4)), 0, 0, 1800);
                if (goal.startsWith("v10-")) {
                    const {previous, previousDigest, editWindow, editSource, retryReason, environment, handoff} = JSON.parse(last.content);
                    const give = value => send({content:JSON.stringify(value)});
                    if (!environment?.includes("子进程")) give({kind:"reportConflict",text:"缺少环境说明"});
                    else if (goal.startsWith("v10-history")) {
                        const {previousDecisions, inputs}=JSON.parse(last.content);
                        if (task.instruction==="保留标题和结尾" && !decisions.length) give({kind:"ask",to:"成员0",text:"预算设置为零是有效值吗？"});
                        else if (task.instruction==="保留标题和结尾") send({content:JSON.stringify({kind:"deliver",receipts:[{id:decisions[0].id,excerpt:"零预算有效"}]})+"\n零预算有效"});
                        else give({kind:"deliver",text:JSON.stringify({previous,previousDecisions,decisions,inputs})});
                    }
                    else if (goal==="v10-route" && !handoff) send({content:"invalid action"});
                    else if (goal==="v10-material") give({kind:"requestMaterial",path:"private.md"});
                    else if (!retryReason && !previous && !handoff) send({content:"invalid action"});
                    else if (editWindow && !retryReason) give({kind:"deliver",text:"意外改动全部内容"});
                    else if (editWindow && previous===editSource && previousDigest===editWindow.digest) give({kind:"patch",replacements:["新版\n"]});
                    else give({kind:"deliver",text:handoff?"接手完成":previous?"错误覆盖":"标题\n旧版\n结尾\n"});
                } else if (["v8-inspect","quote-interface","quote-invalid"].includes(goal) && task.id==="T1") {
                    if(!checkpoint) send({content:JSON.stringify({kind:"checkpoint",draft:goal.startsWith("quote-")?goal:"if limit",reason:"请核对零值约定",inspect:"成员2"})});
                    else send({content:JSON.stringify({kind:"deliver",text:decisions.length?"改为判断空值":"继续草拟"})});
                } else if (goal === "v8-checkpoint") {
                    send({content:JSON.stringify(checkpoint ? {kind:"deliver",text:checkpoint.draft+" · 已接续"} : {kind:"checkpoint",draft:"持久化草稿",reason:"联调遇到阻塞",handoff:true})});
                } else if (goal.startsWith("橘子账本")) {
                    if (task.id === "T1") Atomics.wait(new Int32Array(new SharedArrayBuffer(4)), 0, 0, 2200);
                    if (task.id === "T1" && !decisions.length && !failure) {
                        send({content:JSON.stringify({kind:"consult",source:"T2",excerpt:"0 元为有效预算",to:"青禾",text:"存储约定保留 0 元。主页能用 if limit 识别预算是否设置吗？"})});
                    } else {
                        text = ({
                            T1:"def remaining(limit, spent): return None if limit is None else limit - spent",
                            T2:"0 元为有效预算。未设置用 None 表示。",
                            T3:"from budget import remaining\ndef display(limit, spent): return remaining(limit, spent) if "+(failure?"limit is not None":"limit")+" else None",
                            T4:"import unittest, home\nclass BudgetTests(unittest.TestCase):\n    def test_zero(self): self.assertEqual(home.display(0, 1), -1)\n    def test_empty(self): self.assertIsNone(home.display(None, 1))"
                        })[task.id];
                        if(task.id==="T1" && decisions.length)send({content:JSON.stringify({kind:"deliver",receipts:[{id:decisions[0].id,excerpt:"limit is None"}]})+"\n"+text});
                        else if(task.id === "T4" && decisions.length && !decisions[0].evidence && !decisions[0].question)send({content:JSON.stringify({kind:"deliver",receipts:[{id:decisions[0].id,excerpt:"home.display(0, 1)",test:"test_zero"}]})+"\n"+text});
                        else send({content:JSON.stringify({kind:"deliver",text})});
                    }
                } else if (goal === "duplicate") {
                    send({content:JSON.stringify({kind:"ask",to:"成员1",text:"金额是什么单位？"})});
                } else if (task.path === "budget.py" && !decisions.length && !failure) {
                    send({content:JSON.stringify({kind:"ask",to:"阿澈",text:"零预算能否直接当成未设置？这会影响超支统计。"})});
                } else {
                    if (task.path === "budget.py") text = failure ? "def left(limit, spent): return None if limit is None else limit - spent" : "def left(limit, spent): return None if not limit else limit - spent";
                    if (task.path === "README.md") text = "金额单位为分。零为有效预算，None 表示未设置。";
                    if (task.path === "test_budget.py") text = "import unittest, budget\nclass BudgetTests(unittest.TestCase):\n    def test_zero(self): self.assertEqual(budget.left(0, 1), -1)\n    def test_empty(self): self.assertIsNone(budget.left(None, 1))";
                    send({content:JSON.stringify({kind:"deliver",text})});
                }
            } else if (tag === "project-inspect") {
                Atomics.wait(new Int32Array(new SharedArrayBuffer(4)),0,0,900);
                send({content:JSON.stringify(JSON.parse(last.content).draft === "独立接口" ? {kind:"clear"} : {kind:"ask",excerpt:({"quote-interface":"只生成本任务的结果","quote-invalid":"未引用的文本"})[JSON.parse(last.content).draft]??"if limit",text:"零也要保留，是否应只判断空值？"})});
            } else if (tag === "project-route") {
                send({content:JSON.stringify({kind:"reassign",to:["v8-balance","v8-checkpoint","v10-route"].includes(JSON.parse(last.content).goal)?"成员2":JSON.parse(last.content).goal.startsWith("橘子账本")?"小羽":"川川",reason:"已比较技能、依赖和当前负载，接替人有空位，保留独立验证职责。"})});
            } else if (tag === "project-reply") {
                send({content:JSON.stringify({kind:"reply",parent:JSON.parse(last.content).parent,text:"零预算有效，只有 None 表示未设置。零预算支出一分，应返回负一分。"})});
            } else if (tag === "project-diagnose") {
                send({content:JSON.stringify({task:JSON.parse(last.content).goal.startsWith("橘子账本")?"T3":"T1",reason:"零预算被误判为空，改成显式判断 None，保留两条原始断言。"})});
            } else if (tag === "project-work") {
                const {task} = JSON.parse(last.content);
                send({content:({
                    "App.swift":"let title = 123",
                    "calc.py":"def add(a, b): return a + b",
                    "test_calc.py":"import unittest, calc\nclass Sample(unittest.TestCase):\n    def test_add(self): self.assertEqual(calc.add(1,2),3)"
                })[task.path] || "交付材料"});
            } else if (tag === "project-review") {
                const {goal,collaboration,outputs,checks}=JSON.parse(last.content);
                if (goal === "橘子账本 · v0.8 本地演示") {
                    const q=collaboration?.[0], file=outputs.find(x=>x.path==="test_home.py");
                    const valid=collaboration?.length===1 && q.from==="南星" && q.to==="青禾" && q.answered &&
                        q.verified && q.appliedTasks.includes("T4") && !("question" in q) && !("answer" in q) &&
                        !file.truncated && file.bytes===Buffer.byteLength(file.result) &&
                        checks.filter(x=>x.id==="test").length===1 && checks.every(x=>x.state!=="failed");
                    send({content:JSON.stringify({verdict:"review",summary:valid?"本候选协作与验证证据齐全":"证据不完整"})});
                } else if (goal==="v8-reject") send({content:JSON.stringify({verdict:"changes",summary:"缺少已约定的交付物"})});
                else if (goal==="v8-invalid") send({content:"无法判断"});
                else send({content:JSON.stringify({verdict:"review",summary:"请人工核查。"})});
            }
            else send({content:answers[tag]});
        } else if (review) send({content:text.includes("uncertain") ? "ALLOW?" : "ALLOW"});
        else if (call && web) {
            send({tool_calls:[
                {index:0,id:"web1",type:"function",function:{name:"mowen_web",arguments:JSON.stringify({target:"SwiftUI"})}},
                {index:1,id:"web2",type:"function",function:{name:"bash",arguments:JSON.stringify({command:"curl -sL https://example.com/"})}}
            ]});
        } else if (call) {
            if (text.includes("timeline-fixture")) send({content:"开始检查。"});
            send({tool_calls:[{index:0,id:"w1",type:"function",
                function:tool}]});
        } else {
            send({content:result ? "已处理" : "OK"});
        }
        send({},call && !review ? "tool_calls" : "stop");
        controller.enqueue(new TextEncoder().encode("data: [DONE]\n\n"));
        controller.close();
    }});
    return new Response(stream,{headers:{"Content-Type":"text/event-stream"}});
};
