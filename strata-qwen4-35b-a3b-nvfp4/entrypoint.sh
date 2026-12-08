#!/bin/sh
# Key sync for the strata-keys volume, then the official Strata entrypoint.
#
# The official entrypoint only dumps the effective key to STRATA_KEY_FILE
# when the server exits, so without this wrapper nothing would ever land
# on the dedicated volume while the stack serves. This wrapper closes that
# gap at boot, in three cases:
#   1. API_KEY set in .env     -> mirror it to /root/.strata-key/.api_key
#                                 (umask 077).
#   2. API_KEY empty, key on   -> reuse the key a previous run left on the
#                                 volume (it becomes THE key).
#   3. API_KEY empty, no file  -> pass through: Strata generates a key on
#                                 first boot, and the official entrypoint
#                                 dumps it to STRATA_KEY_FILE (exported below)
#                                 on a clean stop, so the next boot picks it up.
#
# The canonical file path follows the /root/.<engine>-key/.api_key convention
# used by the vLLM/SGLang stacks (benchmark recover_api_key reads the same
# path); /keys is just the volume mount point underneath it.
set -u
mkdir -p /root/.strata-key
KEY_FILE=/root/.strata-key/.api_key
if [ -n "${API_KEY:-}" ]; then
    ( umask 077; printf '%s\n' "$API_KEY" > "$KEY_FILE" )
elif [ -s "$KEY_FILE" ]; then
    API_KEY="$(tr -d '\r\n' < "$KEY_FILE")"
    export API_KEY
fi
# keep the official entrypoint's post-serve key dump at the same path
export STRATA_KEY_FILE="$KEY_FILE"
exec /opt/strata/entrypoint.strata.sh "$@"
