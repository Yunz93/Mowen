// SPDX-License-Identifier: MPL-2.0
// Companion to the embedded runtime. Model keys, OAuth tokens and package logs never go to stdout.
import {ModelRuntime, DefaultPackageManager, SettingsManager} from "@earendil-works/pi-coding-agent";
import {getSupportedThinkingLevels} from "@earendil-works/pi-ai";
import {createInterface} from "node:readline";
import {relative} from "node:path";
const [op, value] = process.argv.slice(2);
const send = data => process.stdout.write(JSON.stringify(data) + "\n");
const agentDir = process.env.PI_CODING_AGENT_DIR;
console.log = console.warn = console.info = () => {};
process.umask(0o077);

async function install() {
    if (!/^(npm:|git:https:\/\/)/.test(value)) throw Error();
    const settingsManager = SettingsManager.inMemory();
    const packages = new DefaultPackageManager({agentDir, cwd:agentDir, settingsManager, commandOutput:"capture"});
    await packages.install(value);
    const path = relative(agentDir, packages.getInstalledPath(value,"user"));
    if (!path || path.startsWith("..")) throw Error();
    send({path});
}

// Only the selected provider receives credentials. Never follow a redirect with a key.
const directories = new Map([
    ["openai", "https://api.openai.com/v1/models"],
    ["deepseek", "https://api.deepseek.com/models"],
    ["google", "https://generativelanguage.googleapis.com/v1beta/models"],
    ["anthropic", "https://api.anthropic.com/v1/models"]
]);

function compatibleDirectory(endpoint) {
    const url = new URL(endpoint);
    if (url.protocol !== "https:" || url.username || url.password || url.search || url.hash)
        throw Error("endpoint");
    url.pathname = url.pathname.replace(/\/chat\/completions\/?$/, "/");
    return new URL("models",url).href;
}

