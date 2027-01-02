"""The checks of render.sh over the rendered objects of a first installation and of an upgrade."""
import json, re, sys

failed = []


def load(name):
    with open(f"{sys.argv[1]}/{name}") as f:
        return [json.loads(line) for line in f if line.strip()]


def check(good, what):
    print(("ok: " if good else "FAILED: ") + what)
    if not good:
        failed.append(what)


def hook(o):
    return "helm.sh/hook" in o["metadata"].get("annotations", {})


def key(o):
    return o["kind"], o["metadata"]["name"]


install, upgrade, alerts, argo = (load(n) for n in ("install", "upgrade", "alerts", "argo"))

# Helm deletes what was an ordinary object before and is none now, also when a hook has just made it.
gone = {key(o) for o in install if not hook(o)} - {key(o) for o in upgrade if not hook(o)}
needed = set()
for o in upgrade:
    if o["kind"] == "Job":
        spec = o["spec"]["template"]["spec"]
        needed.add(("ServiceAccount", spec.get("serviceAccountName", "default")))
        needed |= {("ConfigMap", v["configMap"]["name"]) for v in spec.get("volumes", []) if "configMap" in v}
check(not gone & needed, f"nothing that a job of the upgrade needs is deleted {sorted(gone & needed)}")
made = {key(o) for o in install}
check(all(n in made for n in needed if n[0] == "ServiceAccount"), "every account of a job is there from the installation")

# A load sends the copy from the file, not from memory, and a new start leaves nothing of the old one in the folder.
keeper = open(__file__.rsplit("/", 2)[0] + "/files/keeper.sh").read()
check("--data-binary" not in keeper and '-X POST -T "$work/copy"' in keeper, "a load does not hold the copy in curl")
check(re.search(r'^rm -f "\$work/db" "\$work/copy"', keeper, re.M) is not None, "the folder of the keeper is emptied at its start")

# A job that finds another job at work is tried again, long enough for the lock of a lost pod.
for o in upgrade:
    if o["kind"] == "Job" and "-upgrade-" in o["metadata"]["name"]:
        rules = o["spec"].get("podFailurePolicy", {}).get("rules", [])
        if o["spec"]["backoffLimit"] < 6 or any(r["action"] == "FailJob" for r in rules):
            check(False, f"{o['metadata']['name']} is tried again after status 2")
            break
else:
    check(True, "a busy upgrade is tried again")

# No job waits for ever: one whose pod cannot be made or started fails too.
specs = {o["metadata"]["name"]: o["spec"] if o["kind"] == "Job" else o["spec"]["jobTemplate"]["spec"]
         for docs in (load("setup"), upgrade, load("disk")) for o in docs if o["kind"] in ("Job", "CronJob")}
endless = sorted(n for n, s in specs.items() if not s.get("activeDeadlineSeconds"))
check(any("-setup-" in n for n in specs) and not endless, f"every job has a deadline {endless}")

# The alert on a failed job names the jobs there are.
exprs = [r["expr"] for o in alerts if o["kind"] == "PrometheusRule" for g in o["spec"]["groups"] for r in g["rules"]]
jobs = [o["metadata"]["name"] for o in alerts if o["kind"] == "Job"]
patterns = [p for e in exprs for p in re.findall(r'job_name=~"([^"]*)"', e)]
missed = [j for j in jobs if not any(re.fullmatch(p, j) for p in patterns)]
check(jobs and not missed, f"a failed job raises the alert {missed}")

# Under Argo CD the database changes only after the backup and expand.
def wave(o):
    return int(o["metadata"].get("annotations", {}).get("argocd.argoproj.io/sync-wave", "0"))


expand = [wave(o) for o in argo if o["kind"] == "Job" and "-upgrade-expand-" in o["metadata"]["name"]]
database = [wave(o) for o in argo if o["kind"] == "StatefulSet"]
check(expand and database and min(database) > max(expand), f"rqlite changes after expand {database} {expand}")

# And before the migrations, which speak to it.
migrations = [wave(o) for o in argo if o["kind"] == "Job" and "-migrate-" in o["metadata"]["name"]]
check(migrations and max(database) < min(migrations), f"rqlite stands before the migrations {database} {migrations}")

