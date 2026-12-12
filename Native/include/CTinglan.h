#ifndef TL_CORE_H
#define TL_CORE_H
#include <stddef.h>
#include <stdint.h>
#ifdef __cplusplus
extern "C" {
#endif

// C boundary. Each instance has one serial owner. No sample buffer escapes a call.
typedef struct TLDetector TLDetector;
typedef struct TLRecognizer TLRecognizer;
typedef struct TLTranslator TLTranslator;
typedef struct TLRing TLRing;
typedef struct {
    int32_t language;       // 3 Mandarin, 4 English, 11 Japanese, 100 manual Tagalog, 0 other
    float languageScore;    // model posterior, not a calibrated accuracy
    float tokenScore;
    float weakestScore;
    int32_t event;          // original SenseVoice token
    int32_t tokenCount;
} TLResult;
TLDetector *tl_detector_open(const char *directory);
float tl_detect(TLDetector *, const float *samples512);
void tl_detector_reset(TLDetector *);
void tl_detector_close(TLDetector *);

TLRecognizer *tl_recognizer_open(const char *directory, int32_t withTagalog);
const char *tl_recognize(TLRecognizer *, const float *, int32_t count, int32_t language, TLResult *);
int32_t tl_segments(TLRecognizer *, const float *, int32_t count, int32_t *classes, int32_t capacity);
int32_t tl_embedding(TLRecognizer *, const float *, int32_t count, float *output192);
void tl_recognizer_close(TLRecognizer *);

TLTranslator *tl_translator_open(const char *directory, int32_t source, int32_t target, int32_t vocabulary);
int32_t tl_translate(TLTranslator *, const int64_t *input, int32_t count,
                     int64_t *output, int32_t capacity, int32_t beam,
                     float *meanLogProbability, int32_t *complete);
int32_t tl_is_optimized(TLTranslator *);
void tl_translator_close(TLTranslator *);
const char *tl_runtime_version(void);
int32_t tl_sha256(const char *path, uint8_t *digest32);

// Preallocated SPSC queue. The producer only copies floats and updates atomics.
TLRing *tl_ring_open(int32_t channels, int32_t capacityFrames);
int32_t tl_ring_push(TLRing *, const float *const *planes, int32_t channels, int32_t frames, int32_t stride);
int32_t tl_ring_pop(TLRing *, float *planar, int32_t maximumFrames);
uint64_t tl_ring_lost(TLRing *);
void tl_ring_close(TLRing *);
#ifdef __cplusplus
}
#endif
#endif
