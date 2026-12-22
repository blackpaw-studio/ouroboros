// SPDX-License-Identifier: Apache-2.0
// The signer the app calls, over the vendored zsign (CZsign). The p12 and its password never reach a log.
#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

@interface OuroborosCodeSigner : NSObject

/// Signs one Mach-O ad hoc, with no entitlements (the simulator).
+ (BOOL)adhocSignAtPath:(NSString *)path;

/// Signs Mach-Os with an imported certificate (a phone). The completion runs once, on any queue.
+ (void)signPaths:(NSArray<NSString *> *)paths
         bundleId:(NSString *)bundleId
      certificate:(NSData *)p12
         password:(NSString *)password
       completion:(void (^)(BOOL success, NSString *_Nullable error))completion;

/// The certificate's team ID as the signer reads it; nil when it can't open the p12.
+ (nullable NSString *)teamIdForCertificate:(NSData *)p12 password:(NSString *)password;

@end

NS_ASSUME_NONNULL_END
