// SPDX-License-Identifier: MPL-2.0
#ifndef MOWEN_H
#define MOWEN_H
typedef struct MowenHandle MowenHandle;
// Serialize calls on the owning thread. Request is borrowed for the call.
// Release each returned UTF-8 JSON string once, then close the handle at teardown.
// importhistory accepts paired text turns only. The backend owns chat IDs and permissions.
// JSON poll responses may contain replacement per-chat model totals in meters.
// Token counts are integers. currency is USD or CNY for API equivalents, absent on legacy Pi estimates.
// tools maps chat IDs to live {name,id,command,output,reviewing} objects.
// Saved steps may have command and blocked. Output is transient.
// openairoutes replaces per-handle, transient macOS proxy routes for OpenAI OAuth.
// A webTurn approval covers public web reads in the current turn only.
// Bind the validated engine once, before opening any chat.
int mowen_select_pi_runtime(const char *directory);
MowenHandle *mowen_new(void);
char *mowen_call(MowenHandle *handle, const char *request);
void mowen_free(char *reply);
void mowen_close(MowenHandle *handle);
#endif
