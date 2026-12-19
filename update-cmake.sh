# ==================== CMake（官方二进制，用 Python 解压） ====================
CMAKE_VERSION=4.5.2
ARCH=$(uname -m)
case "$ARCH" in
  x86_64)
    CMAKE_ARCH=linux-x86_64
    ;;
  aarch64|arm64)
    CMAKE_ARCH=linux-aarch64
    ;;
  *)
    echo "Unsupported architecture: $ARCH"
    exit 1
    ;;
esac

cd /tmp
echo "Downloading CMake ${CMAKE_VERSION} (${CMAKE_ARCH})..."
wget -q -c "https://github.com/Kitware/CMake/releases/download/v${CMAKE_VERSION}/cmake-${CMAKE_VERSION}-${CMAKE_ARCH}.tar.gz" -O cmake.tar.gz

# 用 Python tarfile 解压，避开系统 tar 的 openat2 问题
SUDO=""
if [ "$(id -u)" -ne 0 ]; then
  SUDO="sudo"
fi
$SUDO python3 - <<'PY'
import tarfile
import os

src = "cmake.tar.gz"
dst = "/usr/local"

print(f"Extracting {src} to {dst} with Python tarfile...")
with tarfile.open(src, "r:gz") as tar:
    # strip-components=1
    members = []
    for m in tar.getmembers():
        if m.name.startswith("./"):
            m.name = m.name[2:]
        parts = m.name.split("/", 1)
        if len(parts) == 2:
            m.name = parts[1]
            members.append(m)
        # 跳过顶层目录本身
    tar.extractall(path=dst, members=members)
print("Extract done.")
PY

rm -f cmake.tar.gz
echo "CMake ${CMAKE_VERSION} installed to /usr/local"

