#!/usr/bin/env sh
set -eu

HERE="$(cd "$(dirname "$0")" && pwd)"
if [ "$#" -lt 1 ] || [ "$#" -gt 3 ]; then
  echo "usage: run.sh <server-lib-directory> [output.json] [pinned-xmage-version]" >&2
  exit 2
fi
LIB_DIR="$1"
OUTPUT="$HERE/../../schema/xmage-wire.json"
if [ "$#" -ge 2 ]; then OUTPUT="$2"; fi
MVN=mvn
if printenv MVN_BIN >/dev/null 2>&1; then MVN="$MVN_BIN"; fi
JAVA=java
if printenv JAVA_HOME >/dev/null 2>&1; then JAVA="$JAVA_HOME/bin/java"; fi

"$MVN" -q -B -f "$HERE/pom.xml" package
if [ "$#" -ge 3 ]; then
  "$JAVA" -jar "$HERE/target/xmage-schema-extract.jar" "$LIB_DIR" "$OUTPUT" "$3"
else
  "$JAVA" -jar "$HERE/target/xmage-schema-extract.jar" "$LIB_DIR" "$OUTPUT"
fi