# A finished job of an earlier release is no difference for Argo CD: each object whose name or presence follows the release says so.
passing = [o for docs in (install, argo) for o in docs if o["kind"] == "Job" or o["metadata"]["name"].endswith(("-setup", "-upgrade-locked"))]
unmarked = {key(o) for o in passing if o["metadata"].get("annotations", {}).get("argocd.argoproj.io/compare-options") != "IgnoreExtraneous"}
check(passing and not unmarked, f"Argo CD passes over the jobs of earlier releases {sorted(unmarked)}")

# The small data on a disk: one node, a volume, a copy a day, and a watch that waits longer than that.
disk = load("disk")
db = next(o for o in disk if o["kind"] == "StatefulSet")["spec"]
claim = db["volumeClaimTemplates"][0]["spec"]
check(db["replicas"] == 1 and claim["resources"]["requests"]["storage"] == "2Gi" and claim["storageClassName"] == "local", "one node on a volume of its size and class")
check([v["name"] for v in db["template"]["spec"]["volumes"]].count("data") == 0, "the volume is not in memory too")
run = json.dumps(db["template"]["spec"]["containers"])
check("bootstrap-expect" not in run and "-join" not in run, "one node waits for no other")
check('"EVERY", "value": "86400"' in run, "24h is a day")
check('"AT", "value": "29340"' in run, "08:09 is 29340 seconds after midnight")
watch = json.dumps([o for o in disk if o["kind"] == "CronJob"])
check('"MOST", "value": "90000"' in watch, "the watch waits an hour longer than a day")
rules = {r["alert"]: r["expr"] for o in disk if o["kind"] == "PrometheusRule" for g in o["spec"]["groups"] for r in g["rules"] if "alert" in r}
check("OdinSmallDataNodeDown" not in rules and rules["OdinSmallDataStopped"].endswith("< 1"), "the alerts know that there is one node")
sizes = [e["value"] for o in disk if o["kind"] == "Deployment" for c in o["spec"]["template"]["spec"]["containers"] for e in c.get("env", []) if e["name"] == "ODIN_QUEUE_SIZE"]
jobs = [e["value"] for o in disk if o["kind"] == "Job" for c in o["spec"]["template"]["spec"]["containers"] for e in c.get("env", []) if e["name"] == "ODIN_QUEUE_SIZE"]
check(sizes and jobs and set(sizes + jobs) == {"small"}, "every program knows the size of the queue")
db = next(o for o in install if o["kind"] == "StatefulSet")["spec"]
check(db["replicas"] == 3 and "volumeClaimTemplates" not in db and "bootstrap-expect=3" in json.dumps(db), "without a word it is as before: three nodes in memory")

# The file with sign-in providers holds secrets: one service gets it, and only when it is asked for.
def reads(docs):
    return [o["metadata"]["name"].split("heimdall-")[-1] for o in docs if o["kind"] == "Deployment" and "ODIN_SIGNIN_PROVIDERS_FILE" in json.dumps(o)]
check(reads(load("ways")) == ["members"] and reads(install) == [], f"one service reads the sign-in providers: {reads(load('ways'))}")
pod = next(o for o in load("ways") if o["kind"] == "Deployment" and o["metadata"]["name"].endswith("heimdall-members"))["spec"]["template"]["spec"]
check({"providers", "tools"} <= {v["name"] for v in pod["volumes"]} and len({m["mountPath"] for m in pod["containers"][0]["volumeMounts"]}) == len(pod["containers"][0]["volumeMounts"]), "the two files of Heimdall do not hide each other")