async function listIDs(address, key, signal) {
    const url = new URL(address);
    const google = address === directories.get("google");
    const anthropic = address === directories.get("anthropic");
    const headers = google ? {"x-goog-api-key":key} :
        anthropic ? {"x-api-key":key, "anthropic-version":"2023-06-01"} : {Authorization:"Bearer " + key};
    const ids = new Set();
    for (let page = 0; page < 20; page++) {
        const response = await fetch(url, {headers, signal, redirect:"error"});
        if (response.status === 401) throw Error("credentials");
        if (response.status === 403) throw Error("forbidden");
        if (!response.ok) throw Error("directory");
        const data = await response.json();
        const rows = google ? data.models : data.data;
        if (!Array.isArray(rows)) throw Error("directory");
        for (const row of rows) {
            if (google && !row.supportedGenerationMethods?.includes("generateContent")) continue;
            const id = google ? row.name?.replace(/^models\//,"") : row.id;
            if (typeof id === "string" && id.trim() && id.length <= 256 && !/[\x00-\x1f]/.test(id)) ids.add(id);
        }
        if (google && data.nextPageToken) url.searchParams.set("pageToken",data.nextPageToken);
        else if (anthropic && data.has_more && data.last_id) url.searchParams.set("after_id",data.last_id);
        else return ids;
    }
    throw Error("directory");
}

async function available(runtime) {
    let input = "";
    process.stdin.setEncoding("utf8");
    for await (const chunk of process.stdin) input += chunk;
    const {key,endpoint,oauth} = JSON.parse(input);
    const signal = AbortSignal.timeout(15000);
    if (!oauth && !key) throw Error("credentials");
    if (endpoint) {
        const address = endpoint === "https://generativelanguage.googleapis.com/v1beta/openai/chat/completions"
            ? directories.get("google") : compatibleDirectory(endpoint);
        const ids = await listIDs(address,key,signal);
        return [...ids].filter(id => !/(?:^|[-/])(?:embedding|embeddings|tts|whisper|moderation|dall-e|realtime|transcribe|imagen|veo|sora|image)(?:-|$)/i.test(id))
            .map(id => ({id,name:id,endpoint,levels:[],images:false}));
    }
    const provider = runtime.getProvider(value);
    if (!provider || !(oauth ? provider.auth?.oauth : provider.auth?.apiKey)) throw Error("credentials");
    if (!oauth) await runtime.setRuntimeApiKey(value,key);
    const auth = await runtime.checkAuth(value,{signal});
    if (auth?.type !== (oauth ? "oauth" : "api_key")) throw Error("credentials");
    // Use the same model definitions as the chat worker. The public Pi catalog
    // describes capabilities, not account entitlements.
    const refresh = await runtime.refresh({providers:[value], allowNetwork:false, signal});
    if (refresh.aborted || refresh.errors.has(value)) throw Error("directory");
    const models = [...await runtime.getAvailable(value,{signal})];
    const ids = !oauth && directories.has(value) ? await listIDs(directories.get(value),key,signal) : null;
    // Pi 1.11 only lists the newer Flash ID. Offer the older one only when
    // the account's own directory explicitly lists it. Never substitute IDs.
    if (value === "deepseek" && ids?.has("deepseek-v4-flash") && !models.some(m=>m.id === "deepseek-v4-flash")) {
        const flash = models.find(m=>m.id === "deepseek-flash");
        if (flash) models.push({...flash,id:"deepseek-v4-flash",name:"DeepSeek V4 Flash",input:["text"]});
    }
    return models.filter(m => m.baseUrl?.startsWith("https://") && (!ids || ids.has(m.id))).map(m=>({
        id:m.id, name:m.name ?? m.id, endpoint:m.baseUrl, levels:getSupportedThinkingLevels(m),
        images:m.input.includes("image")
    }));
}

async function models() {
    const runtime = await ModelRuntime.create({modelsPath:null,refreshOnCreate:false});
    if (op === "catalog") {
        const signed = new Set((await runtime.listCredentials()).filter(c=>c.type === "oauth").map(c=>c.providerId));
        const providers = runtime.getProviders().filter(p => (p.auth?.apiKey || p.auth?.oauth) &&
            runtime.getModels(p.id).some(m => m.baseUrl?.startsWith("https://"))).map(p=>({
            id:p.id, name:p.name ?? p.id, oauth:!!p.auth?.oauth, apiKey:!!p.auth?.apiKey, signed:signed.has(p.id)
        }));
        send({providers});
    } else if (op === "available") {
        try { send({models:await available(runtime)}); }
        catch (error) {
            const reason = error?.message;
            send({error:["credentials","forbidden"].includes(reason) ? reason : "directory"});
        }
    } else if (op === "login") {
        // Pi's ChatGPT registration requires a stable per-installation UUID. Use
        // the same settings store as Pi's CLI, never the current project's settings.
        const settings = SettingsManager.create(agentDir, agentDir, {projectTrusted:false});
        const lines = createInterface({input:process.stdin})[Symbol.asyncIterator]();
        await runtime.login(value,"oauth",{
            notify(e) {
                if (e.type === "device_code") send({url:e.verificationUri,code:e.userCode});
                if (e.type === "auth_url") send({url:e.url});
            },
            async prompt(p) {
                const codexMethods = value === "openai-codex" && p.type === "select" &&
                    p.options.some(o=>o.id === "device_code") && p.options.some(o=>o.id === "browser");
                send({prompt:p.message,choices:p.options?.map(o=>o.label),
                    methods:codexMethods ? p.options.map(o=>o.id) : undefined});
                const line = await lines.next();
                if (line.done || p.signal?.aborted) throw Error("cancelled");
                const reply = JSON.parse(line.value);
                return p.type === "select" ? p.options[reply.index].id : reply.text;
            }
        }, {getDeviceId: () => settings.getOrCreateDeviceId()});
        await settings.flush();
        send({done:true});
    } else if (op === "logout") {
        await runtime.logout(value);
        send({done:true});
    } else throw Error();
    await runtime.dispose();
}

// A 403 may contain a structured OAuth error or an HTML access check.
// Never pass through provider-controlled messages, URLs or arbitrary codes.
function forbiddenReason(body) {
    if (/^\s*<(?:!doctype html|html\b)/i.test(body)) return "token_web_403";
    try {
        const data = JSON.parse(body);
        const code = data?.error?.code ?? data?.code ?? data?.error;
        switch (code) {
            case "unsupported_country_region_territory": return "token_region_403";
            case "access_denied": return "token_denied_403";
            case "workspace_disabled":
            case "organization_deactivated": return "token_workspace_403";
        }
    } catch { /* Unrecognized response. */ }
    return "token_403";
}

// The SDK can include raw response bodies and codes in its errors. Forward
// only a fixed category and never replay a single-use authorization code.
function loginFailure(error) {
    const reason = String(error?.message ?? "");
    const code = error?.cause?.code ?? error?.code;
    if (code === "EADDRINUSE" || reason.startsWith("Port 1455 is in use")) return "callback_busy";
    if (/state mismatch|missing oauth state|paste the full callback|pasted callback URL|missing authorization code/i.test(reason)) return "callback_invalid";
    if (error?.name === "CredentialSynchronizationError") return "login_sync";
    if (["EACCES","EPERM","ENOSPC","EROFS","ELOCKED"].includes(code)) return "login_storage";
    if (value === "openai-codex" && reason.startsWith("Device flow timed out")) return "device_expired";
    if (reason.startsWith("OpenAI Codex device code login is not enabled") ||
        reason.startsWith("OpenAI Codex device code request failed with status 403")) return "device_unavailable";
    const http = reason.match(/^OpenAI (?:Codex token exchange|OAuth token request) failed \((\d{3})\):\s*/);
    if (http) {
        if (http[1] === "400" && /invalid_grant|expired_authorization_code/i.test(reason)) return "code_expired";
        if (http[1] === "403") return forbiddenReason(reason.slice(http[0].length));
        if (["400","401","407","429"].includes(http[1])) return "token_" + http[1];
        return http[1].startsWith("5") ? "token_server" : "token_exchange";
    }
    if (/token (exchange|request) response missing fields|failed to extract accountId/i.test(reason)) return "token_invalid";
    if (/CERT|TLS|SSL|SELF_SIGNED/i.test(code ?? "")) return "token_tls";
    if (["ENOTFOUND","EAI_AGAIN"].includes(code)) return "token_dns";
    if (["ETIMEDOUT","UND_ERR_CONNECT_TIMEOUT","UND_ERR_HEADERS_TIMEOUT"].includes(code) || error?.name === "TimeoutError") return "token_timeout";
    if (/fetch failed/i.test(reason)) return process.env.HTTPS_PROXY ? "token_proxy" : "token_network";
    if (/token (request|exchange) failed/i.test(reason)) return "token_exchange";
    return "login_failed";
}

try {
    await (op === "install" ? install() : models());
    process.stdout.write("",()=>process.exit(0));
} catch (error) {
    if (op === "login") send({error:loginFailure(error)});
    process.exitCode = 1;
    process.stdout.write("",()=>process.exit(1));
}
