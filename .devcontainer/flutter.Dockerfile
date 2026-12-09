# The project's Flutter toolchain (used by tool/fl, and the base of the
# emulator image in ./Dockerfile): cirruslabs' image with its Android SDK + JDK,
# switched to the Flutter release we pin. cirruslabs stopped publishing Flutter
# images after 3.44.0, so we check out the official tag ourselves; its Flutter
# is a shallow clone of github.com/flutter/flutter.
#
# Keep CYCLE_FLUTTER_VERSION in step with tool/fl and CI (.github/workflows/build.yml).
#   docker build -t cycle-flutter:3.50.2 -f .devcontainer/flutter.Dockerfile .devcontainer
FROM ghcr.io/cirruslabs/flutter:3.44.0

# Not called FLUTTER_VERSION: the base image sets ENV FLUTTER_VERSION=3.44.0,
# and an inherited ENV wins over an ARG of the same name (the build then
# silently "switched" to 3.44.0).
ARG CYCLE_FLUTTER_VERSION=3.50.2
ENV FLUTTER_VERSION=${CYCLE_FLUTTER_VERSION}

USER root
RUN cd "$FLUTTER_HOME" \
    && git fetch --depth 1 origin "refs/tags/${CYCLE_FLUTTER_VERSION}:refs/tags/${CYCLE_FLUTTER_VERSION}" \
    && git checkout -f "${CYCLE_FLUTTER_VERSION}" \
    && test "$(git describe --tags)" = "${CYCLE_FLUTTER_VERSION}" \
    && flutter --version \
    && flutter precache --android \
    && (yes | sdkmanager --licenses > /dev/null || true)
