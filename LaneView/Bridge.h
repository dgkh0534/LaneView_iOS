#ifndef LANEVIEW_BRIDGE_H
#define LANEVIEW_BRIDGE_H
#include <stddef.h>
void *LVORTCreate(const char *path, char *error, size_t errorCapacity);
void *LVORTCreateCPU(const char *path, char *error, size_t errorCapacity);
int LVORTCoreML(void *handle);
void LVORTDestroy(void *handle);
int LVORTRun(void *handle, float *input, size_t count,
             float **det, size_t *detCount, float **lane, size_t *laneCount,
             char *error, size_t errorCapacity);
void LVORTFree(float *data);
#ifdef __OBJC__
#import <Foundation/Foundation.h>
void LVSnapshot(id _Nonnull player, NSString * _Nonnull path);
NSInteger LVDecodedFrames(id _Nonnull player);
#endif
#endif
