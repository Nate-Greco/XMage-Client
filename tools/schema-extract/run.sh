#!/usr/bin/env sh
set -eu
HERE="$(cd "$(dirname "$0")" && pwd)"
LIB_DIR="$1"
if [ -z "$LIB_DIR" ]; then
  echo "usage: run.sh <server-lib-directory> [output.json]" >&2
  exit 2
fi
OUTPUT="$2"
if [ -z "$OUTPUT" ]; then OUTPUT="$HERE/../../schema/xmage-wire.json"; fi
MVN="mvn"
if [ -n "$MVN_BIN" ]; then MVN="$MVN_BIN"; fi
JAVA="java"
if [ -n "$JAVA_HOME" ]; then JAVA="$JAVA_HOME/bin/java"; fi
"$MVN" -q -B -f "$HERE/pom.xml" package
"$JAVA" -jar "$HERE/target/xmage-schema-extract.jar" "$LIB_DIR" "$OUTPUT"