# The documents that the deployment names reach the one service that keeps them, and a change of the list starts it anew.
named = load("documents")
holds = [o["metadata"]["name"] for o in named if o["kind"] == "Deployment" and any(v["name"] == "documents" for v in o["spec"]["template"]["spec"].get("volumes", []))]
file = [json.loads(o["data"]["documents.json"]) for o in named if o["kind"] == "ConfigMap" and "documents.json" in o["data"]]
mark = lambda docs: next(o for o in docs if o["kind"] == "Deployment" and o["metadata"]["name"].endswith("odin-config"))["spec"]["template"]["metadata"]["annotations"]["odin/documents"]
check(len(holds) == 1 and holds[0].endswith("odin-config") and file == [[{"label": "Rules", "name": "example.policy"}]] and mark(named) != mark(install), f"one service gets the documents {holds} {file}")
described = [o["metadata"]["name"] for o in named if o["kind"] == "Deployment" and any(e["name"] == "ODIN_USER_ATTRIBUTES_FILE" for c in o["spec"]["template"]["spec"]["containers"] for e in c.get("env", []))]
words = [json.loads(o["data"]["attributes.json"]) for o in named if o["kind"] == "ConfigMap" and "attributes.json" in o["data"]]
check(len(described) == 1 and described[0].endswith("heimdall-members") and words == [[{"label": "Desk", "name": "desk", "type": "boolean"}]], f"one service gets the words of the attributes {described} {words}")

# The clients of the apps reach the same service.
apps = [o["metadata"]["name"] for o in named if o["kind"] == "Deployment" and any(e["name"] == "ODIN_APP_CLIENTS_FILE" for c in o["spec"]["template"]["spec"]["containers"] for e in c.get("env", []))]
clients = [json.loads(o["data"]["clients.json"]) for o in named if o["kind"] == "ConfigMap" and "clients.json" in o["data"]]
check(len(apps) == 1 and apps[0].endswith("heimdall-members") and clients == [[{"id": "cli_example_app", "name": "Example", "redirect_uris": ["org.example.app:/callback"], "direct_signin": True, "own_app": True}]], f"one service gets the clients of the apps {apps} {clients}")
check("app-clients" not in json.dumps(install), "without a word there are none")

# The quota: nothing without a word, both objects with it.
bounds = lambda docs: {o["kind"]: o["spec"] for o in docs if o["kind"] in ("ResourceQuota", "LimitRange")}
check(bounds(install) == {}, "without a word there is no quota")
check(bounds(load("quota")) == {"ResourceQuota": {"hard": {"pods": 50}}, "LimitRange": {"limits": [{"type": "Container"}]}}, f"a quota and a limit range as they stand {bounds(load('quota'))}")

# The guest: nothing of it without a word; with it the objects, the three files of /etc/pi, and its client in Heimdall.
guest = load("guest")
check(not any("pi-roam" in o["metadata"]["name"] for o in install), "without a word there is no guest")
kinds = sorted(o["kind"] for o in guest if o["metadata"]["name"].endswith("-pi-roam"))
check(kinds == ["Deployment", "Ingress", "NetworkPolicy", "PersistentVolumeClaim", "Service"], f"the guest's objects {kinds}")
policy = next(o for o in guest if o["kind"] == "ConfigMap" and o["metadata"]["name"].endswith("-pi-roam-policy"))
files = {name: json.loads(text) for name, text in policy["data"].items()}
check(sorted(files) == ["models.json", "odin.sign-in.json", "pi.json"], f"the guest's three files {sorted(files)}")
check(files["pi.json"] == {"plugins": {"sources": ["dir:/opt/odin-sign-in"]}}, f"the guest's pi.json {files['pi.json']}")
huginn = files["models.json"]["providers"]["huginn"]
check(huginn == {"baseUrl": "http://127.0.0.1:8181/huginn/v1", "apiKey": "!echo none", "api": "openai-completions", "models": [{"id": "claude-sonnet-4-6"}]},
      f"the models of Huginn through the proxy, without a key {huginn}")
check(files["odin.sign-in.json"] == {"baseURL": "https://north-entry.odin-north.svc:8443", "serviceURL": "http://127.0.0.1:8181",
                                     "clientId": "cli_pi_roam", "deviceAccess": "owner", "ownerBinding": "heimdall-owner", "roleGroups": True, "refreshMinutes": 5},
      f"the settings of the plugin {files['odin.sign-in.json']}")
deployment = next(o for o in guest if o["kind"] == "Deployment" and o["metadata"]["name"].endswith("-pi-roam"))["spec"]
pod = deployment["template"]["spec"]
container = pod["containers"][0]
traced = load("saga-guest")
traced_policy = next(o["data"] for o in traced if o["kind"] == "ConfigMap" and o["metadata"]["name"].endswith("-pi-roam-policy"))
check(json.loads(traced_policy["odin.sign-in.json"]) == {**files["odin.sign-in.json"], "saga": True},
      "Saga opt-in only turns the exporter on in the guest's configuration")
