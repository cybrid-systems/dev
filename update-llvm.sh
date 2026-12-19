#!/bin/bash
set -euo pipefail

# 需要 root 权限：写入 /usr/local、apt-get、ldconfig、修改 /usr/lib 软链接
if [ "${EUID:-$(id -u)}" -ne 0 ]; then
    echo "需要 root 权限，使用 sudo 重新执行..."
    exec sudo bash "${BASH_SOURCE[0]}" "$@"
fi

# 1. 架构检测与变量设置
ARCH=$(uname -m)
VERSION="23.1.8"
INSTALL_DIR="/usr/local"
LIB_PATH=""

echo "---------------------------------------"
echo "检测到系统架构: $ARCH"

if [ "$ARCH" == "x86_64" ]; then
    FILENAME="LLVM-${VERSION}-Linux-X64.tar.xz"
    LIB_PATH="/usr/lib/x86_64-linux-gnu"
elif [ "$ARCH" == "aarch64" ]; then
    FILENAME="LLVM-${VERSION}-Linux-ARM64.tar.xz"
    LIB_PATH="/usr/lib/aarch64-linux-gnu"
else
    echo "错误: 不支持的架构 $ARCH"
    exit 1
fi

# ✅ 已改为 LLVM 官方 URL
URL="https://github.com/llvm/llvm-project/releases/download/llvmorg-${VERSION}/${FILENAME}"

if [ -x "$INSTALL_DIR/bin/clang" ] && "$INSTALL_DIR/bin/clang" --version 2>/dev/null | grep -q "version ${VERSION} "; then
    echo "检测到已安装 LLVM ${VERSION}，跳过下载与解压。"
else
    # 2. 下载与安装
    ARCHIVE="/tmp/$FILENAME"
    if [ -f "$ARCHIVE" ] && xz -t "$ARCHIVE" 2>/dev/null; then
        echo "检测到已下载且完整的 $ARCHIVE，跳过下载。"
    else
        echo "正在从 LLVM 官方源下载 LLVM ${VERSION}..."
        rm -f "$ARCHIVE"
        wget -c "$URL" -O "$ARCHIVE"
    fi

    echo "正在用 Python tarfile 解压并安装到 ${INSTALL_DIR}（避开系统 tar）..."
    python3 - <<PY
import tarfile
import os

src = "/tmp/$FILENAME"
dst = "$INSTALL_DIR"
print(f"Extracting {src} to {dst} with strip-components=1...")

with tarfile.open(src, "r:xz") as tar:
    members = []
    for m in tar.getmembers():
        # strip-components=1
        if m.name.startswith("./"):
            m.name = m.name[2:]
        parts = m.name.split("/", 1)
        if len(parts) == 2 and parts[1]:
            m.name = parts[1]
            members.append(m)
        # 跳过顶层目录本身
    tar.extractall(path=dst, members=members)
print("Extract done.")
PY

    rm -f "/tmp/$FILENAME"
fi

# 3. 修复 lldb 的 Python 依赖（按实际 NEEDED 的 soname 建软链接）
echo "检查 lldb 的 Python 动态库依赖..."
PY_MISSING=""
for f in "$INSTALL_DIR"/bin/lldb "$INSTALL_DIR"/bin/lldb-server "$INSTALL_DIR"/bin/lldb-dap "$INSTALL_DIR"/lib/liblldb.so.*; do
    [ -f "$f" ] || continue
    dep=$(ldd "$f" 2>/dev/null | awk '/libpython3\.[0-9]+\.so\.1\.0 => not found/ {print $1; exit}')
    if [ -n "$dep" ]; then PY_MISSING="$dep"; break; fi
done
if [ -n "$PY_MISSING" ]; then
    if [ -e "$LIB_PATH/$PY_MISSING" ]; then
        echo "已存在 $LIB_PATH/$PY_MISSING，跳过。"
    else
        echo "未发现 $PY_MISSING，正在尝试建立软链接..."
        EXISTING_PY=$(find /usr/lib -name "libpython3.*.so.1.0" -type f 2>/dev/null | sort -V | tail -n 1)
        if [ -n "$EXISTING_PY" ]; then
            echo "发现可用库: $EXISTING_PY"
            ln -sf "$EXISTING_PY" "$LIB_PATH/$PY_MISSING"
            echo "软链接创建成功: $LIB_PATH/$PY_MISSING → $EXISTING_PY"
        else
            echo "警告: 未找到 libpython3.x.so.1.0，建议执行: apt install -y python3-dev"
        fi
    fi
else
    echo "✅ Python 动态库依赖满足"
fi

# 4. libxml2 依赖检查（Ubuntu 26.04+ 自带 libxml2.so.16；Debian 13 自带 libxml2.so.2）
echo "检查 LLVM 二进制的 libxml2 依赖..."
if ! command -v patchelf >/dev/null 2>&1; then
    apt-get update -qq
    apt-get install -y --no-install-recommends patchelf
