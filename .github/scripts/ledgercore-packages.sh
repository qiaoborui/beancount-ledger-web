#!/usr/bin/env bash
# Print the Go packages of this module that LedgerCore compiles, one per line.
#
# gomobile binds server/mobilecore, server/mobilegit and server/mobileagent into
# the LedgerCore framework the iOS app links; these and every package of this
# module they import are app code. CI tests exactly this set, so packages that
# serve only the web server (cmd/, internal/httpservice, internal/logging) are
# left out.
#
# Usage (from any directory): go test $(bash .github/scripts/ledgercore-packages.sh)
set -euo pipefail

server="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../server" && pwd)"
cd "$server"
module="$(go list -m)"
go list -deps -f '{{if not .Standard}}{{.ImportPath}}{{end}}' ./mobilecore ./mobilegit ./mobileagent |
  grep -E "^${module}(/|$)" | sort -u
