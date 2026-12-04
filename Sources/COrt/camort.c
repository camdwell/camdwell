// See include/camort.h.
//
// ONNX Runtime's C interface is one table of functions (`OrtApi`), reached through the one exported name
// `OrtGetApiBase`. The table only ever grows at its end: a function keeps its place for good, which is what lets a
// program built against one version run with a later library. This file uses a few functions from the first
// version of the table (places 2 to 100) and asks the library for version 1 of it, so any ONNX Runtime 1.x serves.
//
// The places below are those of `struct OrtApi` in the library's own header, onnxruntime_c_api.h. That header is
// not copied here: when this was written its repository could not be reached, so only these declarations, written
// by hand, are used. The real test (FakeCameraTests, "the real detector") proves them against a real library.
#include "camort.h"
#include <dlfcn.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

typedef struct OrtStatus OrtStatus;
typedef struct { const void *const *(*GetApi)(uint32_t version); const char *(*GetVersionString)(void); } OrtApiBase;

// places in the table
enum {
    kGetErrorMessage = 2, kCreateEnv = 3, kCreateSession = 7, kRun = 9, kCreateSessionOptions = 10,
    kSetIntraOpNumThreads = 24, kSetInterOpNumThreads = 25, kSessionGetInputName = 36, kSessionGetOutputName = 37,
    kCreateTensorWithDataAsOrtValue = 49, kGetTensorMutableData = 51, kGetTensorElementType = 60, kGetDimensionsCount = 61,
    kGetDimensions = 62, kGetTensorShapeElementCount = 64, kGetTensorTypeAndShape = 65, kCreateCpuMemoryInfo = 69,
    kAllocatorFree = 76, kGetAllocatorWithDefaultOptions = 78, kReleaseEnv = 92, kReleaseStatus = 93, kReleaseMemoryInfo = 94,
    kReleaseSession = 95, kReleaseValue = 96, kReleaseTensorTypeAndShapeInfo = 99, kReleaseSessionOptions = 100,
};

typedef const char *(*FnGetErrorMessage)(const OrtStatus *);
typedef OrtStatus *(*FnCreateEnv)(int level, const char *name, void **out);
typedef OrtStatus *(*FnCreateSession)(const void *env, const char *model, const void *options, void **out);
typedef OrtStatus *(*FnRun)(void *session, const void *runOptions, const char *const *inNames, const void *const *in, size_t inCount,
                            const char *const *outNames, size_t outCount, void **out);
typedef OrtStatus *(*FnOut)(void **out);
typedef OrtStatus *(*FnSetInt)(void *options, int n);
typedef OrtStatus *(*FnGetName)(const void *session, size_t index, void *allocator, char **out);
typedef OrtStatus *(*FnCreateTensor)(const void *memory, void *data, size_t bytes, const int64_t *shape, size_t shapeCount, int type, void **out);
typedef OrtStatus *(*FnGetData)(void *value, void **out);
typedef OrtStatus *(*FnGetType)(const void *info, int *out);
typedef OrtStatus *(*FnGetSize)(const void *info, size_t *out);
typedef OrtStatus *(*FnGetDims)(const void *info, int64_t *dims, size_t count);
typedef OrtStatus *(*FnGetShape)(const void *value, void **out);
typedef OrtStatus *(*FnCpuMemory)(int allocator, int memType, void **out);
typedef OrtStatus *(*FnFree)(void *allocator, void *p);
typedef void (*FnRelease)(void *);

struct CamOrt {
    const void *const *api;
    void *env, *session, *memory, *allocator;
    char *inName, *outName;
    char version[32];
};

#define FN(s, type, place) ((type)(s)->api[place])

/// 1 when all is well. Otherwise the reason is copied to `why`, the status is let go, and 0 is returned.
static int ok(const CamOrt *s, OrtStatus *st, char *why, int whyLength) {
    if (!st) return 1;
    if (why && whyLength > 0) snprintf(why, (size_t)whyLength, "%s", FN(s, FnGetErrorMessage, kGetErrorMessage)(st));
    FN(s, FnRelease, kReleaseStatus)(st);
    return 0;
}

static void say(char *why, int whyLength, const char *a, const char *b) {
    if (why && whyLength > 0) snprintf(why, (size_t)whyLength, "%s%s", a, b ? b : "");
}

