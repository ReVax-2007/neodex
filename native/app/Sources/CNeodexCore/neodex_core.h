// neoDEX's shared Rust core (native/corelib). Strings returned are JSON; free them with
// neodex_string_free.
#include <stdbool.h>
#include <stdint.h>

typedef struct NeodexSampler NeodexSampler;

NeodexSampler *neodex_sampler_new(void);
void neodex_sampler_free(NeodexSampler *s);
char *neodex_sample(NeodexSampler *s);
char *neodex_system_info(void);
char *neodex_find_processes(const char *query, const char *sort);
char *neodex_kill_process(uint32_t pid, bool force);

typedef struct NeodexNetSampler NeodexNetSampler;
NeodexNetSampler *neodex_net_sampler_new(void);
void neodex_net_sampler_free(NeodexNetSampler *s);
char *neodex_net_sample(NeodexNetSampler *s);

typedef struct NeodexClaudePoller NeodexClaudePoller;
NeodexClaudePoller *neodex_claude_poller_new(void);
void neodex_claude_poller_free(NeodexClaudePoller *p);
char *neodex_claude_poll(NeodexClaudePoller *p);

char *neodex_shell_commands(void);
char *neodex_about(const char *version);

// Folders: list_dir and open_in_app answer {"ok": ...} or {"error": "..."}.
char *neodex_list_dir(const char *path);
char *neodex_folder_apps(void);
char *neodex_open_in_app(const char *app, const char *dir);
// The file viewer: read answers {"ok": {"text": "..." | null, "size": n, "tooLarge": bool}}.
char *neodex_read_text_file(const char *path);
char *neodex_write_text_file(const char *path, const char *text);

// Get It Done tasks: {"ok": ...} or {"error": "..."}.
char *neodex_tasks_list(void);
char *neodex_task_add(const char *title, const char *body, const char *priority, const char *due);
char *neodex_task_update(int32_t id, const char *title, const char *body, const char *priority, const char *due);
char *neodex_task_set_completed(int32_t id, bool completed);
char *neodex_task_delete(int32_t id);
char *neodex_task_undo_delete(void);
char *neodex_tasks_stamp(void);

// Agent permission hooks on 127.0.0.1:47821. cb gets {"request": {...}} or {"closed": id}
// on a background thread; the string is valid only during the call.
char *neodex_approvals_start(void (*cb)(const char *json, void *ctx), void *ctx);
char *neodex_approvals_respond(uint64_t id, bool allow);

void neodex_string_free(char *p);
