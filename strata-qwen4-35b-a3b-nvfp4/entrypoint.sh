#!/bin/sh
# Key sync for the strata-keys volume, then the official Strata entrypoint.
#
# The official entrypoint only dumps the effective key to STRATA_KEY_FILE
# when the server exits, so without this wrapper nothing would ever land
# on the dedicated volume while the stack serves. This wrapper closes that
# gap at boot, in three cases:
#   1. API_KEY set in .env     -> mirror it to /keys/api-key (umask 077).
#   2. API_KEY empty, key on   -> reuse the key a previous run left in the
#      the volume                    volume (it becomes THE key).
#   3. API_KEY empty, no file  -> pass through: Strata generates a key on
#                                 first boot, and the official entrypoint
#                                 dumps it to STRATA_KEY_FILE (=/keys/api-key,
#                                 exported below) on a clean stop, so the
#                                 next boot picks it up.
set -u
mkdir -p /keys
if [ -n "${API_KEY:-}" ]; then
    ( umask 077; printf '%s\n' "$API_KEY" > /keys/api-key )
elif [ -s /keys/api-key ]; then
    API_KEY="$(tr -d '\r\n' < /keys/api-key)"
    export API_KEY
fi
# keep the official entrypoint's post-serve key dump on the same volume
export STRATA_KEY_FILE=/keys/api-key
exec /opt/strata/entrypoint.strata.sh "$@"
