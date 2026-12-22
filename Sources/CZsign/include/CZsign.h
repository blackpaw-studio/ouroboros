// SPDX-License-Identifier: Apache-2.0
// What OuroborosSign needs from the vendored zsign. Its own headers stay private: they open namespace std and define short
// macros. C++ only.
#pragma once

#ifdef __cplusplus
#include <openssl/evp.h>
#include <openssl/x509.h>
#include <string>

namespace czsign {

/// A parsed signing certificate, borrowed for the length of a call. `chain` holds its issuers, and may be null.
struct Identity {
    EVP_PKEY *key;
    X509 *certificate;
    STACK_OF(X509) *chain;
    std::string teamId;
};

/// Whether the signature can name the certificate's issuer: it is in the chain, or one of Apple's that zsign knows.
bool hasIssuer(const Identity &identity);

/// Signs a Mach-O in place, ad hoc and without entitlements. The file can't be loaded from there: it was mapped writable,
/// and the kernel kills a process that runs such pages. Copy its bytes to a new file first. A failure can leave it half
/// changed, with other files next to it. Calls from different threads take turns.
bool signAdHoc(const std::string &path);

/// The same, with a certificate.
bool sign(const std::string &path, const std::string &bundleId, const Identity &identity);

}  // namespace czsign
#endif
