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
void neodex_string_free(char *p);
