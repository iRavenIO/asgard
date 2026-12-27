#!/bin/sh
# Copies the data of the key service to the object store, one copy for each day of the week. The copy is sealed: without the
# unseal key nobody can read it.
# Needs: ENDPOINT, S3_ENDPOINT, REGION, BUCKET, /admin/object-store-access-key, /admin/object-store-secret-key,
# /var/run/secrets/key-service/token.
set -eu
umask 077
work=$(mktemp -d)
login="{\"role\":\"backup\",\"jwt\":\"$(cat /var/run/secrets/key-service/token)\"}"
printf '%s' "$login" > "$work/login"
curl -sSf --max-time 30 -o "$work/answer" --data-binary "@$work/login" "$ENDPOINT/v1/auth/odin-stores/login"
printf 'X-Vault-Token: %s\n' "$(grep -oE '"client_token": *"[^"]+"' "$work/answer" | cut -d '"' -f 4)" > "$work/auth"
curl -sSf --max-time 600 -H "@$work/auth" -o "$work/data" "$ENDPOINT/v1/sys/storage/raft/snapshot"
if [ ! -s "$work/data" ]; then echo "key service: the copy is empty"; exit 1; fi

printf 'user = "%s:%s"\n' "$(cat /admin/object-store-access-key)" "$(cat /admin/object-store-secret-key)" > "$work/s3"
s3() { curl -s -o /dev/null -w '%{http_code}' --max-time 600 -K "$work/s3" --aws-sigv4 "aws:amz:$REGION:s3" "$@"; }
status=$(s3 -X PUT "$S3_ENDPOINT/$BUCKET")
# In a store of a cloud the key may be allowed to write into the bucket and not to make one: the upload decides.
case $status in 200 | 409) ;; *) echo "key service: the bucket $BUCKET was not made, status $status; it must be there" ;; esac
key=$(date -u +%u).snap
status=$(s3 -T "$work/data" "$S3_ENDPOINT/$BUCKET/$key")
if [ "$status" != 200 ]; then echo "key service: the object store answers $status"; exit 1; fi
echo "key service: copied, $(wc -c < "$work/data") bytes, as $BUCKET/$key"
rm -rf "$work"
