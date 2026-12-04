#!/bin/bash
# One-time: create the module-signing key pair for the NVIDIA kernel modules.
#   ./gen-signing-key.sh            writes oculus-module-signing.der (commit this: it is public)
#                                   and oculus-module-signing.key (SECRET: store it as the GitHub Actions
#                                   secret MODULE_SIGNING_KEY, then delete the file)
# The certificate subject must keep the name "Oculus Desktop Module Signing": the nouveau gate and
# oculus-nvidia-mok match on it.
set -euo pipefail
cd "$(dirname "$0")"
[ ! -e oculus-module-signing.key ] || { echo "oculus-module-signing.key already exists" >&2; exit 1; }
openssl req -new -x509 -newkey rsa:4096 -sha256 -nodes -days 7300 \
    -subj "/CN=Oculus Desktop Module Signing/" \
    -addext "basicConstraints=critical,CA:FALSE" \
    -addext "keyUsage=digitalSignature" \
    -addext "extendedKeyUsage=codeSigning,1.3.6.1.4.1.2312.16.1.2" \
    -keyout oculus-module-signing.key -outform DER -out oculus-module-signing.der
chmod 600 oculus-module-signing.key
echo "Public cert: $PWD/oculus-module-signing.der (commit it)"
echo "Secret key:  $PWD/oculus-module-signing.key (add to GitHub secret MODULE_SIGNING_KEY, then remove)"
