#!/usr/bin/env bash
# PWFE kaldırma kısayolu. Asıl iş install.sh --uninstall içinde.
set -euo pipefail

exec "$(dirname "$0")/install.sh" --uninstall "$@"