traced_pod = next(o["spec"]["template"]["spec"] for o in traced if o["kind"] == "Deployment")
check(not any(v["name"] == "saga-key" for v in pod["volumes"]) and
      next(v["secret"] for v in traced_pod["volumes"] if v["name"] == "saga-key") ==
      {"secretName": "roam-saga-key", "defaultMode": 288, "items": [{"key": "key", "path": "key"}]},
      "the guest mounts a separate Saga credential only when configured")
# Agents run in the container pi-roam, as its user. Whatever can hold a key is mounted in the proxy's container and in no other.
for case, spec in (("without Saga", pod), ("with Saga", traced_pod)):
    boxes = {c["name"]: c for c in spec["initContainers"] + spec["containers"]}
    proxy = boxes["key-proxy"]
    secrets = {v["name"] for v in spec["volumes"] if "secret" in v or "projected" in v}
    held = lambda c: {m["name"] for m in c["volumeMounts"]}
    check(secrets == {"key"} | ({"saga-key"} if case == "with Saga" else set()) and secrets <= held(proxy), f"the proxy holds the keys, {case}: {secrets}")
    check(set(boxes) == {"prepare-data", "key-proxy", "pi-roam"} and not any(held(proxy) & held(c) for n, c in boxes.items() if n != "key-proxy"),
          f"no other container mounts a key, or any volume of the proxy, {case}")
    check(all(m.get("readOnly") for m in proxy["volumeMounts"] if m["name"] != "proxy-tmp") and not any("env" in c and "secret" in json.dumps(c["env"]).lower() or "envFrom" in c for c in boxes.values()),
          f"the keys are read-only, and in no container's environment, {case}")
    check(proxy["securityContext"]["runAsUser"] == 101 != spec["securityContext"]["runAsUser"] and "runAsUser" not in boxes["pi-roam"]["securityContext"]
          and not spec.get("shareProcessNamespace") and not spec.get("hostPID"), f"the proxy has another user and its own processes, {case}")
    check(proxy["restartPolicy"] == "Always" and spec["initContainers"][-1] is proxy, f"the proxy is a sidecar that is up before Pi Roam, {case}")
proxied = {n: next(o["data"]["nginx.conf"] for o in docs if o["kind"] == "ConfigMap" and o["metadata"]["name"].endswith("-pi-roam-proxy")) for n, docs in (("plain", guest), ("traced", traced))}
open_to = {n: re.findall(r"location = (\S+) \{\n\s+if \(\$request_method != (\w+)\) \{ return 405", conf) for n, conf in proxied.items()}
plain = [("/huginn/v1/chat/completions", "POST"), ("/heimdall/v1/users", "GET"), ("/heimdall/v1/groups", "GET")]
check(open_to == {"plain": plain, "traced": plain + [("/saga/v1/spans", "POST")]} and all(c.count("proxy_pass ") == len(open_to[n]) for n, c in proxied.items()),
      f"the proxy opens these routes and no other {open_to}")
check(all(re.findall(r"listen (.*);", c) == ["127.0.0.1:8181"] for c in proxied.values()), "the proxy listens on loopback only")
check(deployment["replicas"] == 1 and deployment["strategy"] == {"type": "Recreate"}, "one copy of the guest, and the old one goes before the new one starts")
check("odin/small-data" not in json.dumps(deployment["template"]["metadata"]["labels"]), "the guest does not reach rqlite")
check(container["args"] == ["server", "--dir", "/data/pi", "--host", "0.0.0.0", "--port", "8080", "--public-host", "roam.example.org"],
      f"the guest's arguments {container['args']}")
probes = [container[probe]["httpGet"] for probe in ("startupProbe", "readinessProbe", "livenessProbe")]
check(all(p["path"] == "/" and {"name": "Host", "value": "roam.example.org"} in p["httpHeaders"] for p in probes), "every probe sends the guest's own host")
mounts = {m["mountPath"]: m for m in container["volumeMounts"]}
check(mounts["/data"].get("subPath") == "pi-roam", f"the guest's data mount {mounts['/data']}")
check(all(mounts.get(f"/etc/pi/{name}") == {"name": "policy", "mountPath": f"/etc/pi/{name}", "subPath": name, "readOnly": True}
          for name in files), "the guest reads each policy as a regular read-only file, not a projected directory symlink")
