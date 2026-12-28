// SPDX-License-Identifier: MPL-2.0
import {existsSync, mkdtempSync, realpathSync as physical, rmSync} from "node:fs";
import {tmpdir, userInfo} from "node:os";
import {join as pathJoin, dirname} from "node:path";

// Only the OS boundary is authoritative. The classifier decides whether to
// prompt before execution, including for destructive actions inside the project.
const profile = readOnly => String.raw`(version 1)
(deny default)
(allow process-exec process-fork sysctl-read)
; Developer tool shims resolve the selected Xcode before invoking git or python.
(allow file-read-metadata file-test-existence
    (subpath "/private/var/select") (literal "/private/var/db/xcode_select_link")
    (literal "/var") (literal "/private/var") (literal "/private") (literal "/tmp")
    (literal "/etc") (literal "/dev") (literal "/Library") (literal "/Applications") (literal "/opt"))
(allow process-info* signal (target same-sandbox))
(allow file-read* file-map-executable
    (subpath (param "ROOT")) (subpath (param "TEMP")) (subpath (param "PI"))
    (subpath "/bin") (subpath "/usr") (subpath "/sbin") (literal "/")
    (subpath "/System/Library") (subpath "/System/Volumes/Preboot") (subpath "/Library/Apple")
    (subpath "/Library/Developer") (subpath "/Applications/Xcode.app")
    (subpath "/opt/homebrew") (literal "/private/etc/localtime") (literal "/private/etc/hosts")
    (literal "/dev/null") (literal "/dev/random") (literal "/dev/urandom"))
(allow file-write* (subpath (param "TEMP")))
${readOnly ? "" : '(allow file-write* (subpath (param "ROOT")))'}
(allow file-read* (subpath "/private/var/db/dyld") (subpath "/private/var/db/timezone") (subpath "/private/var/db/DarwinDirectory") (subpath "/Library/Preferences"))
(allow mach-lookup (global-name "com.apple.system.opendirectoryd.libinfo"))
(allow file-write-data (literal "/dev/null"))
(deny file-write* (regex #"/[.](git|pi|codex|agents)(/|$)"))
(deny file-read-data file-write*
    (subpath (param "AGENT"))
    (regex #"/([.](env([.][^/]*)?|ssh|aws|gnupg|npmrc|netrc|pi|zshrc|bashrc|profile)|id_(rsa|dsa|ecdsa|ed25519)[^/]*|[^/]+[.](pem|key|p12|pfx)|(auth|credentials|secrets?)[.]json)(/|$)"))`;

export function projectShellAvailable(directory) {
    const home = userInfo().homedir;
    return process.platform === "darwin" && existsSync("/usr/bin/sandbox-exec") &&
        directory !== "/" && directory !== home && !home.startsWith(directory + "/");
}

// Pass values as separate arguments via a fixed launcher. No user text becomes
// part of the outer shell script or the Seatbelt profile.
export function sandboxLaunch(directory, temp, agent, command, readOnly = false) {
    // Node resolves a script one component at a time. Allow stat on just
    // those parent directories, without granting listings or sibling access.
    const piRoot = dirname(dirname(process.execPath));
    const parents = new Set();
    for (const path of [directory, temp, piRoot]) {
        for (let p = dirname(path); p !== dirname(p); p = dirname(p)) parents.add(p);
    }
    const variables = Object.fromEntries([...parents].map((path,i) => ["PARENT_"+i,path]));
    const keys = Object.keys(variables);
    const params = keys.map(key => `-D "${key}=$${key}"`).join(" ");
    const literals = keys.map(key => `(literal (param "${key}"))`).join(" ");
    const ancestors = keys.length ? `\n(allow file-read-metadata file-test-existence ${literals})` : "";
    return {
        cwd:directory,
        command:`exec /usr/bin/sandbox-exec ${params} -D "ROOT=$PWD" -D "TEMP=$TMPDIR" -D "PI=$PI_ROOT" -D "AGENT=$AGENT_ROOT" -p "$PROFILE" /bin/bash --noprofile --norc -c "$SCRIPT"`,
        env:{HOME:temp, TMPDIR:temp, LANG:"en_US.UTF-8", PATH:dirname(process.execPath) + ":/usr/bin:/bin:/usr/sbin:/sbin:/opt/homebrew/bin:/usr/local/bin",
            ...variables, PI_ROOT:piRoot, AGENT_ROOT:physical(agent), PROFILE:profile(readOnly) + ancestors, SCRIPT:command,
            ...(readOnly ? {GIT_CONFIG_COUNT:"2", GIT_CONFIG_KEY_0:"core.fsmonitor", GIT_CONFIG_VALUE_0:"false",
                GIT_CONFIG_KEY_1:"core.hooksPath", GIT_CONFIG_VALUE_1:"/dev/null", GIT_PAGER:"cat"} : {}),
            npm_config_offline:"true", npm_config_yes:"false", npm_config_update_notifier:"false",
            GIT_OPTIONAL_LOCKS:"0", GIT_TERMINAL_PROMPT:"0"}
    };
}

export function projectBash(sdk, directory, agent, grants, matchesDirectory) {
    const bash = sdk.createBashToolDefinition(directory);
    return {...bash, async execute(id, args, signal, onUpdate, context) {
        const grant = grants.get(id);
        grants.delete(id);
        if (!grant || grant.command !== args.command || (context?.cwd && context.cwd !== directory) || !matchesDirectory())
            throw Error("命令或工作目录已变更，请重新申请执行。");
        if (grant.read) return grant.read(signal);
        if (grant.outside) return bash.execute(id, args, signal, onUpdate, context);
        const temp = physical(mkdtempSync(pathJoin(tmpdir(), "mowen-shell-")));
        try {
            const confined = sdk.createBashToolDefinition(directory, {
                shellPath:"/bin/bash", exposeSessionEnvironment:false,
                spawnHook:() => sandboxLaunch(directory, temp, agent, args.command, grant.readOnly)
            });
            return await confined.execute(id, args, signal, onUpdate, context);
        } finally {
            rmSync(temp, {recursive:true, force:true});
        }
    }};
}
