// SPDX-License-Identifier: MPL-2.0
// Public API equivalents, checked 2026-12-28. Each array is per million
// [uncached input, output, cache read, short write, long write].
// Match exact IDs only. Missing data must never fall back to Pi's USD total.
const openAIRates = new Map([
    // https://developers.openai.com/api/docs/pricing/
    ["chat-latest", [5,30,.5]], ["gpt-6-cyber", [20,100,2,25,50]],
    ["gpt-5.6-cyber", [12.5,75,1.25,15.625,31.25]],
    ["gpt-6.3-astra", [8,40,.4,10,20]], ["gpt-6.2-astra", [8,40,.4,10,20]],
    ["gpt-6.2-sol", [2,10,.1,2.5,5]], ["gpt-6.1-sol", [2,10,.1,2.5,5]],
    ["gpt-6.1-terra", [1,5,.05,1.25,2.5]], ["gpt-6-luna", [.1,.5,.01,.125,.25]],
    ["gpt-6-astra", [10,50,1,12.5,25]], ["gpt-6-sol", [2,10,.2,2.5,5]],
    ["gpt-5.6-sol", [5,30,.5,6.25,12.5]], ["gpt-5.6-terra", [2,12,.2,2.5,5]],
    ["gpt-5.6-luna", [.2,1.2,.02,.25,.5]], ["gpt-5.5", [5,30,.5]],
    ["gpt-5.5-pro", [30,180]], ["gpt-5.4", [2.5,15,.25]], ["gpt-5.4-pro", [30,180]],
    ["gpt-5.4-mini", [.75,4.5,.075]], ["gpt-5.4-nano", [.2,1.25,.02]],
    // https://developers.openai.com/api/docs/models/gpt-5.3-codex
    ["gpt-5.3-codex", [1.75,14,.175]],
    ["gpt-5.2", [1.75,14,.175]], ["gpt-5.2-pro", [21,168]], ["gpt-5.1", [1.25,10,.125]],
    ["gpt-4.1", [2,8,.5]], ["gpt-4.1-mini", [.4,1.6,.1]], ["gpt-4o-mini", [.15,.6,.075]],
    ["gpt-4o", [2.5,10,1.25]], ["gpt-4o-2024-08-06", [2.5,10,1.25]], ["gpt-4o-2024-11-20", [2.5,10,1.25]]
]);

// https://www.gov.cn/zhengce/content/202611/content_7085101.htm
const holidays2027 = new Set(["01-01","02-05","02-08","02-09","02-10","02-11","02-12",
    "04-05","05-03","05-04","05-05","06-09","09-15","10-01","10-04","10-05","10-06","10-07"]);
function deepSeekPeak(date) {
    const day = date.getUTCDay(), hour = date.getUTCHours();
    if (day === 0 || day === 6 || !((hour >= 1 && hour < 4) || (hour >= 6 && hour < 10))) return false;
    // During both peak windows the UTC and China calendar dates coincide.
    return date.getUTCFullYear() !== 2027 || !holidays2027.has(date.toISOString().slice(5,10));
}

