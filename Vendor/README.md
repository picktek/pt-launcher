# libgit2

Unmodified libgit2 1.9.7 source archive from https://github.com/libgit2/libgit2/releases/tag/v1.9.7.

SHA-256: `1a4fbe7589e814777ae76b64734ad80f4ecad22cd33a22682a2aaea4ae5375e7`.

`Tools/BuildGitLibrary.sh` verifies the archive and builds a universal static library for macOS 14+. Network transports, CLI, tests, NTLM and GSSAPI are disabled. The app uses local repository inspection, status, configuration and object verification only. No hooks or credential helpers are executed. Full license and dependency notices are included in the application as `LIBGIT2-LICENSE.txt`. Developers need Xcode and CMake; end users need neither.
