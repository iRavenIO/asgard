# The part of local.sh with GUEST, which sources this file once the installation answers. The guest comes with an upgrade, because
# its keys are made in the installation.
GUEST_HOST=roam.north.example.org
g() { k -n odin-north "$@"; }

say "the images of the guest and the entry, with the authority of the proof"
# The guest and its proxy trust public authorities only. Nothing of the chart changes for the proof: the images do.
# with_ca <image> <tag> <how the image takes it>
with_ca() {
  printf 'FROM %s\nUSER 0\nCOPY --chmod=644 ca.crt /proof-ca.crt\n%s\n' "$1" "$3" > "$T/certs/Dockerfile"
  "$ENGINE" build -q -t "localhost/odin-proof/$2" -f "$T/certs/Dockerfile" "$T/certs" > /dev/null
  load "localhost/odin-proof/$2"
  "$ENGINE" image rm "localhost/odin-proof/$2" > /dev/null
}
printf '*\n!ca.crt\n' > "$T/certs/Dockerfile.dockerignore"
with_ca "$(h template north "$charts/odin" -n odin-north -f "$charts/proof/local-north.yaml" -s templates/entry.yaml | sed -n 's/^ *image: *//p' | head -n 1 | tr -d '"')" \
  entry:ca "$(printf 'RUN cat /proof-ca.crt >> /etc/ssl/certs/ca-certificates.crt\nUSER 101')"
guest_ca='ENV NODE_EXTRA_CA_CERTS=/proof-ca.crt
USER 1000'
with_ca "$GUEST" pi-roam:ca "$guest_ca"

say "a model provider with a script"
k create namespace odin-guest-proof
k -n odin-guest-proof create configmap driver --from-file=guest.mjs="$charts/proof/guest.mjs"
k -n odin-guest-proof apply -f - <<END
apiVersion: v1
kind: Service
metadata: {name: driver}
spec: {selector: {app: driver}, ports: [{port: 8080}]}
---
apiVersion: v1
kind: Pod
metadata: {name: driver, labels: {app: driver}}
spec:
  automountServiceAccountToken: false
  containers:
    - name: driver
      image: localhost/odin-proof/pi-roam:ca
      command: [node, /opt/pi-roam/proof/guest.mjs, provider]
      env:
        - {name: BASE, value: "https://north-entry.odin-north.svc"}
        - {name: GUEST, value: "http://north-pi-roam.odin-north.svc:8080"}
        - {name: GUEST_HOST, value: $GUEST_HOST}
        - {name: PROVIDER, value: "http://driver.odin-guest-proof.svc:8080/v1"}
      readinessProbe: {httpGet: {path: /count, port: 8080}, periodSeconds: 2}
      volumeMounts: [{name: driver, mountPath: /opt/pi-roam/proof}]
  volumes: [{name: driver, configMap: {name: driver}}]
END
k -n odin-guest-proof wait --for=condition=ready pod/driver --timeout 10m
drive() { k -n odin-guest-proof exec -i driver -- node /opt/pi-roam/proof/guest.mjs "$@"; }
member_password=$(r)
people="{\"owner\":\"$owner_password\",\"member\":\"$member_password\"}"

say "the keys of the guest, made by the owner of the installation"
made=$(echo "$people" | drive keys)
for one in service saga; do
  echo "$made" | sed -n "s/.*\"$one\":\"\([^\"]*\)\".*/key=\1/p" | secret odin-north "guest-$one"
done
made=