function publicRates(route, id, prompt, fast, date) {
    if (fast && route !== "openai" && route !== "openai-codex") return;
    switch (route) {
    case "openai":
    case "openai-codex": {
        // These configurations have time-limited rates. Avoid projecting
        // a promotion beyond the confirmed period.
        const healthcare = id.endsWith("-healthcare");
        if (healthcare) {
            if (date.getUTCFullYear() > 2026 || fast) return;
            id = id.slice(0, -"-healthcare".length);
            if (!["gpt-6.3-astra","gpt-6.2-astra","gpt-6.2-sol","gpt-6-astra",
                  "gpt-6.1-sol","gpt-6.1-terra","gpt-6-luna"].includes(id)) return;
        }
        let rates = openAIRates.get(id);
        if (!rates) return;
        const long = prompt > 272000 && id !== "gpt-5.6-cyber" &&
            (rates.length === 5 || /^gpt-5\.[45](-pro)?$/.test(id));
        if (healthcare && (id === "gpt-6-astra" || id === "gpt-6.1-sol")) rates = rates.slice(0,3);
        if (fast && (id.endsWith("-cyber") ||
            (rates.length !== 5 && !["gpt-5.5","gpt-5.4","gpt-5.4-mini"].includes(id)))) return;
        const speed = !fast ? 1 : id === "gpt-5.5" ? 2.5 : 2;
        return rates.map((price, i) => price * speed * (long ? (i === 1 ? 1.5 : 2) : 1));
    }
    // https://ai.google.dev/gemini-api/docs/pricing
    case "google":
    case "google-ai-ultra":
        switch (id) {
        // https://ai.google.dev/gemini-api/docs/models/gemini-4-argon
        case "gemini-4-argon": case "gemini-4-carbon": return [4,20,.2,5];
        case "gemini-4-neon": return [3,15,.15,3.75];
        case "gemini-helium": case "gemini-4-hydrogen": return [1.5,7.5,.075,1.875];
        // Google routes deprecated 2.5 Pro and Flash to 3.8 Flash and
        // 3.5 Flash-Lite respectively (see the individual model pages).
        case "gemini-2.5-pro": case "gemini-3.5-flash":
        case "gemini-3.8-flash": case "gemini-3.7-flash": case "gemini-3.6-flash":
            return date.getUTCFullYear() > 2026 ? [1.5,7.5,.15] : [.75,3.75,.075];
        case "gemini-2.5-flash": case "gemini-3.5-flash-lite": return [.3,2.5,.03];
        case "gemini-3.1-flash-lite": return [.25,1.5,.025];
        case "gemini-3.1-pro-preview": case "gemini-3.1-pro-preview-customtools":
            return prompt > 200000 ? [4,18,.4] : [2,12,.2];
        case "gemini-3-flash-preview": return [.5,3,.05];
        case "gemini-2.5-flash-lite": return [.1,.4,.01];
        }
        break;
    // https://platform.claude.com/docs/en/about-claude/pricing
    case "anthropic":
        switch (id) {
        case "claude-fable-5-2": return [8,40,.2,10,16];
        case "claude-fable-5-1": return [10,50,.25,12.5,20];
        case "claude-fable-5": return [10,50,1,12.5,20];
        case "claude-opus-5-6": case "claude-opus-5-5": return [4,20,.2,5,8];
        case "claude-opus-5": case "claude-opus-4-8": case "claude-opus-4-7":
        case "claude-opus-4-6": case "claude-opus-4-5": case "claude-opus-4-5-20251101":
            return [5,25,.5,6.25,10];
        case "claude-sonnet-5-6": case "claude-sonnet-5-5": return [2,10,.1,2.5,4];
        case "claude-sonnet-5": return [2,10,.2,2.5,4];
        case "claude-sonnet-4-6": return [3,15,.3,3.75,6];
        case "claude-haiku-5-5": return prompt > 100000 ? [.5,2.5,.05,.625,1] : [.1,.5,.01,.125,.2];
        case "claude-haiku-4-5": case "claude-haiku-4-5-20251001": return [1,5,.1,1.25,2];
        }
        break;
    // https://platform.kimi.ai/docs/pricing/chat and https://platform.kimi.com/docs/pricing/chat
    case "kimi-coding":
        if (!["k3","k3-256k","k3.1-pro","k3.1-pro-highspeed"].includes(id)) return;
        return publicRates("moonshotai", id === "k3-256k" ? "kimi-k3" : "kimi-"+id, prompt, false, date);
    case "moonshotai":
    case "moonshotai-cn": {
        const cn = route === "moonshotai-cn";
        switch (id) {
        case "kimi-k3.1-pro": return cn ? [13,68,1.3,13,26] : [2,10,.2,2,4];
        case "kimi-k3.1-pro-highspeed": return cn ? [26,136,1.3,26,52] : [4,20,.2,4,8];
        case "kimi-k3": return cn ? [20,100,2,20,40] : [3,15,.3,3,6];
        case "kimi-k2.7-code": return cn ? [6.5,27,1.3] : [.95,4,.19];
        case "kimi-k2.7-code-highspeed": return cn ? [13,54,2.6] : [1.9,8,.38];
        case "kimi-k2.6": return cn ? [6.5,27,1.1] : [.95,4,.16];
        }
        break;
    }
    // https://api-docs.deepseek.com/quick_start/pricing
    case "deepseek":
        if (["deepseek-flash","deepseek-v4-flash","deepseek-v4-flash-vision-exp"].includes(id))
            return deepSeekPeak(date) ? [.3,1.2,.006] : [.15,.6,.003];
        if (id === "deepseek-v4-pro") return deepSeekPeak(date) ? [1.32,3.96,.044] : [.66,1.98,.022];
        break;
    // https://docs.z.ai/guides/overview/pricing and https://docs.bigmodel.cn/cn/guide/start/pricing
    case "zai":
    case "zai-coding-cn": {
        const cn = route === "zai-coding-cn";
        if (id === "glm-5.4" || id === "glm-5.3") return cn ? [8,28,2] : [1.4,4.4,.26];
        if (id === "glm-5.3-flash") return cn ? [.8,2.8,.23] : [.15,.5,.03];
        break;
    }
    // https://platform.minimax.io/docs/guides/pricing-paygo and https://platform.minimaxi.com/docs/guides/pricing-paygo
    case "minimax":
    case "minimax-cn": {
        const cn = route === "minimax-cn";
        if (id === "MiniMax-M3") {
            if (cn) return prompt > 512000 ? [4.2,16.8,.84] : [2.1,8.4,.42];
            return prompt > 512000 ? [.6,2.4,.12] : [.3,1.2,.06];
        }
        if (id === "MiniMax-M4") return cn ? [5,20,.3] : [.8,3.1,.05];
        if (id === "MiniMax-M4-Highspeed") return cn ? [10,40,.6] : [1.6,6.2,.1];
        if (id === "MiniMax-M3.1-Flash") return cn ? [1,4,.1] : [.15,.6,.015];
        if (id === "DeepSeek-Flash") {
            if (cn) return deepSeekPeak(date) ? [2,8,.04] : [1,4,.02];
            return publicRates("deepseek","deepseek-flash",prompt,false,date);
        }
    }
    }
}

