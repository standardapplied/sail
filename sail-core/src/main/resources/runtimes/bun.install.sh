export DEBIAN_FRONTEND=noninteractive
case "$(uname -m)" in
  x86_64|amd64) arch="x64" ;;
  aarch64|arm64) arch="aarch64" ;;
  *) echo "Unsupported architecture: $(uname -m)" >&2; exit 1 ;;
esac
asset="bun-linux-${arch}"
zip="${asset}.zip"
base="https://github.com/oven-sh/bun/releases/download/bun-v${VERSION}"
apt-get install -y -qq unzip
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
curl -fsSL "${base}/${zip}" -o "$tmp/$zip"
curl -fsSL "${base}/SHASUMS256.txt" -o "$tmp/SHASUMS256.txt"
expected=$(awk -v f="$zip" '$2 == f {print $1; exit}' "$tmp/SHASUMS256.txt")
test -n "$expected"
printf '%s  %s\n' "$expected" "$tmp/$zip" | sha256sum -c -
unzip -qo "$tmp/$zip" -d "$tmp"
install -m 0755 "$tmp/${asset}/bun" /usr/local/bin/bun
ln -sfn /usr/local/bin/bun /usr/local/bin/bunx
