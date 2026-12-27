// SPDX-License-Identifier: MPL-2.0
// Local-only MCP fixture. Never opens a network connection.
import {createInterface} from "node:readline";
for await (const line of createInterface({input:process.stdin})) {
    const {id, method, params} = JSON.parse(line);
    if (id == null) continue;
    const result = method === "initialize" ? {
        protocolVersion:params.protocolVersion,
        capabilities:{tools:{}},serverInfo:{name:"demo",version:"1.0.0"}
    } : method === "tools/list" ? {tools:[
        {name:"echo",description:"Echo test",inputSchema:{type:"object",properties:{}}}
    ]} : {};
    console.log(JSON.stringify({jsonrpc:"2.0",id,result}));
}
