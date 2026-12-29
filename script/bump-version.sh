#!/bin/sh
set -eu
cd "$(dirname "$0")/.."

build=$(awk '$1 == "CURRENT_PROJECT_VERSION" { print $3 }' Version.xcconfig)
case "$build" in
  ''|0*|*[!0-9]*) echo "Invalid CURRENT_PROJECT_VERSION" >&2; exit 1 ;;
esac

next=$((build + 1))
today=$(TZ=Asia/Singapore date +%y.%m%d)
cat > Version.xcconfig <<END
CURRENT_PROJECT_VERSION = $next
MARKETING_VERSION = $today.\$(CURRENT_PROJECT_VERSION)
END
echo "$today.$next"
