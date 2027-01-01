# Starts the proxy that holds the keys of a guest. Each key, KEYS/<name>/key, becomes the variable $<name>_authorization of
# nginx in a file only this container has. They are read again while the proxy runs, so a replaced Secret needs no new pod.
# What it says never holds a key. KEYS, MAPS and EVERY are for the tests, as are those of entry.sh, which it ends with.
set -eu
umask 077
keys=${KEYS:-/run/keys}
maps=${MAPS:-/tmp/keys.conf}
read_keys() {
  for folder in "$keys"/*; do
    name=${folder##*/}
    key=$(sed -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//' "$folder/key") || return 1
    case $key in
      '' | *[!A-Za-z0-9._~+/=-]*) echo "the key $name is empty or holds a character that no key has" >&2; return 1 ;;
    esac
    printf 'map "" $%s_authorization { default "Bearer %s"; }\n' "$name" "$key"
  done
}
read_keys > "$maps"
while sleep "${EVERY:-30}" && kill -0 $$; do
  if read_keys > "$maps.new" && ! cmp -s "$maps.new" "$maps"; then
    mv "$maps.new" "$maps"
    nginx -c "${OUT:-/tmp/nginx.conf}" -e /dev/stderr -s reload
  fi
done &
exec sh "$(dirname "$0")/entry.sh"
