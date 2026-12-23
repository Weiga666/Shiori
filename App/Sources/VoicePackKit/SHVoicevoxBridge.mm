#import "SHVoicevoxBridge.h"
#include <cmath>
#include <cstdio>
#include <cstring>
#include <mutex>
#include <string>

#if __has_include(<voicevox_core/voicevox_core.h>)
#import <voicevox_core/voicevox_core.h>
#define SH_HAS_VOICEVOX_CORE 1
#else
#define SH_HAS_VOICEVOX_CORE 0
#endif

static NSString * const SHVoicevoxErrorDomain = @"com.personal.shiori.voicevox";

#if SH_HAS_VOICEVOX_CORE
static NSError *SHMakeVoicevoxError(VoicevoxResultCode code, NSString *context) {
    const char *msg = voicevox_error_result_to_message(code);
    NSString *detail = msg ? [NSString stringWithUTF8String:msg] : @"Unknown VOICEVOX error";
    NSString *full = [NSString stringWithFormat:@"%@: %@ (code %d)", context, detail, (int)code];
    return [NSError errorWithDomain:SHVoicevoxErrorDomain
                               code:(NSInteger)code
                           userInfo:@{ NSLocalizedDescriptionKey: full }];
}

static NSString *SHFormatUuid16Hex(const uint8_t uuid[16]) {
    NSMutableString *hex = [NSMutableString stringWithCapacity:32];
    for (int i = 0; i < 16; ++i) {
        [hex appendFormat:@"%02x", uuid[i]];
    }
    return [hex copy];
}

static BOOL SHParseUuid16Hex(NSString *hex, uint8_t outUuid[16]) {
    if (hex.length != 32) { return NO; }
    const char *cstr = hex.UTF8String;
    if (!cstr) { return NO; }
    for (int i = 0; i < 16; ++i) {
        unsigned int byteVal = 0;
        char pair[3] = { cstr[i * 2], cstr[i * 2 + 1], '\0' };
        if (sscanf(pair, "%02x", &byteVal) != 1) { return NO; }
        outUuid[i] = (uint8_t)byteVal;
    }
    return YES;
}
#endif

@implementation SHVoicevoxBridge {
    std::mutex _mutex;
#if SH_HAS_VOICEVOX_CORE
    const struct VoicevoxOnnxruntime *_ort;
    struct VoicevoxSynthesizer *_synthesizer;
#endif
    NSString *_loadedDictPath;
}

+ (BOOL)isRuntimeAvailable {
#if SH_HAS_VOICEVOX_CORE
    return YES;
#else
    return NO;
#endif
}

+ (NSString *)coreVersionString {
#if SH_HAS_VOICEVOX_CORE
    const char *ver = voicevox_get_version();
    return ver ? [NSString stringWithUTF8String:ver] : @"0.17.1";
#else
    return @"unavailable";
#endif
}

+ (instancetype)sharedBridge {
    static SHVoicevoxBridge *instance = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        instance = [[SHVoicevoxBridge alloc] init];
    });
    return instance;
}

- (void)dealloc {
#if SH_HAS_VOICEVOX_CORE
    std::lock_guard<std::mutex> lock(_mutex);
    if (_synthesizer != nullptr) {
        voicevox_synthesizer_delete(_synthesizer);
        _synthesizer = nullptr;
    }
#endif
}

- (BOOL)initializeWithOpenJtalkDictPath:(NSString *)dictPath
                             cpuThreads:(uint16_t)cpuThreads
                                  error:(NSError * _Nullable * _Nullable)error {
#if SH_HAS_VOICEVOX_CORE
    std::lock_guard<std::mutex> lock(_mutex);
    if (_synthesizer != nullptr && [_loadedDictPath isEqualToString:dictPath]) {
        return YES;
    }

    if (_ort == nullptr) {
        const struct VoicevoxOnnxruntime *ortPtr = nullptr;
        VoicevoxResultCode rc = voicevox_onnxruntime_init_once(&ortPtr);
        if (rc != VOICEVOX_RESULT_OK || ortPtr == nullptr) {
            if (error) { *error = SHMakeVoicevoxError(rc, @"ONNX Runtime init failed"); }
            return NO;
        }
        _ort = ortPtr;
    }

    struct OpenJtalkRc *openJtalk = nullptr;
    VoicevoxResultCode ojRc = voicevox_open_jtalk_rc_new(dictPath.fileSystemRepresentation, &openJtalk);
    if (ojRc != VOICEVOX_RESULT_OK || openJtalk == nullptr) {
        if (error) { *error = SHMakeVoicevoxError(ojRc, @"OpenJTalk dict load failed"); }
        return NO;
    }

    struct VoicevoxInitializeOptions initOpts = voicevox_make_default_initialize_options();
    initOpts.acceleration_mode = VOICEVOX_ACCELERATION_MODE_AUTO;
    initOpts.cpu_num_threads = cpuThreads;

    struct VoicevoxSynthesizer *newSynth = nullptr;
    VoicevoxResultCode synthRc = voicevox_synthesizer_new(_ort, openJtalk, initOpts, &newSynth);
    voicevox_open_jtalk_rc_delete(openJtalk);

    if (synthRc != VOICEVOX_RESULT_OK || newSynth == nullptr) {
        if (error) { *error = SHMakeVoicevoxError(synthRc, @"Synthesizer init failed"); }
        return NO;
    }

    if (_synthesizer != nullptr) {
        voicevox_synthesizer_delete(_synthesizer);
    }
    _synthesizer = newSynth;
    _loadedDictPath = [dictPath copy];
    return YES;
#else
    if (error) {
        *error = [NSError errorWithDomain:SHVoicevoxErrorDomain
                                     code:-1
                                 userInfo:@{ NSLocalizedDescriptionKey: @"VOICEVOX Core XCFramework is not linked in this build." }];
    }
    return NO;
#endif
}

