#ifndef LANEVIEW_BRIDGE_H
#define LANEVIEW_BRIDGE_H
#include <stddef.h>
void *LVORTCreate(const char *path, char *error, size_t errorCapacity);
void LVORTDestroy(void *handle);
int LVORTRun(void *handle, float *input, size_t count,
             float **det, size_t *detCount, float **lane, size_t *laneCount,
             char *error, size_t errorCapacity);
void LVORTFree(float *data);
#endif
