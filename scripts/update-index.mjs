// SPDX-License-Identifier: MPL-2.0
// Read public release metadata from gh api --paginate --slurp. Never copy download URLs.
import { readFileSync } from "node:fs";

const pages = JSON.parse(readFileSync(0, "utf8"));
const required = process.argv[2];
const releases = [];
const version = /^(0|[1-9]\d*)\.(0|[1-9]\d*)\.(0|[1-9]\d*)(?:-beta\.([1-9]\d*))?$/;
for (const {tag_name, draft, prerelease, assets} of pages.flat()) {
    if (draft !== false || !tag_name.startsWith("v")) continue;
    const number = tag_name.slice(1);
    const match = version.exec(number);
    if (!match || number.length > 32 || prerelease !== Boolean(match[4])) continue;
    const zip = "Mowen-" + number + "-universal.zip";
    const names = [zip, zip + ".sha256"];
    if (!names.every(name => assets.some(a => a.state === "uploaded" && a.name === name && a.size > 0))) continue;
    releases.push({tag_name, draft, prerelease, assets: names.map(name => ({name}))});
}
if (!required || !releases.some(r => r.tag_name === required)) throw new Error("缺少已发布的目标更新包");
const key = entry => version.exec(entry.tag_name.slice(1)).slice(1).map(n => n ? BigInt(n) : 10n ** 32n);
releases.sort((a, b) => {
    const x = key(a), y = key(b);
    for (let i = 0; i < x.length; i++) if (x[i] !== y[i]) return x[i] > y[i] ? -1 : 1;
    return 0;
});
const index = JSON.stringify({schemaVersion: 1, releases});
if (Buffer.byteLength(index) >= 512 * 1024) throw new Error("索引超过客户端限制");
console.log(index);