const presetRoutes = new Map([
    ["https://api.deepseek.com/v1/chat/completions", "deepseek"],
    ["https://api.deepseek.com/chat/completions", "deepseek"],
    ["https://api.openai.com/v1/chat/completions", "openai"],
    ["https://generativelanguage.googleapis.com/v1beta/openai/chat/completions", "google"]
]);

export function measureReply(request, usage, date = new Date()) {
    const count = n => Number.isSafeInteger(n) && n > 0 ? n : 0;
    const input = count(usage.input), output = count(usage.output);
    const read = count(usage.cacheRead), write = count(usage.cacheWrite), hour = count(usage.cacheWrite1h);
    const cache = read + write;
    const tokens = count(usage.totalTokens) || input + output + cache;
    if (!tokens) return;
    const route = request.catalog?.provider ?? presetRoutes.get(request.endpoint);
    const currency = route?.endsWith("-cn") ? "CNY" : "USD";
    const sample = {type:"meter",tokens,input,output,cache,currency,cost:null};
    if (hour > write || tokens !== input + output + cache) return sample;
    const rates = publicRates(route, request.model, input + cache, request.fast, date);
    if (!rates) return sample;
    // Rates have at most three decimals per million. Calculate in integer
    // billionths of the currency before converting once at the bridge.
    const nanos = [input,output,read,write-hour,hour].reduce(
        (sum,n,i) => n ? sum + n * Math.round(rates[i] * 1000) : sum, 0);
    if (Number.isSafeInteger(nanos) && nanos > 0) sample.cost = nanos / 1_000_000_000;
    return sample;
}
