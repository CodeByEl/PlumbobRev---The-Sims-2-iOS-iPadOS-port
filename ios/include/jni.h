#ifndef S2_IOS_JNI_H
#define S2_IOS_JNI_H
#include <stdint.h>
typedef void *jobject;
typedef void *jclass;
typedef void *jstring;
typedef uint8_t jboolean;
typedef int32_t jint;
typedef int64_t jlong;
struct JNINativeInterface_;
typedef const struct JNINativeInterface_ *JNIEnv;
struct JNINativeInterface_ {
    const char *(*GetStringUTFChars)(JNIEnv *env, jstring str, jboolean *isCopy);
    void (*ReleaseStringUTFChars)(JNIEnv *env, jstring str, const char *chars);
};
#define JNIEXPORT
#define JNICALL
#define JNI_FALSE 0
#define JNI_TRUE 1
#endif
