export DEBIAN_FRONTEND=noninteractive
major="${VERSION%%.*}"
apt-get install -y -qq ca-certificates curl gnupg
curl -fsSL "https://deb.nodesource.com/setup_${major}.x" | bash -
package=$(apt-cache madison nodejs | awk -v v="$VERSION" '!found && (index($3, v ".") == 1 || index($3, v "-") == 1) {print $3; found = 1}')
test -n "$package"
apt-get install -y -qq --allow-downgrades "nodejs=${package}"
