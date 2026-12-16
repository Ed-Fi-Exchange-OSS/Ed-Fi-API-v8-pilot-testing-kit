#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# Licensed to the Ed-Fi Alliance under one or more agreements.
# The Ed-Fi Alliance licenses this file to you under the Apache License, Version 2.0.
# See the LICENSE and NOTICES files in the project root for more information.

# CI check (kit-smoke.yml), on a running stack: when PUBLIC_ORIGIN changes, bootstrap updates the three URLs in
# .runtime/bootstrap-credentials.json and nothing else, so the key and secret stay valid. When nothing
# changed, it doesn't touch the file. https://localhost:443 is the default origin written another way, so no
# port has to change.
#
# Usage: assert-credential-urls.sh <kit-dir> <bootstrap-command> [argument ...]
# The command runs from <kit-dir>.

set -euo pipefail

cd "${1:?usage: assert-credential-urls.sh <kit-dir> <bootstrap-command> [argument ...]}"
shift
file=.runtime/bootstrap-credentials.json

# Neither prints a key or secret: the rest of the file is only compared as a hash.
urls() { jq -r '.tokenUrl, .apiBaseUrl, .dataApiBaseUrl' "$file"; }
rest() { jq -S 'del(.tokenUrl, .apiBaseUrl, .dataApiBaseUrl)' "$file" | sha256sum; }

urls_before=$(urls)
rest_before=$(rest)

PUBLIC_ORIGIN=https://localhost:443 "$@"
if [ "$(urls | grep -c '^https://localhost:443/')" -ne 3 ]; then
    echo "FAIL: the URLs don't use the new origin:"
    urls
    exit 1
fi
[ "$(rest)" = "$rest_before" ] || {
    echo "FAIL: bootstrap changed more than the URLs."
    exit 1
}

"$@"
if [ "$(urls)" != "$urls_before" ] || [ "$(rest)" != "$rest_before" ]; then
    echo "FAIL: the file didn't return to what it was:"
    urls
    exit 1
fi

# An update replaces the file, so the same inode means it was left alone.
inode=$(stat -c %i "$file")
"$@"
[ "$(stat -c %i "$file")" = "$inode" ] || {
    echo "FAIL: bootstrap rewrote the file although nothing changed."
    exit 1
}
echo "OK: bootstrap updated only the URLs."