- (nullable NSDictionary<NSString *, NSString *> *)inspectVvmAtPath:(NSString *)vvmPath
                                                              error:(NSError * _Nullable * _Nullable)error {
#if SH_HAS_VOICEVOX_CORE
    std::lock_guard<std::mutex> lock(_mutex);
    struct VoicevoxVoiceModelFile *modelFile = nullptr;
    VoicevoxResultCode openRc = voicevox_voice_model_file_open(vvmPath.fileSystemRepresentation, &modelFile);
    if (openRc != VOICEVOX_RESULT_OK || modelFile == nullptr) {
        if (error) { *error = SHMakeVoicevoxError(openRc, @"Failed to open VVM"); }
        return nil;
    }

    uint8_t uuidBytes[16] = {0};
    voicevox_voice_model_file_id(modelFile, &uuidBytes);
    NSString *uuidHex = SHFormatUuid16Hex(uuidBytes);

    char *metasC = voicevox_voice_model_file_create_metas_json(modelFile);
    NSString *metasJson = metasC ? [NSString stringWithUTF8String:metasC] : @"[]";
    if (metasC != nullptr) {
        voicevox_string_free(metasC);
    }
    voicevox_voice_model_file_delete(modelFile);

    return @{
        @"modelIdHex": uuidHex ?: @"",
        @"metasJson": metasJson ?: @"[]"
    };
#else
    if (error) {
        *error = [NSError errorWithDomain:SHVoicevoxErrorDomain
                                     code:-1
                                 userInfo:@{ NSLocalizedDescriptionKey: @"VOICEVOX Core XCFramework is not linked." }];
    }
    return nil;
#endif
}

- (nullable NSString *)loadVvmAtPath:(NSString *)vvmPath
                               error:(NSError * _Nullable * _Nullable)error {
#if SH_HAS_VOICEVOX_CORE
    std::lock_guard<std::mutex> lock(_mutex);
    if (_synthesizer == nullptr) {
        if (error) {
            *error = [NSError errorWithDomain:SHVoicevoxErrorDomain
                                         code:-2
                                     userInfo:@{ NSLocalizedDescriptionKey: @"VOICEVOX synthesizer is not initialized." }];
        }
        return nil;
    }

    struct VoicevoxVoiceModelFile *modelFile = nullptr;
    VoicevoxResultCode openRc = voicevox_voice_model_file_open(vvmPath.fileSystemRepresentation, &modelFile);
    if (openRc != VOICEVOX_RESULT_OK || modelFile == nullptr) {
        if (error) { *error = SHMakeVoicevoxError(openRc, @"Failed to open VVM"); }
        return nil;
    }

    uint8_t uuidBytes[16] = {0};
    voicevox_voice_model_file_id(modelFile, &uuidBytes);
    NSString *uuidHex = SHFormatUuid16Hex(uuidBytes);

    struct VoicevoxLoadVoiceModelOptions loadOpts = voicevox_make_default_load_voice_model_options();
    loadOpts.on_existing = VOICEVOX_ON_EXISTING_VOICE_MODEL_ID_SKIP;

    VoicevoxResultCode loadRc = voicevox_synthesizer_load_voice_model(_synthesizer, modelFile, loadOpts);
    voicevox_voice_model_file_delete(modelFile);

    if (loadRc != VOICEVOX_RESULT_OK) {
        if (error) { *error = SHMakeVoicevoxError(loadRc, @"Failed to load VVM model weights"); }
        return nil;
    }
    return uuidHex;
#else
    if (error) {
        *error = [NSError errorWithDomain:SHVoicevoxErrorDomain
                                     code:-1
                                 userInfo:@{ NSLocalizedDescriptionKey: @"VOICEVOX Core XCFramework is not linked." }];
    }
    return nil;
#endif
}

- (BOOL)unloadVvmWithIdHex:(NSString *)modelIdHex
                     error:(NSError * _Nullable * _Nullable)error {
#if SH_HAS_VOICEVOX_CORE
    std::lock_guard<std::mutex> lock(_mutex);
    if (_synthesizer == nullptr) { return YES; }
    uint8_t uuidBytes[16] = {0};
    if (!SHParseUuid16Hex(modelIdHex, uuidBytes)) { return YES; }
    if (!voicevox_synthesizer_is_loaded_voice_model(_synthesizer, (VoicevoxVoiceModelId)&uuidBytes)) {
        return YES;
    }
    VoicevoxResultCode rc = voicevox_synthesizer_unload_voice_model(_synthesizer, (VoicevoxVoiceModelId)&uuidBytes);
    if (rc != VOICEVOX_RESULT_OK) {
        if (error) { *error = SHMakeVoicevoxError(rc, @"Failed to unload VVM"); }
        return NO;
    }
    return YES;
#else
    return YES;
#endif
}

