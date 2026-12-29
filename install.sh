#!/usr/bin/env bash
# Builds, signs and installs Yada.app into /Applications/Yada.app, then launches it.
exec "$(dirname "$0")/app/install.sh" "$@"
