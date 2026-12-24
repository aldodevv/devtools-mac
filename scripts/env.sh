# iXGuard (or any other custom toolchain) can hijack clang and ld, so pin Apple's own.
export TOOLCHAINS=com.apple.dt.toolchain.XcodeDefault
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
