set -eu
case "$(uname -m)" in
  x86_64|amd64) arch="amd64" ;;
  *) echo "Unsupported architecture: $(uname -m) (sail-office publishes linux-amd64 releases)" >&2; exit 1 ;;
esac
asset="sail-office-linux-${arch}"
base="https://github.com/standardapplied/sail/releases/download/v${VERSION}"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
curl -fsSL "${base}/${asset}" -o "$tmp/$asset"
curl -fsSL "${base}/${asset}.sha256" -o "$tmp/${asset}.sha256"
expected=$(awk 'NR == 1 {print $1; exit}' "$tmp/${asset}.sha256")
printf '%s\n' "$expected" | grep -Eq '^[0-9a-f]{64}$'
printf '%s  %s\n' "$expected" "$tmp/$asset" | sha256sum -c -
install -m 0755 "$tmp/$asset" /usr/local/bin/sail-office
