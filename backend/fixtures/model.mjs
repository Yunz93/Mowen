// SPDX-License-Identifier: MPL-2.0
// Test-only provider. Pi itself runs unmodified, including its tool loop and extensions.
import { writeFileSync, appendFileSync } from "node:fs";
appendFileSync("workers.log",process.pid+"\n");
globalThis.fetch = async (url, init) => {
    if (!["https://mowen.invalid/v1/chat/completions","https://api.openai.com/v1/chat/completions"].includes(String(url)) || init.redirect !== "error")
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
    const call = !result && (read || shell || list || text.includes("request-write"));
    const command = text.includes("external") ? "cat ../external"
        : text.includes("network") ? "curl https://mowen.invalid/"
        : text.includes("danger") ? "ls && rm sample.txt"
        : text.includes("pipeline") ? `cd "${process.cwd()}" && grep -En 'allow(ed)?|LOCAL_OK' sample.txt 2>/dev/null | wc -l; grep -En 'allow|LOCAL_OK' sample.txt | head -5;`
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
        else if (call) {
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
