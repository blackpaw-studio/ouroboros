// SPDX-License-Identifier: Apache-2.0
#include "CZsign.h"

#include "common.h"
#include "macho.h"

#include <openssl/x509v3.h>

namespace czsign {
namespace {

/// zsign keeps state in statics while it signs, so only one file is signed at a time.
std::mutex &signingLock() {
    static std::mutex lock;
    return lock;
}

// With a certificate the file gets zsign's default, a SHA-1 and a SHA-256 code directory: the shape iOS is known to load.
bool signFile(const std::string &path, const std::string &bundleId, ZSignAsset &asset) {
    ZMachO file;
    // Forced: page hashes from an earlier signature are never reused. An empty bundle ID falls back to the file's name.
    return file.Init(path.c_str()) && file.Sign(&asset, /* bForce */ true, bundleId, "", "", "");
}

/// Runs `body` alone, with zsign's own log off. No exception leaves it: the callers are Objective-C.
template <typename Body> bool exclusively(Body body) {
    try {
        const std::lock_guard<std::mutex> guard(signingLock());
        ZLog::SetLogLever(ZLog::E_NONE);
        return body();
    } catch (...) {
        return false;
    }
}

}  // namespace

bool hasIssuer(const Identity &identity) {
    for (int i = 0; i < sk_X509_num(identity.chain); i++) {
        if (X509_check_issued(sk_X509_value(identity.chain, i), identity.certificate) == X509_V_OK) return true;
    }
    return ZSignAsset::WWDRIntermediatePEM(X509_issuer_name_hash(identity.certificate)) != nullptr;
}

bool signAdHoc(const std::string &path) {
    return exclusively([&] {
        ZSignAsset asset;
        return asset.Init("", "", "", "", "", /* bAdhoc */ true, /* bSHA256Only */ true, /* bSingleBinary */ true)
            && signFile(path, "", asset);
    });
}

bool sign(const std::string &path, const std::string &bundleId, const Identity &identity) {
    return exclusively([&] {
        ZSignAsset asset;
        return asset.InitWithIdentity(identity.key, identity.certificate, identity.chain, identity.teamId)
            && signFile(path, bundleId, asset);
    });
}

}  // namespace czsign
