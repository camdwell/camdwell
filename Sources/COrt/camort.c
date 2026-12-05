// See include/camort.h.
//
// ONNX Runtime's C interface is one table of functions (`OrtApi`), reached through the one exported name
// `OrtGetApiBase`. The table only ever grows at its end: a function keeps its place for good, which is what lets a
// program built against one version run with a later library.
//
// The table is taken from the library's own header, onnxruntime/onnxruntime_c_api.h, copied unchanged from
// Microsoft's NuGet package Microsoft.ML.OnnxRuntime 1.31.1 (build/native/include), with the package's LICENSE
// (MIT) and ThirdPartyNotices.txt beside it. Nothing of the library itself is linked: only the header's names
// and types are used.
//
// Every function used here has been in the table since its first version, so that is the version asked for:
// ONNX Runtime 1.31 and every later one gives it, and nothing newer is needed.
#include "camort.h"
#include "onnxruntime/onnxruntime_c_api.h"
#include <dlfcn.h>
#include <stdio.h>

#define CAMORT_API_VERSION 1

struct CamOrt {
    const OrtApi *api;
    OrtEnv *env;
    OrtSession *session;
    OrtMemoryInfo *memory;
    OrtAllocator *allocator;
    char *inName, *outName;
    char version[32];
};

/// 1 when all is well. Otherwise the reason is copied to `why`, the status is let go, and 0 is returned.
static int ok(const CamOrt *s, OrtStatus *st, char *why, int whyLength) {
    if (!st) return 1;
    if (why && whyLength > 0) snprintf(why, (size_t)whyLength, "%s", s->api->GetErrorMessage(st));
    s->api->ReleaseStatus(st);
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
    s->api = base()->GetApi(CAMORT_API_VERSION);
    if (!s->api) { say(why, whyLength, "the library does not offer the interface that is needed, version ", s->version); free(s); return NULL; }
    OrtSessionOptions *options = NULL;
    int good = ok(s, s->api->CreateEnv(ORT_LOGGING_LEVEL_ERROR, "camdwell", &s->env), why, whyLength)
        && ok(s, s->api->CreateSessionOptions(&options), why, whyLength)
        && ok(s, s->api->SetIntraOpNumThreads(options, threads > 0 ? threads : 1), why, whyLength)
        && ok(s, s->api->SetInterOpNumThreads(options, 1), why, whyLength)
        && ok(s, s->api->CreateSession(s->env, model, options, &s->session), why, whyLength)
        && ok(s, s->api->CreateCpuMemoryInfo(OrtArenaAllocator, OrtMemTypeDefault, &s->memory), why, whyLength)
        && ok(s, s->api->GetAllocatorWithDefaultOptions(&s->allocator), why, whyLength)
        && ok(s, s->api->SessionGetInputName(s->session, 0, s->allocator, &s->inName), why, whyLength)
        && ok(s, s->api->SessionGetOutputName(s->session, 0, s->allocator, &s->outName), why, whyLength);
    if (options) s->api->ReleaseSessionOptions(options);
    if (!good) { camort_close(s); return NULL; }
    return s;
}

const char *camort_version(const CamOrt *s) { return s ? s->version : ""; }

int camort_input_size(const CamOrt *s, int *height, int *width) {
    if (!s || !s->session || !height || !width) return 0;
    OrtTypeInfo *type = NULL;
    const OrtTensorTypeAndShapeInfo *info = NULL;     // belongs to `type`: not let go on its own
    size_t n = 0;
    int64_t d[4] = {0};
    int found = 0;
    if (ok(s, s->api->SessionGetInputTypeInfo(s->session, 0, &type), NULL, 0)
        && ok(s, s->api->CastTypeInfoToTensorInfo(type, &info), NULL, 0) && info
        && ok(s, s->api->GetDimensionsCount(info, &n), NULL, 0)) {
        // a size left open (0 or less) is "does not say"; anything fixed that is not 3 colours by a height and a
        // width is a model this detector cannot feed, and is said so here and not at every look
        if (n != 4 || !ok(s, s->api->GetDimensions(info, d, 4), NULL, 0)) found = -1;
        else if ((d[1] > 0 && d[1] != 3) || d[2] > 1 << 20 || d[3] > 1 << 20) found = -1;
        else if (d[2] > 0 && d[3] > 0) { *height = (int)d[2]; *width = (int)d[3]; found = 1; }
    }
    if (type) s->api->ReleaseTypeInfo(type);
    return found;
}

