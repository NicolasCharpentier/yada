#!/usr/bin/env bash
# Builds and launches Yada (the app lives in app/). Options go to the app.
exec "$(dirname "$0")/app/run-app.sh" "$@"
