// SPDX-License-Identifier: Apache-2.0
// The p12 and its password are only read from memory: nothing here writes, logs or puts either in an error.
#import "OuroborosSign.h"

#include "CZsign.h"

#include <functional>
#include <memory>
#include <openssl/err.h>
#include <openssl/pkcs12.h>
#include <openssl/provider.h>
#include <optional>
#include <string>

namespace {

struct OpenSSLDeleter {
    void operator()(PKCS12 *p12) const { PKCS12_free(p12); }
    void operator()(EVP_PKEY *key) const { EVP_PKEY_free(key); }
    void operator()(X509 *certificate) const { X509_free(certificate); }
    void operator()(STACK_OF(X509) *chain) const { sk_X509_pop_free(chain, X509_free); }
};
template <typename T> using Owned = std::unique_ptr<T, OpenSSLDeleter>;

/// What a p12 holds.
struct Certificate {
    Owned<EVP_PKEY> key;
    Owned<X509> leaf;
    Owned<STACK_OF(X509)> chain;
    std::string teamId;

    czsign::Identity identity() const { return {key.get(), leaf.get(), chain.get(), teamId}; }
};

/// Older p12s are encrypted with RC2, which only the legacy provider has. Loading a provider by name turns off the
/// automatic default one, so that is loaded by name too.
void loadProviders() {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        OSSL_PROVIDER_load(nullptr, "default");
        OSSL_PROVIDER_load(nullptr, "legacy");
    });
}

/// Empties OpenSSL's error queue, and says whether a wrong password was in it.
bool takeWrongPasswordError() {
    bool isWrongPassword = false;
    while (const unsigned long code = ERR_get_error()) {
        isWrongPassword |= ERR_GET_LIB(code) == ERR_LIB_PKCS12 && ERR_GET_REASON(code) == PKCS12_R_MAC_VERIFY_FAILURE;
    }
    return isWrongPassword;
}

/// The subject's organizational unit, where Apple puts the team ID; empty when there is none.
std::string organizationalUnit(const X509 *certificate) {
    const auto *subject = X509_get_subject_name(certificate);
    const int index = X509_NAME_get_index_by_NID(subject, NID_organizationalUnitName, -1);
    if (index < 0) return {};
    unsigned char *utf8 = nullptr;
    const int length = ASN1_STRING_to_UTF8(&utf8, X509_NAME_ENTRY_get_data(X509_NAME_get_entry(subject, index)));
    if (length < 0) return {};
    const std::string unit(reinterpret_cast<const char *>(utf8), static_cast<size_t>(length));
    OPENSSL_free(utf8);
    return unit;
}

/// Reads a p12, or sets `error` to why it can't be used for signing.
std::optional<Certificate> readCertificate(NSData *data, NSString *password, NSString **error) {
    loadProviders();
    ERR_clear_error();
    const auto *bytes = static_cast<const unsigned char *>(data.bytes);
    const Owned<PKCS12> p12(d2i_PKCS12(nullptr, &bytes, static_cast<long>(data.length)));
    if (!p12) {
        ERR_clear_error();
        *error = @"The certificate isn't a p12 file.";
        return std::nullopt;
    }

    EVP_PKEY *key = nullptr;
    X509 *leaf = nullptr;
    STACK_OF(X509) *chain = nullptr;
    const bool isOpen = PKCS12_parse(p12.get(), password.UTF8String, &key, &leaf, &chain) == 1;
    Certificate certificate{Owned<EVP_PKEY>(key), Owned<X509>(leaf), Owned<STACK_OF(X509)>(chain), {}};
    const bool isWrongPassword = takeWrongPasswordError();
    if (!isOpen) {
        *error = isWrongPassword ? @"The certificate's password is wrong." : @"The certificate couldn't be opened.";
        return std::nullopt;
    }
    if (!certificate.key || !certificate.leaf) {
        *error = @"The file has no certificate with its private key.";
        return std::nullopt;
    }

    certificate.teamId = organizationalUnit(certificate.leaf.get());
    if (certificate.teamId.empty()) {
        *error = @"The certificate has no team ID.";
        return std::nullopt;
    }
    return certificate;
}

/// Signs a copy, then replaces the original with a new file of the signed bytes; returns why it failed, or nil. The new
/// file is what makes it loadable (see `czsign::signAdHoc`), and a library that is loaded already keeps the file it came
/// from. After a failure the original is as it was.
NSString *replaceWithSigned(NSString *path, const std::function<bool(const std::string &)> &sign) {
    NSFileManager *files = NSFileManager.defaultManager;
    NSURL *original = [NSURL fileURLWithPath:path].URLByResolvingSymlinksInPath;
    NSString *name = original.lastPathComponent;
    if (![files fileExistsAtPath:original.path]) return [NSString stringWithFormat:@"%@ is missing.", name];

    // In a folder of its own, because zsign can leave files next to the one it signs.
    NSURL *folder = [files.temporaryDirectory URLByAppendingPathComponent:NSUUID.UUID.UUIDString];
    NSURL *copy = [folder URLByAppendingPathComponent:name];
    const bool isSigned = [files createDirectoryAtURL:folder withIntermediateDirectories:YES attributes:nil error:nil]
        && [files copyItemAtURL:original toURL:copy error:nil]
        && sign(copy.fileSystemRepresentation);
    NSData *bytes = isSigned ? [NSData dataWithContentsOfURL:copy] : nil;
    [files removeItemAtURL:folder error:nil];
    if ([bytes writeToURL:original options:NSDataWritingAtomic error:nil]) return nil;
    return [NSString stringWithFormat:@"%@ couldn't be signed.", name];
}

/// Signs every file, up to the first that fails; returns why it failed, or nil.
NSString *signAll(NSArray<NSString *> *paths, NSString *bundleId, NSData *p12, NSString *password) {
    NSString *error = nil;
    const std::optional<Certificate> certificate = readCertificate(p12, password, &error);
    if (!certificate) return error;
    const czsign::Identity identity = certificate->identity();
    if (!czsign::hasIssuer(identity)) return @"The certificate's issuer isn't Apple, and isn't in the p12 file either.";

    const std::string identifier = bundleId.UTF8String;
    for (NSString *path in paths) {
        error = replaceWithSigned(path, [&](const std::string &copy) { return czsign::sign(copy, identifier, identity); });
        if (error != nil) return error;
    }
    return nil;
}

}  // namespace

@implementation OuroborosCodeSigner

+ (BOOL)adhocSignAtPath:(NSString *)path {
    return replaceWithSigned(path, czsign::signAdHoc) == nil;
}

+ (void)signPaths:(NSArray<NSString *> *)paths
         bundleId:(NSString *)bundleId
      certificate:(NSData *)p12
         password:(NSString *)password
       completion:(void (^)(BOOL success, NSString *_Nullable error))completion {
    NSArray<NSString *> *files = [paths copy];
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSString *error = signAll(files, bundleId, p12, password);
        completion(error == nil, error);
    });
}

+ (nullable NSString *)teamIdForCertificate:(NSData *)p12 password:(NSString *)password {
    NSString *error = nil;
    const std::optional<Certificate> certificate = readCertificate(p12, password, &error);
    return certificate ? @(certificate->teamId.c_str()) : nil;
}

@end
