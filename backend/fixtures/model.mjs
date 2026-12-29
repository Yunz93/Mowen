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
        if (review) send({content:text.includes("uncertain") ? "ALLOW?" : "ALLOW"});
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