say "the guest is installed"
# A JSON list, because --set knows no list of maps in one word.
guest_values="--set guests.piRoam.enabled=true,guests.piRoam.host=$GUEST_HOST,guests.piRoam.image=localhost/odin-proof/pi-roam:ca
  --set guests.piRoam.keySecretName=guest-service,guests.piRoam.sagaKeySecretName=guest-saga,guests.piRoam.ingress.enabled=false
  --set guests.piRoam.volume.size=1Gi,images.entry=localhost/odin-proof/entry:ca
  --set-json=guests.piRoam.models=[{\"id\":\"proof-name\",\"contextWindow\":128000,\"maxTokens\":4096}]"
# shellcheck disable=SC2086 # words on purpose
guest_upgrade() { upgrade $guest_values "$@"; }
pvc() { g get pvc north-pi-roam -o 'jsonpath={.metadata.uid} {.status.phase}'; }
in_guest() { g exec deploy/north-pi-roam -c pi-roam -- "$@"; }
# What needs no sign-in: the pod, the proxy, the mounts.
guest_stands() {
  g rollout status deployment/north-pi-roam --timeout 10m
  g get pods -l app.kubernetes.io/name=pi-roam
  [ "$(g get pod -l app.kubernetes.io/name=pi-roam -o 'jsonpath={.items[*].status.initContainerStatuses[?(@.name=="key-proxy")].ready}')" = true ] ||
    stop "the key proxy is not ready"
  in_guest sh -euc '
    [ "$(id -u)" = 1000 ]
    [ "$(stat -c "%a %u" /data)" = "700 1000" ]
    [ ! -e /run/keys ]
    for file in pi.json models.json odin.sign-in.json; do
      [ -r "/etc/pi/$file" ]
      if [ -w "/etc/pi/$file" ]; then echo "/etc/pi/$file can be written"; exit 1; fi
    done
    if touch /opt/proof 2> /dev/null; then echo "the root can be written"; exit 1; fi' || stop "the mounts of the guest are not as they should be"
  # Through the proxy: what the guest needs answers, and nothing else of the installation does.
  in_guest node -e '
    const ask = (method, path) => fetch("http://127.0.0.1:8181" + path, { method }).then(({ status }) => status);
    Promise.all([ask("GET", "/healthz"), ask("GET", "/heimdall/v1/users?limit=1"), ask("GET", "/heimdall/v1/keys"), ask("GET", "/huginn/v1/chat/completions")])
      .then((got) => { console.log("guest: the key proxy answers " + got); process.exit(String(got) === "200,200,404,405" ? 0 : 1); });' || stop "the key proxy does not answer as it should"
}
guest_upgrade
revision=$(h status north -n odin-north -o json | sed 's/.*"version": *\([0-9]*\).*/\1/')
guest_stands
volume=$(pvc)

say "people, a model call, a run in Saga, and who reaches the machine"
echo "$people" | drive use

say "a new pod keeps the sign-in, the conversation and the attached file"
g delete pod -l app.kubernetes.io/name=pi-roam --wait --timeout 5m
guest_stands
drive kept

say "the volume outlives an upgrade and the way back"
guest_upgrade --set guests.piRoam.refreshMinutes=4
guest_stands
drive kept
h rollback north "$revision" -n odin-north --force-conflicts --timeout 15m --wait
ready
guest_stands
[ "$(pvc)" = "$volume" ] || stop "the volume is another one: $(pvc), before $volume"
drive kept

say "the guest is proven; what follows is the copy of its volume"
# The chart makes no copy of this volume. The guest stops for a copy: its stores are SQLite, and the key of its vault has to
# belong to them. The mode and the owner of each file come along, because Pi Roam refuses others.
guest_stops() {
  g scale deployment north-pi-roam --replicas=0
  g wait --for=delete pod -l app.kubernetes.io/name=pi-roam --timeout 5m
}
# A pod that holds the volume while the guest is away, and a command in it.
volume_pod() {
  g apply -f - <<END
apiVersion: v1
kind: Pod
metadata: {name: guest-volume}
spec:
  automountServiceAccountToken: false
  containers:
    - name: volume
      image: localhost/odin-proof/pi-roam:ca
      command: [sleep, infinity]
      securityContext: {runAsUser: 0}
      volumeMounts: [{name: data, mountPath: /volume}]
  volumes: [{name: data, persistentVolumeClaim: {claimName: north-pi-roam}}]
END
  g wait --for=condition=ready pod/guest-volume --timeout 5m
}
on_volume() { g exec -i guest-volume -- "$@"; }
volume_pod_ends() { g delete pod guest-volume --grace-period=1 --wait; }
guest_stops
volume_pod
on_volume tar -C /volume -cpf - --numeric-owner pi-roam pi-roam-uploads > "$T/pi-roam.tar"
# A stream that was cut off is no backup.
tar -tf "$T/pi-roam.tar" > "$T/pi-roam.list" || stop "the copy of the volume is not whole"
there=$(on_volume sh -c 'cd /volume && find pi-roam pi-roam-uploads -type f | wc -l' | tr -d ' ')
copied=$(grep -vc '/$' "$T/pi-roam.list")
[ "$copied" -ge "$there" ] || stop "the copy holds $copied files, the volume $there"
echo "local: the backup holds $copied files, $(wc -c < "$T/pi-roam.tar" | tr -d ' ') bytes"
volume_pod_ends
g scale deployment north-pi-roam --replicas=1
g rollout status deployment/north-pi-roam --timeout 10m
drive change
guest_stops
g delete pvc north-pi-roam --timeout 5m
h get manifest north -n odin-north |
  awk '/^---/ { if (claim) printf "%s", one; one = ""; claim = 0; next } { one = one $0 "\n" } /^kind: PersistentVolumeClaim/ { claim = 1 } END { if (claim) printf "%s", one }' |
  g create -f -
volume_pod
on_volume tar -C /volume -xpf - --numeric-owner < "$T/pi-roam.tar"
volume_pod_ends
g scale deployment north-pi-roam --replicas=1
guest_stands
[ "$(pvc)" != "$volume" ] || stop "the volume was not lost"
drive kept
