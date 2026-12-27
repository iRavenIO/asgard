#!/bin/sh
# The certificate authority of the proof and one certificate for each installation, in a new folder that must not exist.
#   proof/certs.sh <folder> north south
# The keys are secrets of the proof: remove the folder when the Secrets are made.
set -eu
umask 077
dir=$1
shift
mkdir "$dir"
openssl req -x509 -newkey rsa:2048 -nodes -days 30 -subj '/CN=odin proof authority' -keyout "$dir/ca.key" -out "$dir/ca.crt" \
  -addext 'basicConstraints=critical,CA:TRUE' -addext 'keyUsage=critical,keyCertSign' 2> /dev/null
for name in "$@"; do
  host="$name-entry.odin-$name.svc"
  printf 'subjectAltName=DNS:%s,DNS:%s.cluster.local\nextendedKeyUsage=serverAuth\n' "$host" "$host" > "$dir/$name.ext"
  openssl req -newkey rsa:2048 -nodes -subj "/CN=$host" -keyout "$dir/$name.key" -out "$dir/$name.csr" 2> /dev/null
  openssl x509 -req -in "$dir/$name.csr" -CA "$dir/ca.crt" -CAkey "$dir/ca.key" -CAcreateserial -days 30 -extfile "$dir/$name.ext" \
    -out "$dir/$name.crt" 2> /dev/null
done
