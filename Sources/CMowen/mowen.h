// SPDX-License-Identifier: MPL-2.0
#ifndef MOWEN_H
#define MOWEN_H
typedef struct MowenHandle MowenHandle;
// Serialize calls on the owning thread. Request is borrowed for the call.
// Release each returned UTF-8 JSON string once, then close the handle at teardown.
// selectbot(id, bot?) selects a snapshot for a regular chat. No bot restores its general model.
// send, retry, compact and resume accept transient, digest-checked skill documents.
// detachproject(id) revokes trust and preserves conversations as independent chats.
// archivechat binds the selected independent chat by id to a verified directory without creating a chat.
// startchat creates one conversation, optionally with a new project, in one commit.
// destination.kind is independent, existing or new. Project destinations pin the directory identity.
// projectpreferences stores optional service and mode defaults for new project chats and worktrees.
// Custom connections use catalog.provider mowen-{openai,anthropic}:UUID and never use OAuth.
// importhistory accepts paired text turns only. The backend owns chat IDs and permissions.
// JSON poll responses may contain replacement per-chat model totals in meters.
// Token counts are integers. currency is USD or CNY for API equivalents, absent on legacy Pi estimates.
// tools maps chat IDs to live {name,id,command,output,reviewing} objects.
// Saved steps may have command, blocked and textOffset (UTF-8 bytes into reply text).
// Tool output is transient. Legacy steps may have no position.
// openairoutes replaces per-handle, transient macOS proxy routes for OpenAI OAuth.
// A webTurn approval covers public web reads in the current turn only.
// Bind the validated engine once, before opening any chat.
// dynamic.dynamic uses schema 6/7/8 (options, transient skill documents), run, revision, plan, event and optional task/owner. No persisted keys.
// v8 approval may restrict materials by task and opt into preflight, peer_review or confirm_changes.
// team.team carries chat, run, revision, event and kind. Targets are transient only.
// group.action manages bots and group turns. Only transient targets carry credentials.
// exchange targets the latest turn once. A replyTo UUID links each response to
// an earlier reply in that turn. No model-generated text can schedule new work.
// poll.groupUpdates append text at UTF-8 offset to chat/turn/attempt. Terminal
// states replace the group snapshot. Active IDs and approvals use the parent chat.
int mowen_select_pi_runtime(const char *directory);
MowenHandle *mowen_new(void);
char *mowen_call(MowenHandle *handle, const char *request);
void mowen_free(char *reply);
void mowen_close(MowenHandle *handle);
#endif
