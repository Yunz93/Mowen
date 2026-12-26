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

async function models() {
    const runtime = await ModelRuntime.create({modelsPath:null,refreshOnCreate:false});
    if (op === "catalog") {
        const signed = new Set((await runtime.listCredentials()).filter(c=>c.type === "oauth").map(c=>c.providerId));
        const providers = runtime.getProviders().map(p=>({
            id:p.id, name:p.name ?? p.id, oauth:!!p.auth?.oauth, apiKey:!!p.auth?.apiKey,
            signed:signed.has(p.id),
            models:runtime.getModels(p.id).filter(m=>m.baseUrl?.startsWith("https://")).map(m=>({
                id:m.id,name:m.name ?? m.id,endpoint:m.baseUrl,levels:getSupportedThinkingLevels(m),
                images:m.input.includes("image")
            }))
        })).filter(p=>p.models.length && (p.apiKey || p.oauth));
        send({providers});
    } else if (op === "login") {
        const lines = createInterface({input:process.stdin})[Symbol.asyncIterator]();
        await runtime.login(value,"oauth",{
            notify(e) {
                if (e.type === "device_code") send({url:e.verificationUri,code:e.userCode});
                if (e.type === "auth_url") send({url:e.url});
            },
            async prompt(p) {
                send({prompt:p.message,choices:p.options?.map(o=>o.label)});
                const line = await lines.next();
                if (line.done || p.signal?.aborted) throw Error("cancelled");
                const reply = JSON.parse(line.value);
                return p.type === "select" ? p.options[reply.index].id : reply.text;
            }
        });
        send({done:true});
    } else if (op === "logout") {
        await runtime.logout(value);
        send({done:true});
    } else throw Error();
    await runtime.dispose();
}

try {
    await (op === "install" ? install() : models());
    process.stdout.write("",()=>process.exit(0));
} catch {
    process.exitCode = 1;
    process.stdout.write("",()=>process.exit(1));
}
