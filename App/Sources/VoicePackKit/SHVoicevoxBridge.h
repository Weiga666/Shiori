#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// Native Objective-C++ wrapper around `voicevox_core.xcframework` (0.17.1) + `voicevox_onnxruntime.xcframework`.
/// Thread-safe via internal mutex; gracefully reports `isRuntimeAvailable == NO` when built without the XCFramework.
@interface SHVoicevoxBridge : NSObject

@property (class, nonatomic, readonly) BOOL isRuntimeAvailable;
@property (class, nonatomic, readonly, copy) NSString *coreVersionString;

+ (instancetype)sharedBridge NS_SWIFT_NAME(shared());

/// Initializes ONNX Runtime, OpenJTalk dictionary, and `VoicevoxSynthesizer` once (idempotent).
- (BOOL)initializeWithOpenJtalkDictPath:(NSString *)dictPath
                             cpuThreads:(uint16_t)cpuThreads
                                  error:(NSError * _Nullable * _Nullable)error
    NS_SWIFT_NAME(initialize(openJtalkDictPath:cpuThreads:));

/// Inspects any `.vvm` file without loading its heavy ONNX weights into RAM, returning `(modelIdHex, metasJson)`.
- (nullable NSDictionary<NSString *, NSString *> *)inspectVvmAtPath:(NSString *)vvmPath
                                                              error:(NSError * _Nullable * _Nullable)error
    NS_SWIFT_NAME(inspectVvm(atPath:));

/// Loads a `.vvm` voice model into the active synthesizer (skips if that model UUID is already loaded).
/// Returns the 32-char hex model UUID on success.
- (nullable NSString *)loadVvmAtPath:(NSString *)vvmPath
                               error:(NSError * _Nullable * _Nullable)error
    NS_SWIFT_NAME(loadVvm(atPath:));

/// Unloads a previously loaded `.vvm` voice model by its 32-char hex UUID to free RAM.
- (BOOL)unloadVvmWithIdHex:(NSString *)modelIdHex
                     error:(NSError * _Nullable * _Nullable)error
    NS_SWIFT_NAME(unloadVvm(idHex:));

/// Synthesizes Japanese UTF-8 text into 24kHz 16-bit mono RIFF WAVE bytes using the loaded style ID.
/// Supports optional `speedScale` (1.0 uses fast direct `voicevox_synthesizer_tts`).
- (nullable NSData *)synthesizeText:(NSString *)text
                            styleId:(uint32_t)styleId
                         speedScale:(double)speedScale
                              error:(NSError * _Nullable * _Nullable)error
    NS_SWIFT_NAME(synthesize(text:styleId:speedScale:));

@end

NS_ASSUME_NONNULL_END
