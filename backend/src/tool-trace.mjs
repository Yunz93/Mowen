// SPDX-License-Identifier: MPL-2.0
// Display-only data. Never substitute a preview for the tool input or an approval.
export function commandPreview(value, key) {
    if (typeof value !== "string" || !value.trim()) return;
    // Hide the whole command rather than guessing where a quoted secret ends.
    const sensitive = /(?:password|passwd|passphrase|secret|token(?![a-z])|api[-_]?key|access[-_]?key|authorization|bearer|cookie|credential|private[-_ ]?key|[?&](?:key|sig|auth|code)=|\b(?:https?|ssh|ftp):\/\/[^\s/]+@)/i;
    const secretValue = /\b(?:sk-|gh[pousr]_|github_pat_|AKIA|xox[baprs]-)[\w-]{8,}/i;
    // Short curl flags overlap with routine git and grep options.
    const curlData = /\bcurl\b/.test(value) && /\s-[a-zA-Z]*[uHbdF]/.test(value);
    const secretOption = /(?:^|\s)--(?:user|header|data(?:-raw)?|auth|key)(?:\s|=)|\b(?:sshpass|sudo -S)\b|(?:^|\s)KEY=/i;
    if ((key && key !== "oauth" && value.includes(key)) || sensitive.test(value) ||
        secretValue.test(value) || curlData || secretOption.test(value))
        return "[REDACTED]";
    const clean = value.trim().replace(/\r\n?/g,"\n")
        .replace(/[\x00-\x08\x0b-\x1f\x7f-\x9f\u202a-\u202e\u2066-\u2069]/g,"�");
    return clean.length > 2048 ? clean.slice(0,2048).replace(/[\ud800-\udbff]$/,"") + "…" : clean;
}

// Pi can announce a call before its approval hook runs. Only approved calls
// are shown as running. Keep the latest output per call, never on saved steps.
export function toolTrace(emit, key) {
    const calls = new Map();
    function display(item) {
        if (!item) return emit({type:"tool",name:""});
        const {name,id,command,output,reviewing} = item;
        emit({type:"tool",name,id,command,output,reviewing});
    }
    function track(event) {
        let item = calls.get(event.toolCallId);
        if (!item) {
            item = {name:event.toolName,id:event.toolCallId,at:Date.now(),last:0};
            calls.set(item.id,item);
        }
        if (item.name === "bash" && !item.approval) {
            item.command = commandPreview((event.input ?? event.args)?.command, key);
        }
        return item;
    }
    return {
        get active() { return calls.size > 0; },
        reviewing(event) {
            const item = track(event);
            item.reviewing = true;
            display(item);
        },
        approved(event, approval, web = false) {
            const item = track(event);
            if (web) {
                item.name = "mowen_web";
                delete item.command;
            }
            item.approval = approval;
            item.reviewing = false;
            item.at = Date.now();
            display(item);
        },
        accept(event) {
            if (event.type === "tool_execution_start") {
                track(event);
                return;
            }
            const item = calls.get(event.toolCallId);
            if (!item) return;
            if (event.type === "tool_execution_update" && item.name === "bash" &&
                item.approval && item.command !== "[REDACTED]" && Date.now() - item.last >= 300) {
                const output = event.partialResult?.content?.findLast(c => c.type === "text")?.text;
                if (typeof output === "string" && output.trim()) {
                    item.last = Date.now();
                    item.output = output.trimEnd().slice(-600);
                    display(item);
                }
            }
            if (event.type === "tool_execution_end") {
                calls.delete(item.id);
                const {name,command,approval} = item;
                const blocked = !!event.isError && !approval;
                emit({type:"step",name,command,approval,blocked,failed:!!event.isError,
                    ms:blocked ? 0 : Math.max(0,Math.round(event.durationMs ?? (Date.now()-item.at)))});
                display([...calls.values()].find(c => c.approval || c.reviewing));
            }
        }
    };
}
