#!/bin/bash
# macOS 26 security import can reject a modern PBES2/AES PKCS#12 archive.
# Rewrap only the disposable runner's copy. Plain key material stays in the pipe.
set -euo pipefail
umask 077
: "${DIST_P12_PASSWORD:?}" "${IMPORT_PASSWORD:?}"
ssl=openssl
if [[ $(uname -s) == Darwin ]]; then ssl=/opt/homebrew/opt/openssl@3/bin/openssl; fi
"$ssl" pkcs12 -in "$1" -passin env:DIST_P12_PASSWORD -nocerts -nodes |
  "$ssl" pkcs12 -export -inkey /dev/stdin \
    -in <("$ssl" pkcs12 -in "$1" -passin env:DIST_P12_PASSWORD -nokeys) \
    -out "$2" -passout env:IMPORT_PASSWORD \
    -keypbe PBE-SHA1-3DES -certpbe PBE-SHA1-3DES -macalg sha1 -iter 10000
