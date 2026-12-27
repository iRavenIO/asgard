# Shared by the scripts of this folder. Needs: S3_ENDPOINT, S3_REGION, S3_BUCKET, S3_ACCESS_KEY, S3_SECRET_KEY.
umask 077
work=${WORK:-$(mktemp -d)}
mkdir -p "$work"
printf 'user = "%s:%s"\n' "$S3_ACCESS_KEY" "$S3_SECRET_KEY" > "$work/s3"

# s3 <key> <arguments of curl ...> prints the status, and 000 when the transfer did not end well.
s3() {
  key=$1
  shift
  code=$(curl -s -w '%{http_code}' --max-time 600 -K "$work/s3" --aws-sigv4 "aws:amz:$S3_REGION:s3" "$@" "$S3_ENDPOINT/$S3_BUCKET/$key") || code=000
  echo "$code"
}

# put <key> <file> stores a file; it fails when the store does not take it.
put() {
  status=$(s3 "$1" -o /dev/null -T "$2")
  [ "$status" = 200 ]
}
