#!/bin/sh
# FreePascalOS
# Copyright (C) 2026 Brandon Scott
#
# This program is free software: you can redistribute it and/or modify
# it under the terms of the GNU General Public License as published by
# the Free Software Foundation, either version 3 of the License, or
# (at your option) any later version.
#
# This program is distributed in the hope that it will be useful,
# but WITHOUT ANY WARRANTY; without even the implied warranty of
# MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
# GNU General Public License for more details.
#
# You should have received a copy of the GNU General Public License
# along with this program.  If not, see <https://www.gnu.org/licenses/>.

# LWJGL 2's Java side without Ant, as platform_build/build-generator.xml
# and build.xml's "generate-all", "compile" and "headers" do it: the
# generator (an annotation processor) is compiled and run over the
# templates for OpenAL, OpenGL (with its capabilities and references),
# OpenGL ES and OpenCL, giving the generated Java classes and the C
# stubs of their native methods; then every class is compiled (for Java
# 6, as Minecraft's jars are) with the JNI headers of their native
# methods, and packed as LWJGL's two jars: lwjgl.jar (org.lwjgl and
# input, opengl, opengles, openal, opencl) and lwjgl_util.jar
# (org.lwjgl.util but the generator).
#
#   build-java.sh SOURCE JDK OUTPUT
#
# SOURCE: LWJGL's tree (with the FreePascalOS files copied in); JDK: a
# Java 8 JDK of the build machine; OUTPUT gets generated/java,
# generated/native/{openal,opengl,opengles,opencl}, headers/,
# lwjgl.jar and lwjgl_util.jar.
set -eu

source_tree=$1
jdk=$2
output=$3
javac="$jdk/bin/javac"
jar="$jdk/bin/jar"
java_sources="$source_tree/src/java"
templates="$source_tree/src/templates"

rm -rf "$output"
mkdir -p "$output/generator" "$output/generated/java" "$output/headers" "$output/classes"
for api in openal opengl opengles opencl; do
    mkdir -p "$output/generated/native/$api"
done

# The generator and the helper classes the templates name.
find "$java_sources/org/lwjgl/util/generator" -name '*.java' > "$output/generator-sources"
for helper in org/lwjgl/PointerWrapper.java org/lwjgl/PointerBuffer.java org/lwjgl/opengl/GLSync.java \
    org/lwjgl/opengl/AMDDebugOutputCallback.java org/lwjgl/opengl/ARBDebugOutputCallback.java \
    org/lwjgl/opengl/KHRDebugCallback.java org/lwjgl/opengles/EGLImageOES.java \
    org/lwjgl/opengles/KHRDebugCallback.java org/lwjgl/opencl/CLPlatform.java org/lwjgl/opencl/CLDevice.java \
    org/lwjgl/opencl/CLContext.java org/lwjgl/opencl/CLCommandQueue.java org/lwjgl/opencl/CLMem.java \
    org/lwjgl/opencl/CLNativeKernel.java org/lwjgl/opencl/CLFunctionAddress.java; do
    echo "$java_sources/$helper" >> "$output/generator-sources"
done
ls "$java_sources"/org/lwjgl/opencl/CL*Callback.java >> "$output/generator-sources"
"$javac" -nowarn -XDignore.symbol.file -encoding UTF-8 -source 1.6 -target 1.6 -Xlint:none -sourcepath "$java_sources" \
    -cp "$source_tree/libs/jinput.jar" -d "$output/generator" @"$output/generator-sources" 2>&1 |
    grep -v '^warning: \[options\]' || true

# One run of a processor over templates matching patterns.
generate() {
    processor=$1
    templates_folder=$2
    patterns=$3
    shift 3
    list="$output/templates-list"
    : > "$list"
    for pattern in $patterns; do
        ls "$templates_folder"/$pattern 2>/dev/null >> "$list" || true
    done
    "$javac" -nowarn -XDignore.symbol.file -encoding UTF-8 -source 1.6 -target 1.6 -proc:only -processor "$processor" \
        -cp "$java_sources:$templates:$output/generator" -s "$output/generated/java" "$@" @"$list" 2>&1 |
        grep -v '^warning: \[options\]\|^Note: \|^[0-9]* warning' || true
}

