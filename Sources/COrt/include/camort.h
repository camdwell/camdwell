// A thin way into ONNX Runtime (MIT licence, https://onnxruntime.ai), the library that runs the detection model.
//
// The library is not linked when Camdwell is built: it is opened while the server runs (dlopen), so the server is
// still one file and starts without it. Only what is needed is here: open a library and a model, run one picture,
// copy the answer out, close.
#ifndef CAMORT_H
#define CAMORT_H

#ifdef __cplusplus
extern "C" {
#endif

typedef struct CamOrt CamOrt;

/// Opens the library at `library` and the model at `model`, to be run on `threads` threads. NULL when that cannot
/// be done; `why` (of `whyLength` bytes) then says what went wrong, in the library's own words.
CamOrt *camort_open(const char *library, const char *model, int threads, char *why, int whyLength);

/// The version the library says it is, e.g. "1.31.1".
const char *camort_version(const CamOrt *s);

/// The size of the picture the model says it takes: 1 with `height` and `width` filled in when it names both as
/// fixed numbers (1 x 3 x H x W), 0 when it does not say (a model that takes any size) or cannot be asked,
/// -1 when it names something else (not four numbers, not 3 colours, or absurdly large).
int camort_input_size(const CamOrt *s, int *height, int *width);

/// Runs the model once on `input`: 3 * height * width numbers, one colour plane after another (1 x 3 x H x W).
/// The model's first answer is copied to `output`, at most `room` numbers. Returns how many numbers the answer
/// has (it may be more than `room`), or -1 with a reason in `why`. `dims` (room for 8) gets the answer's shape
/// and `dimCount` how many of them there are.
long camort_run(CamOrt *s, const float *input, int height, int width, float *output, long room,
                long long *dims, int *dimCount, char *why, int whyLength);

/// Lets the model go. The library itself stays loaded: taking it out of a running program is asking for trouble.
void camort_close(CamOrt *s);

#ifdef __cplusplus
}
#endif
#endif