CamOrt *camort_open(const char *library, const char *model, int threads, char *why, int whyLength) {
    void *lib = dlopen(library, RTLD_NOW | RTLD_LOCAL);
    if (!lib) { say(why, whyLength, "", dlerror()); return NULL; }
    const OrtApiBase *(*base)(void) = (const OrtApiBase *(*)(void))dlsym(lib, "OrtGetApiBase");
    if (!base || !base()) { say(why, whyLength, "this is not an ONNX Runtime library: ", library); return NULL; }
    CamOrt *s = calloc(1, sizeof(CamOrt));
    if (!s) { say(why, whyLength, "out of memory", NULL); return NULL; }
    snprintf(s->version, sizeof s->version, "%s", base()->GetVersionString ? base()->GetVersionString() : "");
    s->api = base()->GetApi(1);
    if (!s->api) { say(why, whyLength, "the library does not offer its first interface, version ", s->version); free(s); return NULL; }
    void *options = NULL;
    int good = ok(s, FN(s, FnCreateEnv, kCreateEnv)(3 /* errors only */, "camdwell", &s->env), why, whyLength)
        && ok(s, FN(s, FnOut, kCreateSessionOptions)(&options), why, whyLength)
        && ok(s, FN(s, FnSetInt, kSetIntraOpNumThreads)(options, threads > 0 ? threads : 1), why, whyLength)
        && ok(s, FN(s, FnSetInt, kSetInterOpNumThreads)(options, 1), why, whyLength)
        && ok(s, FN(s, FnCreateSession, kCreateSession)(s->env, model, options, &s->session), why, whyLength)
        && ok(s, FN(s, FnCpuMemory, kCreateCpuMemoryInfo)(1 /* arena */, 0 /* default */, &s->memory), why, whyLength)
        && ok(s, FN(s, FnOut, kGetAllocatorWithDefaultOptions)(&s->allocator), why, whyLength)
        && ok(s, FN(s, FnGetName, kSessionGetInputName)(s->session, 0, s->allocator, &s->inName), why, whyLength)
        && ok(s, FN(s, FnGetName, kSessionGetOutputName)(s->session, 0, s->allocator, &s->outName), why, whyLength);
    if (options) FN(s, FnRelease, kReleaseSessionOptions)(options);
    if (!good) { camort_close(s); return NULL; }
    return s;
}

const char *camort_version(const CamOrt *s) { return s ? s->version : ""; }

long camort_run(CamOrt *s, const float *input, int height, int width, float *output, long room,
                long long *dims, int *dimCount, char *why, int whyLength) {
    if (!s || !s->session || height <= 0 || width <= 0) { say(why, whyLength, "the model is not open", NULL); return -1; }
    const int64_t shape[4] = {1, 3, height, width};
    void *in = NULL, *out = NULL, *info = NULL, *data = NULL;
    size_t count = 0, n = 0;
    int type = 0;
    long result = -1;
    const char *const inNames[1] = {s->inName}, *const outNames[1] = {s->outName};
    // the input is only read; the library's interface is not marked so
    if (ok(s, FN(s, FnCreateTensor, kCreateTensorWithDataAsOrtValue)(s->memory, (void *)input, (size_t)3 * (size_t)height * (size_t)width * sizeof(float),
                                                                     shape, 4, 1 /* float */, &in), why, whyLength)
        && ok(s, FN(s, FnRun, kRun)(s->session, NULL, inNames, (const void *const *)&in, 1, outNames, 1, &out), why, whyLength)
        && ok(s, FN(s, FnGetShape, kGetTensorTypeAndShape)(out, &info), why, whyLength)
        && ok(s, FN(s, FnGetType, kGetTensorElementType)(info, &type), why, whyLength)
        && ok(s, FN(s, FnGetSize, kGetTensorShapeElementCount)(info, &count), why, whyLength)
        && ok(s, FN(s, FnGetSize, kGetDimensionsCount)(info, &n), why, whyLength)) {
        int64_t d[8] = {0};
        if (type != 1) say(why, whyLength, "the model's answer is not plain numbers", NULL);
        else if (n > 8) say(why, whyLength, "the model's answer has too many dimensions", NULL);
        else if (ok(s, FN(s, FnGetDims, kGetDimensions)(info, d, n), why, whyLength)
                 && ok(s, FN(s, FnGetData, kGetTensorMutableData)(out, &data), why, whyLength)) {
            if (dims) for (size_t i = 0; i < n; i++) dims[i] = d[i];
            if (dimCount) *dimCount = (int)n;
            size_t copy = count < (size_t)(room > 0 ? room : 0) ? count : (size_t)(room > 0 ? room : 0);
            if (output && copy) memcpy(output, data, copy * sizeof(float));
            result = (long)count;
        }
    }
    if (info) FN(s, FnRelease, kReleaseTensorTypeAndShapeInfo)(info);
    if (out) FN(s, FnRelease, kReleaseValue)(out);
    if (in) FN(s, FnRelease, kReleaseValue)(in);
    return result;
}

void camort_close(CamOrt *s) {
    if (!s) return;
    if (s->api) {
        OrtStatus *st;
        if (s->inName && s->allocator && (st = FN(s, FnFree, kAllocatorFree)(s->allocator, s->inName))) FN(s, FnRelease, kReleaseStatus)(st);
        if (s->outName && s->allocator && (st = FN(s, FnFree, kAllocatorFree)(s->allocator, s->outName))) FN(s, FnRelease, kReleaseStatus)(st);
        if (s->session) FN(s, FnRelease, kReleaseSession)(s->session);
        if (s->memory) FN(s, FnRelease, kReleaseMemoryInfo)(s->memory);
        if (s->env) FN(s, FnRelease, kReleaseEnv)(s->env);
    }
    free(s);
}