- (nullable NSData *)synthesizeText:(NSString *)text
                            styleId:(uint32_t)styleId
                         speedScale:(double)speedScale
                              error:(NSError * _Nullable * _Nullable)error {
#if SH_HAS_VOICEVOX_CORE
    std::lock_guard<std::mutex> lock(_mutex);
    if (_synthesizer == nullptr) {
        if (error) {
            *error = [NSError errorWithDomain:SHVoicevoxErrorDomain
                                         code:-2
                                     userInfo:@{ NSLocalizedDescriptionKey: @"VOICEVOX synthesizer is not initialized." }];
        }
        return nil;
    }

    const char *utf8Text = text.UTF8String;
    if (!utf8Text || utf8Text[0] == '\0') {
        return nil;
    }

    uintptr_t wavLength = 0;
    uint8_t *wavBytes = nullptr;
    VoicevoxResultCode rc = VOICEVOX_RESULT_OK;

    char *queryJsonC = nullptr;
    rc = voicevox_synthesizer_create_audio_query(_synthesizer, utf8Text, styleId, &queryJsonC);
    if (rc == VOICEVOX_RESULT_OK && queryJsonC != nullptr) {
        NSData *rawQuery = [NSData dataWithBytes:queryJsonC length:strlen(queryJsonC)];
        voicevox_string_free(queryJsonC);
        id parsed = [NSJSONSerialization JSONObjectWithData:rawQuery options:NSJSONReadingMutableContainers error:nil];
        NSString *finalQueryStr = nil;
        if ([parsed isKindOfClass:[NSMutableDictionary class]]) {
            NSMutableDictionary *dict = (NSMutableDictionary *)parsed;
            dict[@"speedScale"] = @(speedScale);
            if (dict[@"prePhonemeLength"] != nil) {
                dict[@"prePhonemeLength"] = @(0.03);
            }
            if (dict[@"postPhonemeLength"] != nil) {
                dict[@"postPhonemeLength"] = @(0.03);
            }
            if (dict[@"pauseLengthScale"] != nil) {
                dict[@"pauseLengthScale"] = @(0.65);
            }
            id accentPhrases = dict[@"accent_phrases"];
            if ([accentPhrases isKindOfClass:[NSMutableArray class]]) {
                for (id phraseObj in (NSMutableArray *)accentPhrases) {
                    if ([phraseObj isKindOfClass:[NSMutableDictionary class]]) {
                        id pauseMora = ((NSMutableDictionary *)phraseObj)[@"pause_mora"];
                        if ([pauseMora isKindOfClass:[NSMutableDictionary class]]) {
                            NSMutableDictionary *pmDict = (NSMutableDictionary *)pauseMora;
                            id vl = pmDict[@"vowel_length"];
                            if ([vl isKindOfClass:[NSNumber class]] && [vl doubleValue] > 0.14) {
                                pmDict[@"vowel_length"] = @(0.14);
                            }
                        }
                    }
                }
            }
            NSData *modData = [NSJSONSerialization dataWithJSONObject:dict options:0 error:nil];
            if (modData) {
                finalQueryStr = [[NSString alloc] initWithData:modData encoding:NSUTF8StringEncoding];
            }
        }
        if (finalQueryStr.UTF8String != nullptr) {
            struct VoicevoxSynthesisOptions synthOpts = voicevox_make_default_synthesis_options();
            rc = voicevox_synthesizer_synthesis(_synthesizer, finalQueryStr.UTF8String, styleId, synthOpts, &wavLength, &wavBytes);
        } else {
            struct VoicevoxTtsOptions ttsOpts = voicevox_make_default_tts_options();
            rc = voicevox_synthesizer_tts(_synthesizer, utf8Text, styleId, ttsOpts, &wavLength, &wavBytes);
        }
    } else if (queryJsonC != nullptr) {
        voicevox_string_free(queryJsonC);
    }

    if (rc != VOICEVOX_RESULT_OK || wavBytes == nullptr || wavLength == 0) {
        if (wavBytes != nullptr) { voicevox_bytes_free(wavBytes); }
        if (error) { *error = SHMakeVoicevoxError(rc, @"VOICEVOX synthesis failed"); }
        return nil;
    }

    NSData *result = [NSData dataWithBytes:wavBytes length:(NSUInteger)wavLength];
    voicevox_bytes_free(wavBytes);
    return result;
#else
    if (error) {
        *error = [NSError errorWithDomain:SHVoicevoxErrorDomain
                                     code:-1
                                 userInfo:@{ NSLocalizedDescriptionKey: @"VOICEVOX Core XCFramework is not linked." }];
    }
    return nil;
#endif
}

@end
