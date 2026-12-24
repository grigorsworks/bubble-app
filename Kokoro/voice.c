// Runs the Kokoro voice model with ONNX Runtime. Plain C, so the same file works on Mac, Windows and Linux.
#include "onnxruntime_c_api.h"
#include <stdlib.h>
#include <string.h>

typedef struct { const OrtApi *api; OrtEnv *env; OrtSession *session; OrtMemoryInfo *memory; } Voice;

static int bad(const OrtApi *api, OrtStatus *status) {
    if (!status) return 0;
    api->ReleaseStatus(status);
    return 1;
}

void bubble_voice_close(void *handle) {
    Voice *v = handle;
    if (!v) return;
    if (v->memory) v->api->ReleaseMemoryInfo(v->memory);
    if (v->session) v->api->ReleaseSession(v->session);
    if (v->env) v->api->ReleaseEnv(v->env);
    free(v);
}

void *bubble_voice_open(const void *model, size_t size, int threads) {
    const OrtApi *api = OrtGetApiBase()->GetApi(ORT_API_VERSION);
    if (!api) return NULL;
    Voice *v = calloc(1, sizeof *v);
    if (!v) return NULL;
    v->api = api;
    OrtSessionOptions *options = NULL;
    int failed = bad(api, api->CreateEnv(ORT_LOGGING_LEVEL_FATAL, "bubble", &v->env))
        || bad(api, api->DisableTelemetryEvents(v->env))
        || bad(api, api->CreateSessionOptions(&options))
        || bad(api, api->SetIntraOpNumThreads(options, threads))
        // Threads sleep between sentences instead of spinning.
        || bad(api, api->AddSessionConfigEntry(options, "session.intra_op.allow_spinning", "0"))
        || bad(api, api->CreateSessionFromArray(v->env, model, size, options, &v->session))
        || bad(api, api->CreateCpuMemoryInfo(OrtArenaAllocator, OrtMemTypeDefault, &v->memory));
    if (options) api->ReleaseSessionOptions(options);
    if (failed) { bubble_voice_close(v); return NULL; }
    return v;
}

/// Sound for one sentence, 24000 samples a second. Free it with bubble_voice_free. NULL if it didn't work.
float *bubble_voice_say(void *handle, const int64_t *ids, size_t count, const float *style, float speed, size_t *samples) {
    Voice *v = handle;
    const OrtApi *api = v->api;
    OrtValue *in[3] = {0}, *out = NULL;
    OrtTensorTypeAndShapeInfo *info = NULL;
    const char *inputs[] = {"tokens", "style", "speed"}, *outputs[] = {"audio"};
    int64_t a[] = {1, (int64_t)count}, b[] = {1, 256}, c[] = {1};
    float *data = NULL, *copy = NULL;
    size_t n = 0;
    if (!bad(api, api->CreateTensorWithDataAsOrtValue(v->memory, (void *)ids, count * sizeof *ids, a, 2, ONNX_TENSOR_ELEMENT_DATA_TYPE_INT64, &in[0]))
        && !bad(api, api->CreateTensorWithDataAsOrtValue(v->memory, (void *)style, 256 * sizeof *style, b, 2, ONNX_TENSOR_ELEMENT_DATA_TYPE_FLOAT, &in[1]))
        && !bad(api, api->CreateTensorWithDataAsOrtValue(v->memory, &speed, sizeof speed, c, 1, ONNX_TENSOR_ELEMENT_DATA_TYPE_FLOAT, &in[2]))
        && !bad(api, api->Run(v->session, NULL, inputs, (const OrtValue *const *)in, 3, outputs, 1, &out))
        && !bad(api, api->GetTensorTypeAndShape(out, &info))
        && !bad(api, api->GetTensorShapeElementCount(info, &n))
        && !bad(api, api->GetTensorMutableData(out, (void **)&data)) && n > 0
        && (copy = malloc(n * sizeof *copy))) {
        memcpy(copy, data, n * sizeof *copy);
        *samples = n;
    }
    if (info) api->ReleaseTensorTypeAndShapeInfo(info);
    if (out) api->ReleaseValue(out);
    for (int i = 0; i < 3; i++) if (in[i]) api->ReleaseValue(in[i]);
    return copy;
}

void bubble_voice_free(float *samples) { free(samples); }
