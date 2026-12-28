// SPDX-License-Identifier: MPL-2.0
import {createRequire} from "node:module";

// WorkerScope retires this worker if the routes change. Never expose proxy
// environment variables to shells, extensions or MCP children.
const openAIProxies = new Map();
export function openAIFetch(runtime, routes, direct) {
    if (!routes || !Object.keys(routes).length) return direct;
    // Node's built-in fetch and Pi's pinned Undici use different dispatcher
    // protocols. Always load fetch and ProxyAgent from the same signed runtime.
    const {fetch, ProxyAgent} = createRequire(runtime + "/package.json")(runtime + "/node_modules/undici");
    return (resource, init) => {
        const target = new URL(resource.url ?? resource);
        if (!["https://auth.openai.com", "https://chatgpt.com", "https://api.openai.com"].includes(target.origin)) {
            return direct(resource, init);
        }
        const route = routes[target.hostname];
        if (!route) return direct(resource, init);
        if (!openAIProxies.has(route)) openAIProxies.set(route, new ProxyAgent(route));
        return fetch(resource, {...init, dispatcher:openAIProxies.get(route), redirect:"error"});
    };
}
