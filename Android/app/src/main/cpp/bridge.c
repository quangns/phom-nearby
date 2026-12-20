#include <jni.h>
#include <stdint.h>
#include <stdlib.h>
typedef void (*callback_t)(void*, int32_t, int32_t, const uint8_t*, int32_t, const uint8_t*, int32_t);
extern void *phom_create(const uint8_t*,int32_t,void*,callback_t);
extern void phom_start(void*);
extern void phom_tick(void*);
extern void phom_event(void*,int32_t,int32_t,const uint8_t*,int32_t,const uint8_t*,int32_t);
extern void phom_command(void*,const uint8_t*,int32_t);
extern void phom_destroy(void*);
typedef struct { JavaVM *vm; jobject owner; jmethodID method; void *core; } Handle;
static void emit(void *context, int32_t kind, int32_t event, const uint8_t *id, int32_t idlen,
                 const uint8_t *data, int32_t len) {
    Handle *h=context; JNIEnv *env=NULL;
    if ((*h->vm)->GetEnv(h->vm,(void**)&env,JNI_VERSION_1_6)!=JNI_OK) return;
    jbyteArray a=(*env)->NewByteArray(env,idlen), b=(*env)->NewByteArray(env,len);
    if (idlen) (*env)->SetByteArrayRegion(env,a,0,idlen,(const jbyte*)id);
    if (len) (*env)->SetByteArrayRegion(env,b,0,len,(const jbyte*)data);
    (*env)->CallVoidMethod(env,h->owner,h->method,kind,event,a,b);
    (*env)->DeleteLocalRef(env,a); (*env)->DeleteLocalRef(env,b);
}
#define JNI_FN(name) Java_vn_phomnearby_mobile_NativeSession_##name
JNIEXPORT jlong JNICALL JNI_FN(create)(JNIEnv *env,jobject owner,jbyteArray config) {
    Handle *h=calloc(1,sizeof(*h)); if(!h) return 0;
    (*env)->GetJavaVM(env,&h->vm); h->owner=(*env)->NewGlobalRef(env,owner);
    jclass cls=(*env)->GetObjectClass(env,owner); h->method=(*env)->GetMethodID(env,cls,"onNative","(II[B[B)V");
    (*env)->DeleteLocalRef(env,cls);
    if(!h->method) { (*env)->DeleteGlobalRef(env,h->owner); free(h); return 0; }
    jbyte *b=(*env)->GetByteArrayElements(env,config,NULL);
    h->core=phom_create((const uint8_t*)b,(*env)->GetArrayLength(env,config),h,emit);
    (*env)->ReleaseByteArrayElements(env,config,b,JNI_ABORT);
    if(!h->core) { (*env)->DeleteGlobalRef(env,h->owner); free(h); return 0; }
    return (jlong)(intptr_t)h;
}
static Handle *handle(jlong n) { return (Handle*)(intptr_t)n; }
JNIEXPORT void JNICALL JNI_FN(start)(JNIEnv *env,jobject obj,jlong n) { if(n) phom_start(handle(n)->core); }
JNIEXPORT void JNICALL JNI_FN(tick)(JNIEnv *env,jobject obj,jlong n) { if(n) phom_tick(handle(n)->core); }
JNIEXPORT void JNICALL JNI_FN(command)(JNIEnv *env,jobject obj,jlong n,jbyteArray data) {
    if(!n) return; jbyte *b=(*env)->GetByteArrayElements(env,data,NULL);
    phom_command(handle(n)->core,(const uint8_t*)b,(*env)->GetArrayLength(env,data));
    (*env)->ReleaseByteArrayElements(env,data,b,JNI_ABORT);
}
JNIEXPORT void JNICALL JNI_FN(event)(JNIEnv *env,jobject obj,jlong n,jint kind,jint op,jbyteArray id,jbyteArray data) {
    if(!n) return; jbyte *a=(*env)->GetByteArrayElements(env,id,NULL), *b=(*env)->GetByteArrayElements(env,data,NULL);
    phom_event(handle(n)->core,kind,op,(const uint8_t*)a,(*env)->GetArrayLength(env,id),(const uint8_t*)b,(*env)->GetArrayLength(env,data));
    (*env)->ReleaseByteArrayElements(env,id,a,JNI_ABORT); (*env)->ReleaseByteArrayElements(env,data,b,JNI_ABORT);
}
JNIEXPORT void JNICALL JNI_FN(destroy)(JNIEnv *env,jobject obj,jlong n) {
    if(!n) return; Handle *h=handle(n); phom_destroy(h->core);
    (*env)->DeleteGlobalRef(env,h->owner); free(h);
}
