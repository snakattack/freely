#!/usr/bin/env bash
set -euo pipefail
umask 077

fixture_dir="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
files=(
  synthetic_openssh.pem
  synthetic_openssh_encrypted.pem
  synthetic_rsa.pem
  synthetic_rsa_encrypted.pem
  synthetic_ec.pem
  synthetic_ec_encrypted.pem
)

command -v ssh-keygen >/dev/null
command -v openssl >/dev/null

for file in "${files[@]}"; do
  if [[ -e "$fixture_dir/$file" || -L "$fixture_dir/$file" ]]; then
    printf 'Refusing to overwrite %s\n' "$fixture_dir/$file" >&2
    exit 1
  fi
done

temporary_dir="$(mktemp -d "${TMPDIR:-/tmp}/freely-ssh-fixtures.XXXXXXXX")"
trap 'rm -rf -- "$temporary_dir"' EXIT

ssh-keygen -q -t ed25519 -N '' -C synthetic-fixture \
  -f "$temporary_dir/synthetic_openssh.pem"
cp -- "$temporary_dir/synthetic_openssh.pem" \
  "$temporary_dir/synthetic_openssh_encrypted.pem"
ssh-keygen -q -p -P '' -N synthetic-passphrase -Z aes256-ctr \
  -f "$temporary_dir/synthetic_openssh_encrypted.pem" >/dev/null

ssh-keygen -q -t rsa -b 2048 -m PEM -N '' -C synthetic-fixture \
  -f "$temporary_dir/synthetic_rsa.pem"
openssl rsa -traditional -aes256 -passout pass:synthetic-passphrase \
  -in "$temporary_dir/synthetic_rsa.pem" \
  -out "$temporary_dir/synthetic_rsa_encrypted.pem"

ssh-keygen -q -t ecdsa -b 256 -m PEM -N '' -C synthetic-fixture \
  -f "$temporary_dir/synthetic_ec.pem"
openssl ec -aes256 -passout pass:synthetic-passphrase \
  -in "$temporary_dir/synthetic_ec.pem" \
  -out "$temporary_dir/synthetic_ec_encrypted.pem"

set -o noclobber
for file in "${files[@]}"; do
  cat -- "$temporary_dir/$file" > "$fixture_dir/$file"
done

printf 'Generated six synthetic SSH fixtures in %s\n' "$fixture_dir"
