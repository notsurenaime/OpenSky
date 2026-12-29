#!/bin/zsh
# Creates a self-signed certificate for OpenSky in your login keychain, once.
# macOS ties permissions to the signature. Without a fixed one, every build has to be allowed again.
# The key stays on this Mac, cannot be exported, and only codesign may use it. Nothing is marked as trusted.
set -e
name="OpenSky Local Signing"
if security find-identity -p codesigning | grep -q "\"$name\""; then echo "$name exists already."; exit 0; fi
umask 077; dir="$(mktemp -d)"; trap 'rm -rf "$dir"' EXIT
cat > "$dir/c.cnf" <<C
[req]
distinguished_name = dn
x509_extensions = ext
prompt = no
[dn]
CN = $name
[ext]
basicConstraints = critical,CA:false
keyUsage = critical,digitalSignature
extendedKeyUsage = critical,codeSigning
C
export P12_PASS="$(/usr/bin/openssl rand -hex 24)"
/usr/bin/openssl req -x509 -newkey rsa:2048 -sha256 -days 3650 -nodes -config "$dir/c.cnf" -keyout "$dir/k.pem" -out "$dir/c.pem" 2>/dev/null
/usr/bin/openssl pkcs12 -export -inkey "$dir/k.pem" -in "$dir/c.pem" -name "$name" -out "$dir/i.p12" -passout env:P12_PASS
security import "$dir/i.p12" -k "$HOME/Library/Keychains/login.keychain-db" -P "$P12_PASS" -x -T /usr/bin/codesign
