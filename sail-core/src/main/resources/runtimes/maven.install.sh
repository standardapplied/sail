major="${VERSION%%.*}"
file="apache-maven-${VERSION}-bin.tar.gz"
primary="https://dlcdn.apache.org/maven/maven-${major}/${VERSION}/binaries/${file}"
archive="https://archive.apache.org/dist/maven/maven-${major}/${VERSION}/binaries/${file}"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
curl -fsSL "$primary" -o "$tmp/$file" || curl -fsSL "$archive" -o "$tmp/$file"
expected=$(curl -fsSL "${archive}.sha512" | awk '{print $1}')
test -n "$expected"
printf '%s  %s\n' "$expected" "$tmp/$file" | sha512sum -c -
tar xzf "$tmp/$file" -C /opt
ln -sfn "/opt/apache-maven-${VERSION}" /opt/maven
cat <<'EOF' > /etc/profile.d/maven-env.sh
export M2_HOME=/opt/maven
export PATH=$M2_HOME/bin:$PATH
EOF
