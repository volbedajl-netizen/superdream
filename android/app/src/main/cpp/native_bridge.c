#include <jni.h>
#include <stdlib.h>
#include "GameDriver.h"

#define JNI_METHOD(name) Java_org_personal_gameconsole_android_NativeBridge_##name

JNIEXPORT jboolean JNICALL JNI_METHOD(recognizes)(JNIEnv *env, jclass cls, jstring path) {
    const char *p = (*env)->GetStringUTFChars(env, path, NULL);
    if (!p) return JNI_FALSE;
    bool result = gameRecognizes(p);
    (*env)->ReleaseStringUTFChars(env, path, p);
    return result;
}
JNIEXPORT jint JNICALL JNI_METHOD(boot)(JNIEnv *env, jclass cls, jstring rom, jstring save) {
    const char *r = (*env)->GetStringUTFChars(env, rom, NULL);
    if (!r) return 0;
    const char *s = (*env)->GetStringUTFChars(env, save, NULL);
    int size = s ? gameBoot(r, s) : 0;
    if (s) (*env)->ReleaseStringUTFChars(env, save, s);
    (*env)->ReleaseStringUTFChars(env, rom, r);
    return size;
}
JNIEXPORT void JNICALL JNI_METHOD(close)(JNIEnv *env, jclass cls) { gameClose(); }
JNIEXPORT jint JNICALL JNI_METHOD(width)(JNIEnv *env, jclass cls) { return core ? gameWidth() : 0; }
JNIEXPORT jint JNICALL JNI_METHOD(height)(JNIEnv *env, jclass cls) { return core ? gameHeight() : 0; }
JNIEXPORT jdouble JNICALL JNI_METHOD(rate)(JNIEnv *env, jclass cls) { return core ? gameRate() : 60; }
JNIEXPORT jlong JNICALL JNI_METHOD(frame)(JNIEnv *env, jclass cls, jint held, jint taps, jint count, jintArray pixels) {
    if (!core || !pixels || count < 1 || count > 8) return -1;
    size_t n = (size_t)gameWidth() * gameHeight();
    if (!n || n > 256u*224u || (*env)->GetArrayLength(env, pixels) != (jsize)n) return -1;
    for (int i=0; i<count; i++) gameStep(held | (i==0 ? taps : 0));
    const uint32_t *video = gameVideo();
    jint *out = (*env)->GetIntArrayElements(env, pixels, NULL);
    if (!out) return -1;
    // mGBA RGBA8 little-endian -> Android's packed ARGB_8888 integer.
    for (size_t i=0; i<n; i++) {
        uint32_t p = video[i];
        out[i] = (jint)(0xff000000u | ((p & 0xffu) << 16) | (p & 0xff00u) | ((p >> 16) & 0xffu));
    }
    (*env)->ReleaseIntArrayElements(env, pixels, out, 0);
    return (jlong)core->frameCounter(core);
}
static jbyteArray copy_bytes(JNIEnv *env, const void *bytes, size_t size) {
    if (!bytes || !size || size > 32u*1024u*1024u) return NULL;
    jbyteArray out = (*env)->NewByteArray(env, (jsize)size);
    if (out) (*env)->SetByteArrayRegion(env, out, 0, (jsize)size, (const jbyte *)bytes);
    return out;
}
JNIEXPORT jbyteArray JNICALL JNI_METHOD(saveState)(JNIEnv *env, jclass cls) {
    if (!core) return NULL;
    size_t size = core->stateSize(core);
    if (!size || size > 32u*1024u*1024u) return NULL;
    void *data = malloc(size);
    jbyteArray out = data && gameSave(data) ? copy_bytes(env, data, size) : NULL;
    free(data);
    return out;
}
JNIEXPORT jboolean JNICALL JNI_METHOD(restoreState)(JNIEnv *env, jclass cls, jbyteArray state) {
    if (!core || !state) return JNI_FALSE;
    jsize size = (*env)->GetArrayLength(env, state);
    if ((size_t)size != core->stateSize(core)) return JNI_FALSE;
    jbyte *data = (*env)->GetByteArrayElements(env, state, NULL);
    if (!data) return JNI_FALSE;
    bool ok = gameRestore(data, (size_t)size);
    (*env)->ReleaseByteArrayElements(env, state, data, JNI_ABORT);
    return ok;
}
JNIEXPORT jbyteArray JNICALL JNI_METHOD(batterySave)(JNIEnv *env, jclass cls) {
    if (!core || !core->savedataClone) return NULL;
    void *data = NULL;
    size_t length = core->savedataClone(core, &data);
    jbyteArray result = copy_bytes(env, data, length);
    free(data);
    return result;
}
JNIEXPORT jboolean JNICALL JNI_METHOD(setCheats)(JNIEnv *env, jclass cls, jstring codes, jint format) {
    const char *c = (*env)->GetStringUTFChars(env, codes, NULL);
    if (!c) return JNI_FALSE;
    bool ok = gameSetCheats(c, format);
    (*env)->ReleaseStringUTFChars(env, codes, c);
    return ok;
}
JNIEXPORT void JNICALL JNI_METHOD(audio)(JNIEnv *env, jclass cls, jshortArray samples) {
    // Audio worker only: no access to the emulation core, only the shared PCM ring.
    if (!samples) return;
    jsize count = (*env)->GetArrayLength(env, samples);
    if (count <= 0 || count > 2048 || count % 2) return;
    float left[1024], right[1024];
    gameAudio(left, right, (uint32_t)count/2);
    jshort interleaved[2048];
    for (int i=0; i<count/2; i++) {
        interleaved[2*i] = (jshort)(left[i]*32767.f);
        interleaved[2*i+1] = (jshort)(right[i]*32767.f);
    }
    (*env)->SetShortArrayRegion(env, samples, 0, count, interleaved);
}
JNIEXPORT void JNICALL JNI_METHOD(clearAudio)(JNIEnv *env, jclass cls) { gameClearAudio(); }