check(pod["securityContext"]["runAsUser"] == 1000 and container["securityContext"]["readOnlyRootFilesystem"] is True,
      "the guest runs as user 1000 with a read-only root")
init = pod["initContainers"][0]
uploads = mounts.get("/home/node/.local/share/pi/uploads")
check(mounts["/home/node"] == {"name": "data", "mountPath": "/home/node", "subPath": "pi-roam-home"} and not any(v["name"] == "home" for v in pod["volumes"]),
      f"what agents save in their home outlives a start {mounts['/home/node']}")
command = init["command"][-1]
check(-1 < command.find('chmod 00700 "$k"') < command.find("$h /data /uploads; do chmod 00700"), "the vault's key is private again before the initializer loses its way into /data")
check(uploads == {"name": "data", "mountPath": "/home/node/.local/share/pi/uploads", "subPath": "pi-roam-uploads"},
      f"files attached to messages lie on the guest's volume {uploads}")
check(init["volumeMounts"] == [mounts["/data"], {**uploads, "mountPath": "/uploads"}, mounts["/home/node"]] and init["securityContext"]["runAsUser"] == 0
      and init["securityContext"]["capabilities"] == {"drop": ["ALL"], "add": ["CHOWN", "FOWNER"]},
      "only the guest's data and its home are available to the permission initializer")
closed = next(o for o in guest if o["kind"] == "NetworkPolicy" and o["metadata"]["name"].endswith("-pi-roam"))
check(closed["spec"]["podSelector"]["matchLabels"] == deployment["template"]["metadata"]["labels"], "the guest's network policy names the guest's pods")
clients = [json.loads(o["data"]["clients.json"]) for o in guest if o["kind"] == "ConfigMap" and "clients.json" in o.get("data", {})]
check(clients == [[{"id": "cli_pi_roam", "name": "Pi Roam", "redirect_uris": ["https://roam.example.org/_pi-roam/sign-in/odin/callback"],
                    "logout_uris": ["https://roam.example.org/"], "scopes": ["openid", "email", "profile"]}]], f"the guest's client in Heimdall {clients}")
members_policy = next(o["data"] for o in load("members-guest") if o["kind"] == "ConfigMap" and o["metadata"]["name"].endswith("-pi-roam-policy"))
check(json.loads(members_policy["odin.sign-in.json"]) == {**files["odin.sign-in.json"], "deviceAccess": "members"}, "the guest's own machine is the owner's alone, and the members' only when asked")
check(json.loads(members_policy["pi.json"]) == {"plugins": {"sources": ["dir:/opt/odin-sign-in", "dir:/opt/one", "dir:/opt/two"]}}, "more plugins come after the sign-in")
check(json.loads(members_policy["models.json"])["providers"]["huginn"]["models"][0]["cost"]["tiers"][0]["input"] == 0.5, "the price of a model reaches Pi Roam")
muninn = load("muninn-guest")
muninn_policy = next(o["data"] for o in muninn if o["kind"] == "ConfigMap" and o["metadata"]["name"].endswith("-pi-roam-policy"))
check(json.loads(muninn_policy["odin.sign-in.json"]) == {**files["odin.sign-in.json"], "muninn": True}, "Muninn opt-in only turns Muninn on in the guest's configuration")
muninn_clients = [json.loads(o["data"]["clients.json"]) for o in muninn if o["kind"] == "ConfigMap" and "clients.json" in o.get("data", {})]
check(muninn_clients == [[{**clients[0][0], "scopes": ["openid", "email", "profile", "muninn.user"]}]], f"with Muninn the guest's client may ask for muninn.user {muninn_clients}")
readers = [o["metadata"]["name"] for o in guest if o["kind"] == "Deployment" and "ODIN_APP_CLIENTS_FILE" in json.dumps(o)]
check(readers == ["north-heimdall-members"], f"one service reads the guest's client {readers}")

sys.exit(1 if failed else 0)