long camort_run(CamOrt *s, const float *input, int height, int width, float *output, long room,
                long long *dims, int *dimCount, char *why, int whyLength) {
    if (!s || !s->session || height <= 0 || width <= 0) { say(why, whyLength, "the model is not open", NULL); return -1; }
    const int64_t shape[4] = {1, 3, height, width};
    OrtValue *in = NULL, *out = NULL;
    OrtTensorTypeAndShapeInfo *info = NULL;
    void *data = NULL;
    size_t count = 0, n = 0;
    ONNXTensorElementDataType type = ONNX_TENSOR_ELEMENT_DATA_TYPE_UNDEFINED;
    long result = -1;
    const char *const inNames[1] = {s->inName}, *const outNames[1] = {s->outName};
    // the input is only read; the library's interface is not marked so
    if (ok(s, s->api->CreateTensorWithDataAsOrtValue(s->memory, (void *)input, (size_t)3 * (size_t)height * (size_t)width * sizeof(float),
                                                                     shape, 4, ONNX_TENSOR_ELEMENT_DATA_TYPE_FLOAT, &in), why, whyLength)
        && ok(s, s->api->Run(s->session, NULL, inNames, (const OrtValue *const *)&in, 1, outNames, 1, &out), why, whyLength)
        && ok(s, s->api->GetTensorTypeAndShape(out, &info), why, whyLength)
        && ok(s, s->api->GetTensorElementType(info, &type), why, whyLength)
        && ok(s, s->api->GetTensorShapeElementCount(info, &count), why, whyLength)
        && ok(s, s->api->GetDimensionsCount(info, &n), why, whyLength)) {
        int64_t d[8] = {0};
        if (type != ONNX_TENSOR_ELEMENT_DATA_TYPE_FLOAT) say(why, whyLength, "the model's answer is not plain numbers", NULL);
        else if (n > 8) say(why, whyLength, "the model's answer has too many dimensions", NULL);
        else if (ok(s, s->api->GetDimensions(info, d, n), why, whyLength)
                 && ok(s, s->api->GetTensorMutableData(out, &data), why, whyLength)) {
            if (dims) for (size_t i = 0; i < n; i++) dims[i] = d[i];
            if (dimCount) *dimCount = (int)n;
            size_t copy = count < (size_t)(room > 0 ? room : 0) ? count : (size_t)(room > 0 ? room : 0);
            if (output && copy) memcpy(output, data, copy * sizeof(float));
            result = (long)count;
        }
    }
    if (info) s->api->ReleaseTensorTypeAndShapeInfo(info);
    if (out) s->api->ReleaseValue(out);
    if (in) s->api->ReleaseValue(in);
    return result;
}

void camort_close(CamOrt *s) {
    if (!s) return;
    if (s->api) {
        OrtStatus *st;
        if (s->inName && s->allocator && (st = s->api->AllocatorFree(s->allocator, s->inName))) s->api->ReleaseStatus(st);
        if (s->outName && s->allocator && (st = s->api->AllocatorFree(s->allocator, s->outName))) s->api->ReleaseStatus(st);
        if (s->session) s->api->ReleaseSession(s->session);
        if (s->memory) s->api->ReleaseMemoryInfo(s->memory);
        if (s->env) s->api->ReleaseEnv(s->env);
    }
    free(s);
}
