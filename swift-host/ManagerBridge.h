#include <stdbool.h>
char *diehao_manager_snapshot(const char *path);
char *diehao_manager_session(const char *path, const char *request);
void diehao_manager_snapshot_free(char *bytes);
char *diehao_manager_query(const char *path, const char *request, const char *cookie_pairs, void *context,
                           bool (*is_cancelled)(void *));
bool diehao_with_account_write_lock(void *context, void (*callback)(void *));
