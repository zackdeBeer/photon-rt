#!/usr/bin/env bash
# Compile every Photon RT program with the local OpenGL driver.
# Usage: tools/check.sh [world0|world-1|world1|all] [KEY=VALUE ...]
set -u
cd "$(dirname "$0")/.."

LIBS="${LWJGL_DIR:-$APPDATA/.minecraft/libraries/org/lwjgl}"
V=3.3.3
CP=""
for m in lwjgl lwjgl-glfw lwjgl-opengl; do
    CP="$CP;$LIBS/$m/$V/$m-$V.jar;$LIBS/$m/$V/$m-$V-natives-windows.jar"
done
CP="${CP#;}"

worlds="${1:-all}"
shift || true
[ "$worlds" = "all" ] && worlds="world0 world-1 world1"

status=0
for w in $worlds; do
    java -cp "$CP" tools/ShaderCheck.java shaders "$w" "$@" || status=1
done
exit $status
