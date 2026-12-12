#ifndef WATCH_UPDATER_H
#define WATCH_UPDATER_H

#include <stdbool.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef void (*AWUpdaterStatusCallback)(const char * _Nonnull json);

void aw_updater_initialize(bool enabled, AWUpdaterStatusCallback _Nullable callback);
void aw_updater_check(void);
char * _Nonnull aw_updater_status(void);

#ifdef __cplusplus
}
#endif

#endif
