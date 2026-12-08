export DEBIAN_FRONTEND=noninteractive
apt-get install -y -qq gpg apt-transport-https
curl -fsSL https://packages.adoptium.net/artifactory/api/gpg/key/public | gpg --batch --yes --dearmor -o /usr/share/keyrings/adoptium.gpg
codename=$(. /etc/os-release && echo "$VERSION_CODENAME")
printf 'deb [signed-by=/usr/share/keyrings/adoptium.gpg] https://packages.adoptium.net/artifactory/deb %s main\n' "$codename" > /etc/apt/sources.list.d/adoptium.list
apt-get update -qq
pkg="temurin-${VERSION}-jdk"
apt-get install -y -qq "$pkg"
arch=$(dpkg --print-architecture)
cat <<EOF > /etc/profile.d/jdk-env.sh
export JAVA_HOME=/usr/lib/jvm/${pkg}-${arch}
export PATH=\$JAVA_HOME/bin:\$PATH
EOF
