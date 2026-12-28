// SPDX-License-Identifier: MPL-2.0
// The pinned Pi SDK answers the browser before exchanging the authorization
// code. Change only those two messages in the staged app, before signing.
import {readFileSync, writeFileSync} from "node:fs";
import {join} from "node:path";

const page = join(process.argv[2], "node_modules/@earendil-works/pi-ai/dist/utils/oauth-page.js");
const source = readFileSync(page, "utf8");
const signature = "export function oauthSuccessHtml(message) {";
if (source.split(signature).length !== 2) throw Error("Review the Pi OAuth callback page before packaging");
const copy = `
    if (message === "Signed in to OpenAI. You may now close this page." ||
        message === "Signed in to ChatGPT. You may now close this page.") {
        const zh = process.env.MOWEN_LOGIN_LANGUAGE === "zh-Hans";
        const title = zh ? "已收到授权回调" : "Authorization callback received";
        return oauthPageHtml({
            title, heading: title,
            message: zh ? "请返回墨问查看登录结果。此页面可以关闭。" :
                "Return to Mowen to check whether sign-in completed. You can close this page."
        });
    }`;
writeFileSync(page, source.replace(signature, signature + copy));
