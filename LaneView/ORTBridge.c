#include "Bridge.h"
#if __has_include(<onnxruntime/onnxruntime_c_api.h>)
#include <onnxruntime/onnxruntime_c_api.h>
#elif __has_include(<onnxruntime_c/onnxruntime_c_api.h>)
#include <onnxruntime_c/onnxruntime_c_api.h>
#else
#include "onnxruntime_c_api.h"
#endif
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
// ORT 1.20 legacy CoreML API; weak link because some mobile packages omit this EP.
extern OrtStatus *ORT_API_CALL OrtSessionOptionsAppendExecutionProvider_CoreML(OrtSessionOptions *, uint32_t) __attribute__((weak_import));
typedef struct { int coreml; const OrtApi *api; OrtEnv *env; OrtSession *session; OrtMemoryInfo *memory; } LVORT;
static void msg(char *error, size_t cap, const char *s) { if(error && cap) snprintf(error,cap,"%s",s?s:"ONNX Runtime error"); }
static int failed(const OrtApi *api, OrtStatus *status, char *error, size_t cap) {
    if(!status) return 0;
    msg(error,cap,api->GetErrorMessage(status)); api->ReleaseStatus(status); return 1;
}
void LVORTDestroy(void *handle) {
    LVORT *h=handle; if(!h) return;
    if(h->memory) h->api->ReleaseMemoryInfo(h->memory);
    if(h->session) h->api->ReleaseSession(h->session);
    if(h->env) h->api->ReleaseEnv(h->env);
    free(h);
}
static void *create(const char *path,char *error,size_t cap,int preferCoreML) {
    const OrtApi *api=OrtGetApiBase()->GetApi(ORT_API_VERSION);
    if(!api || !path) {msg(error,cap,"ONNX Runtime API unavailable");return NULL;}
    LVORT *h=calloc(1,sizeof(*h)); OrtSessionOptions *options=NULL;
    if(!h) {msg(error,cap,"Out of memory");return NULL;} h->api=api;
    if(failed(api,api->CreateEnv(ORT_LOGGING_LEVEL_WARNING,"LaneView",&h->env),error,cap)) goto fail;
    if(failed(api,api->CreateSessionOptions(&options),error,cap)) goto fail;
    if(failed(api,api->SetIntraOpNumThreads(options,2),error,cap)) goto fail;
    if(failed(api,api->SetInterOpNumThreads(options,1),error,cap)) goto fail;
    if(failed(api,api->AddSessionConfigEntry(options,"session.intra_op.allow_spinning","0"),error,cap)) goto fail;
    if(failed(api,api->AddSessionConfigEntry(options,"session.inter_op.allow_spinning","0"),error,cap)) goto fail;
    if(preferCoreML) {
        if(!OrtSessionOptionsAppendExecutionProvider_CoreML) goto fail;
        // 0 = default CoreML compute units (Apple may choose CPU/GPU/ANE).
        if(failed(api,OrtSessionOptionsAppendExecutionProvider_CoreML(options,0),error,cap)) goto fail;
        h->coreml=1;
    }
    if(failed(api,api->CreateSession(h->env,path,options,&h->session),error,cap)) goto fail;
    if(failed(api,api->CreateCpuMemoryInfo(OrtArenaAllocator,OrtMemTypeDefault,&h->memory),error,cap)) goto fail;
    api->ReleaseSessionOptions(options);return h;
fail:
    if(options) api->ReleaseSessionOptions(options);LVORTDestroy(h);return NULL;
}
void *LVORTCreate(const char *path,char *error,size_t cap) {
    LVORT *h=create(path,error,cap,1);if(h)return h;
    return create(path,error,cap,0);
}
void *LVORTCreateCPU(const char *path,char *error,size_t cap) {return create(path,error,cap,0);}
int LVORTCoreML(void *handle) {return handle ? ((LVORT*)handle)->coreml:0;}
static int copyOutput(const OrtApi *api,OrtValue *value,float **out,size_t *count,char *error,size_t cap) {
    OrtTensorTypeAndShapeInfo *info=NULL; ONNXTensorElementDataType type; void *data=NULL;size_t n=0;int ok=0;
    if(!value) {msg(error,cap,"Missing model output");return 0;}
    if(failed(api,api->GetTensorTypeAndShape(value,&info),error,cap)) goto end;
    if(failed(api,api->GetTensorElementType(info,&type),error,cap)) goto end;
    if(type!=ONNX_TENSOR_ELEMENT_DATA_TYPE_FLOAT) {msg(error,cap,"Unexpected output type");goto end;}
    if(failed(api,api->GetTensorShapeElementCount(info,&n),error,cap)) goto end;
    if(!n || n>10000000) {msg(error,cap,"Unexpected output size");goto end;}
    if(failed(api,api->GetTensorMutableData(value,&data),error,cap)) goto end;
    if(!data) {msg(error,cap,"Missing output data");goto end;}
    *out=malloc(n*sizeof(float));if(!*out) {msg(error,cap,"Out of memory");goto end;}
    memcpy(*out,data,n*sizeof(float));*count=n;ok=1;
end: if(info) api->ReleaseTensorTypeAndShapeInfo(info);return ok;
}
int LVORTRun(void *handle,float *input,size_t count,float **det,size_t *detCount,float **lane,size_t *laneCount,char *error,size_t cap) {
    LVORT *h=handle; if(!h||!input||count!=3*320*320||!det||!lane||!detCount||!laneCount) {msg(error,cap,"Invalid input");return 0;}
    *det=NULL;*lane=NULL;*detCount=0;*laneCount=0;
    const OrtApi *api=h->api; OrtValue *in=NULL,*outs[2]={NULL,NULL};int ok=0;
    const int64_t dims[]={1,3,320,320};const char *names[]={"images"};const char *outNames[]={"det_out","lane_line_seg"};
    if(failed(api,api->CreateTensorWithDataAsOrtValue(h->memory,input,count*sizeof(float),dims,4,ONNX_TENSOR_ELEMENT_DATA_TYPE_FLOAT,&in),error,cap)) goto end;
    const OrtValue *inputs[]={in};
    if(failed(api,api->Run(h->session,NULL,names,inputs,1,outNames,2,outs),error,cap)) goto end;
    if(!copyOutput(api,outs[0],det,detCount,error,cap)) goto end;
    if(!copyOutput(api,outs[1],lane,laneCount,error,cap)) goto end;
    ok=1;
end:
    if(in) api->ReleaseValue(in);
    for(int i=0;i<2;i++) if(outs[i]) api->ReleaseValue(outs[i]);
    if(!ok) {free(*det);free(*lane);*det=NULL;*lane=NULL;*detCount=0;*laneCount=0;}
    return ok;
}
void LVORTFree(float *data) {free(data);}