fi

NEED_XML=()
for f in "$INSTALL_DIR"/bin/* "$INSTALL_DIR"/lib/liblldb*.so*; do
    [ -f "$f" ] && [ ! -L "$f" ] || continue
    if ldd "$f" 2>/dev/null | grep -qE 'libxml2\.so\.[0-9]+ => not found'; then
        NEED_XML+=("$f")
    fi
done
if [ ${#NEED_XML[@]} -gt 0 ]; then
    if [ -z "$(apt-cache show libxml2-16 2>/dev/null)" ]; then
        apt-get update -qq || true
    fi
    if [ -n "$(apt-cache show libxml2-16 2>/dev/null)" ]; then
        apt-get install -y --no-install-recommends libxml2-16
    fi
    for f in "${NEED_XML[@]}"; do
        dep=$(ldd "$f" 2>/dev/null | awk '/libxml2\.so\.[0-9]+ => not found/ {print $1; exit}')
        [ -n "$dep" ] || continue
        ALT="libxml2.so.2"
        [ "$dep" = "libxml2.so.2" ] && ALT="libxml2.so.16"
        ALT_REAL=$(find /usr/lib -name "$ALT*" -type f 2>/dev/null | sort -V | tail -n 1)
        if [ -n "$ALT_REAL" ] && [ ! -e "$LIB_PATH/$dep" ]; then
            ln -sf "$ALT_REAL" "$LIB_PATH/$dep"
            ldconfig
            echo "✅ 已创建软链接: $LIB_PATH/$dep → $ALT_REAL"
        elif [ -n "$ALT_REAL" ]; then
            patchelf --replace-needed "$dep" "$ALT" "$f" && echo "✅ $f: $dep → $ALT"
        else
            echo "❌ 缺少 $dep 且系统无 $ALT 可替代，请先安装 libxml2"
            exit 1
        fi
    done
else
    echo "✅ libxml2 依赖满足"
fi

# 4b. lld / llvm-mt 的 ICU 依赖 (cybrid-systems/aura#4773)
echo "修复 lld / llvm-mt 的 libicu*.so.70 依赖..."
ICU70_DIR="$INSTALL_DIR/lib/llvm-icu70"
if [ "$ARCH" == "x86_64" ]; then
    ICU70_DEB_URL="http://archive.ubuntu.com/ubuntu/pool/main/i/icu/libicu70_70.1-2_amd64.deb"
else
    ICU70_DEB_URL="http://ports.ubuntu.com/ubuntu-ports/pool/main/i/icu/libicu70_70.1-2_arm64.deb"
fi
NEED_ICU70=()
for bin in "$INSTALL_DIR"/bin/*; do
    [ -f "$bin" ] && [ ! -L "$bin" ] || continue
    if ldd "$bin" 2>/dev/null | grep -q 'libicu[a-z0-9]*\.so\.70 => not found'; then
        NEED_ICU70+=("$bin")
    fi
done
if [ ${#NEED_ICU70[@]} -gt 0 ]; then
    TMP_ICU=$(mktemp -d)
    wget -q "$ICU70_DEB_URL" -O "$TMP_ICU/libicu70.deb"
    dpkg-deb -x "$TMP_ICU/libicu70.deb" "$TMP_ICU/x"
    mkdir -p "$ICU70_DIR"
    cp -a "$TMP_ICU"/x/usr/lib/*/libicu*.so.70* "$ICU70_DIR/"
    rm -rf "$TMP_ICU"
    for bin in "${NEED_ICU70[@]}"; do
        patchelf --add-rpath "$ICU70_DIR" "$bin"
        echo "✅ $bin -> RUNPATH += $ICU70_DIR"
    done
fi

# 5. 刷新缓存与验证
ldconfig

echo "---------------------------------------"
if command -v clang >/dev/null; then
    echo "✅ LLVM $VERSION 安装完成！"
    clang --version | head -n 1
    lldb --version | head -n 1
    ld.lld --version | head -n 1
    MISSING=0
    for bin in "$INSTALL_DIR"/bin/*; do
        [ -f "$bin" ] && [ ! -L "$bin" ] || continue
        if ldd "$bin" 2>/dev/null | grep -q 'not found'; then
            echo "❌ $bin 缺少动态库:"; ldd "$bin" | grep 'not found'
            MISSING=1
        fi
    done
    [ "$MISSING" = 0 ] || exit 1
    printf 'int main(){return 0;}\n' > /tmp/lld_smoke.c
    clang -fuse-ld=lld /tmp/lld_smoke.c -o /tmp/lld_smoke && /tmp/lld_smoke
    rm -f /tmp/lld_smoke /tmp/lld_smoke.c
    echo "✅ ld.lld 冒烟检查通过"
else
    echo "安装失败，请检查 PATH 变量。"
fi
