import {existsSync, mkdtempSync, realpathSync as physical, rmSync} from "node:fs";
import {tmpdir, userInfo} from "node:os";
import {join as pathJoin, dirname} from "node:path";

// Only the OS boundary is authoritative. The classifier decides whether to
// prompt before execution, including for destructive actions inside the project.
const profile = String.raw`(version 1)
(deny default)
(allow process-exec process-fork sysctl-read file-read-metadata file-test-existence)
(allow process-info* signal (target same-sandbox))
(allow file-read* file-map-executable
    (subpath (param "ROOT")) (subpath (param "TEMP")) (subpath (param "PI"))
    (subpath "/bin") (subpath "/usr") (subpath "/sbin") (literal "/")
    (subpath "/System/Library") (subpath "/System/Volumes/Preboot") (subpath "/Library/Apple")
    (subpath "/Library/Developer") (subpath "/Applications/Xcode.app")
    (subpath "/opt/homebrew") (literal "/private/etc/localtime") (literal "/private/etc/hosts")
    (literal "/dev/null") (literal "/dev/random") (literal "/dev/urandom"))
(allow file-write* (subpath (param "ROOT")) (subpath (param "TEMP")))
(allow file-read* (subpath "/private/var/db/dyld") (subpath "/private/var/db/timezone") (subpath "/private/var/db/DarwinDirectory") (subpath "/Library/Preferences"))
(allow mach-lookup (global-name "com.apple.system.opendirectoryd.libinfo"))
(allow file-write-data (literal "/dev/null"))
(deny file-write* (regex #"/[.](git|pi|codex|agents)(/|$)"))
(deny file-read-data file-write*
    (subpath (param "AGENT"))
    (regex #"/([.](env([.][^/]*)?|ssh|aws|gnupg|npmrc|netrc|pi)|id_(rsa|ed25519)|[^/]+[.](pem|key|p12|pfx)|(auth|credentials|secrets?)[.]json)(/|$)"))`;

export function projectShellAvailable(directory) {
    const home = userInfo().homedir;
    return process.platform === "darwin" && existsSync("/usr/bin/sandbox-exec") &&
        directory !== "/" && directory !== home && !home.startsWith(directory + "/");
}

// Pass values as separate arguments via a fixed launcher. No user text becomes
// part of the outer shell script or the Seatbelt profile.
export function sandboxLaunch(directory, temp, agent, command) {
    return {
        cwd:directory,
        command:'exec /usr/bin/sandbox-exec -D "ROOT=$PWD" -D "TEMP=$TMPDIR" -D "PI=$PI_ROOT" -D "AGENT=$AGENT_ROOT" -p "$PROFILE" /bin/bash --noprofile --norc -c "$SCRIPT"',
        env:{HOME:temp, TMPDIR:temp, LANG:"en_US.UTF-8", PATH:dirname(process.execPath) + ":/usr/bin:/bin:/usr/sbin:/sbin:/opt/homebrew/bin:/usr/local/bin",
            PI_ROOT:dirname(dirname(process.execPath)), AGENT_ROOT:physical(agent), PROFILE:profile, SCRIPT:command,
            GIT_OPTIONAL_LOCKS:"0", GIT_TERMINAL_PROMPT:"0"}
    };
}

export function projectBash(sdk, directory, agent, grants) {
    const bash = sdk.createBashToolDefinition(directory);
    return {...bash, async execute(id, args, signal, onUpdate, context) {
        const grant = grants.get(id);
        grants.delete(id);
        if (!grant || grant.command !== args.command || (context?.cwd && context.cwd !== directory))
            throw Error("命令或工作目录已变更，请重新申请执行。");
        if (grant.outside) return bash.execute(id, args, signal, onUpdate, context);
        const temp = physical(mkdtempSync(pathJoin(tmpdir(), "mowen-shell-")));
        try {
            const confined = sdk.createBashToolDefinition(directory, {
                shellPath:"/bin/bash", exposeSessionEnvironment:false,
                spawnHook:() => sandboxLaunch(directory, temp, agent, args.command)
            });
            return await confined.execute(id, args, signal, onUpdate, context);
        } finally {
            rmSync(temp, {recursive:true, force:true});
        }
    }};
}
