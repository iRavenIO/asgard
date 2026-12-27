#!/bin/sh
# Makes the bucket odin-<name> of each installation, and a user odin-<name> who reaches that bucket only.
# Safe to run again. The user of a name that is off the list is disabled; its bucket stays.
# Needs: ENDPOINT, REGION, INSTALLATIONS, /admin/object-store-access-key, /admin/object-store-secret-key,
# /installations/<name>/object-store-secret-key. The routes under /rustfs/admin/ exist in RustFS only.
set -eu
umask 077
work=$(mktemp -d)
printf 'user = "%s:%s"\n' "$(cat /admin/object-store-access-key)" "$(cat /admin/object-store-secret-key)" > "$work/auth"

# call <method> <path> [file of the body] prints the status; the answer is in $work/answer.
call() {
  method=$1 path=$2 body=${3:-}
  set -- -s -o "$work/answer" -w '%{http_code}' --max-time 30 -K "$work/auth" --aws-sigv4 "aws:amz:$REGION:s3" -X "$method"
  if [ -n "$body" ]; then set -- "$@" -H 'Content-Type: application/json' --data-binary "@$body"; fi
  curl "$@" "$ENDPOINT$path" || true
}
need() {
  what=$1 status=$2
  case $status in 2??) ;; *) echo "object store: $what: status $status"; exit 1 ;; esac
}

tries=0
until [ "$(call GET /)" = 200 ]; do
  tries=$((tries + 1))
  if [ "$tries" -gt 100 ]; then echo "object store: no answer to the administrator"; exit 1; fi
  sleep 3
done

for name in $INSTALLATIONS; do
  own=odin-$name
  secret=$(cat "/installations/$name/object-store-secret-key")
  case $secret in *[!A-Za-z0-9_-]* | '') echo "object store: the secret key of $name must be letters, digits, - and _"; exit 1 ;; esac
  status=$(call PUT "/$own")
  # 409: the bucket is there already.
  if [ "$status" != 409 ]; then need "the bucket $own" "$status"; fi

  cat > "$work/policy" <<JSON
{"Version":"2012-10-17","Statement":[
{"Effect":"Allow","Action":["s3:GetBucketLocation","s3:ListBucket","s3:ListBucketMultipartUploads"],"Resource":["arn:aws:s3:::$own"]},
{"Effect":"Allow","Action":["s3:GetObject","s3:PutObject","s3:DeleteObject","s3:AbortMultipartUpload","s3:ListMultipartUploadParts"],"Resource":["arn:aws:s3:::$own/*"]}]}
JSON
  need "the policy $own" "$(call PUT "/rustfs/admin/v3/add-canned-policy?name=$own" "$work/policy")"
  printf '{"secretKey":"%s","status":"enabled"}' "$secret" > "$work/user"
  need "the user $own" "$(call PUT "/rustfs/admin/v3/add-user?accessKey=$own" "$work/user")"
  need "the policy of the user $own" "$(call PUT "/rustfs/admin/v3/set-user-or-group-policy?isGroup=false&policyName=$own&userOrGroup=$own")"
  echo "object store: $name is ready"
done

need "the list of users" "$(call GET /rustfs/admin/v3/list-users)"
for user in $(grep -oE '"odin-[a-z][a-z0-9]{0,15}":' "$work/answer" | tr -d '":'); do
  case " $INSTALLATIONS " in *" ${user#odin-} "*) continue ;; esac
  need "disabling the user $user" "$(call PUT "/rustfs/admin/v3/set-user-status?accessKey=$user&status=disabled")"
  echo "object store: ${user#odin-} is off the list and has no access; its bucket stays"
done
rm -rf "$work"