gl_patterns="GL*.java ARB*.java EXT*.java KHR*.java AMD*.java APPLE*.java ATI*.java NV*.java NVX*.java HP*.java
IBM*.java SUN*.java SGIS*.java GREMEDY*.java INTEL*.java"
gles_patterns="GLES*.java ARB*.java EXT*.java KHR*.java AMD*.java ANGLE*.java APPLE*.java ARM*.java DMP*.java IMG*.java
NV*.java OES*.java QCOM*.java VIV*.java"
cl_patterns="CL*.java KHR*.java EXT*.java APPLE*.java AMD*.java INTEL*.java NV*.java"

generate org.lwjgl.util.generator.GeneratorProcessor "$templates/org/lwjgl/openal" "AL*.java EFX*.java" \
    -d "$output/generated/native/openal" -Abinpath="$output/generator" \
    -Atypemap=org.lwjgl.util.generator.openal.ALTypeMap
generate org.lwjgl.util.generator.GeneratorProcessor "$templates/org/lwjgl/opengl" "$gl_patterns" \
    -d "$output/generated/native/opengl" -Abinpath="$output/generator" \
    -Atypemap=org.lwjgl.util.generator.opengl.GLTypeMap -Acontextspecific
generate org.lwjgl.util.generator.opengl.GLGeneratorProcessor "$templates/org/lwjgl/opengl" "$gl_patterns" \
    -Acontextspecific
generate org.lwjgl.util.generator.opengl.GLReferencesGeneratorProcessor "$templates/org/lwjgl/opengl" "$gl_patterns"
generate org.lwjgl.util.generator.GeneratorProcessor "$templates/org/lwjgl/opengles" "$gles_patterns" \
    -d "$output/generated/native/opengles" -Abinpath="$output/generator" \
    -Atypemap=org.lwjgl.util.generator.opengl.GLESTypeMap
generate org.lwjgl.util.generator.opengl.GLESGeneratorProcessor "$templates/org/lwjgl/opengles" "$gles_patterns"
generate org.lwjgl.util.generator.GeneratorProcessor "$templates/org/lwjgl/opencl" "$cl_patterns" \
    -d "$output/generated/native/opencl" -Abinpath="$output/generator" -Acontextspecific \
    -Atypemap=org.lwjgl.util.generator.opencl.CLTypeMap
generate org.lwjgl.util.generator.opencl.CLGeneratorProcessor "$templates/org/lwjgl/opencl" "$cl_patterns" \
    -Acontextspecific

# Every class, and the headers of the native methods.
find "$java_sources/org/lwjgl" "$output/generated/java" -name '*.java' |
    grep -v '/org/lwjgl/util/generator/\|/org/lwjgl/test/\|/org/lwjgl/examples/' > "$output/sources"
"$javac" -nowarn -XDignore.symbol.file -encoding UTF-8 -source 1.6 -target 1.6 -Xlint:none -Xmaxerrs 50 \
    -cp "$source_tree/libs/jinput.jar:$source_tree/libs/AppleJavaExtensions.jar:$source_tree/libs/asm-debug-all.jar" \
    -d "$output/classes" -h "$output/headers" @"$output/sources" 2>&1 |
    grep -v '^warning: \[options\]\|^Note: \|^[0-9]* warning' || true
test -f "$output/classes/org/lwjgl/opengl/GL11.class"

# The jars, as LWJGL's build splits them.
(cd "$output/classes" && "$jar" cf "$output/lwjgl.jar" org/lwjgl/*.class org/lwjgl/input org/lwjgl/opengl \
    org/lwjgl/opengles org/lwjgl/openal org/lwjgl/opencl)
(cd "$output/classes" && "$jar" cf "$output/lwjgl_util.jar" org/lwjgl/util)
