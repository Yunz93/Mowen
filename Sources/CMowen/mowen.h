#ifndef MOWEN_H
#define MOWEN_H
typedef struct MowenHandle MowenHandle;
// Serialize calls on the owning thread. Request is borrowed for the call.
// Release each returned UTF-8 JSON string once, then close the handle at teardown.
MowenHandle *mowen_new(void);
char *mowen_call(MowenHandle *handle, const char *request);
void mowen_free(char *reply);
void mowen_close(MowenHandle *handle);
#endif
