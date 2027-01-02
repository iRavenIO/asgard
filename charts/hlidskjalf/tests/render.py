"""The render tests of charts/hlidskjalf. Every rendered Application is also given to the chart it names."""
import copy, re, json, pathlib, shutil, subprocess, sys, tempfile
import yaml

CHART = pathlib.Path(__file__).resolve().parent.parent
CHARTS = CHART.parent
failed = 0


def helm(chart, values, name="hlidskjalf", namespace="argocd", args=()):
    with tempfile.NamedTemporaryFile("w", suffix=".yaml") as f:
        yaml.safe_dump(values, f)
        f.flush()
        r = subprocess.run(["helm", "template", name, str(chart), "-n", namespace, "-f", f.name, *args], capture_output=True, text=True)
    return r.returncode, [d for d in yaml.safe_load_all(r.stdout)] if r.returncode == 0 else [], r.stderr


def check(what, true, detail=""):
    global failed
    print(("ok: " if true else "FAILED: ") + what + ("" if true else f"\n  {detail}"))
    failed += not true


def apps(values, args=()):
    code, docs, err = helm(CHART, values, args=args)
    if code:
        raise SystemExit(f"FAILED: a good file does not render: {err}")
    return {d["metadata"]["name"]: d for d in docs if d}


def refused(what, values, text):
    code, _, err = helm(CHART, values)
    check(f"refused: {what}", code != 0 and text in err, err or "it rendered")


def given(app):
    return yaml.safe_load(app["spec"]["source"]["helm"]["values"])


def child(app):
    """The objects that Argo CD makes of an Application, with the chart of this folder."""
    s = app["spec"]
    chart = CHARTS / (s["source"].get("chart") or pathlib.PurePath(s["source"]["path"]).name)
    code, docs, err = helm(chart, given(app), s["source"]["helm"]["releaseName"], s["destination"]["namespace"])
    if code:
        return None, err
    return sorted((json.dumps(d, sort_keys=True) for d in docs if d)), ""


three = yaml.safe_load((CHART / "examples/three.yaml").read_text())


def one(**more):
    v = copy.deepcopy(three)
    v["installations"] = [{**v["installations"][0], **more}]
    return v


# No installation.
none = apps({**three, "installations": []})
check("no installation: only the stores", list(none) == ["hlidskjalf-stores"] and given(none["hlidskjalf-stores"])["installations"] == [])
check("no installation: charts/stores takes it", child(none["hlidskjalf-stores"])[0] is not None, child(none["hlidskjalf-stores"])[1])

# One.
got = apps(one())
check("one installation", list(got) == ["hlidskjalf-stores", "odin-north"], list(got))

# Three, and the same objects as the files written by hand.
got = apps(three)
check("three installations side by side", len(got) == 4)
for name in ("north", "south", "east"):
    hand = yaml.safe_load((CHARTS / f"odin/installations/{name}.yaml").read_text())
    _, docs, err = helm(CHARTS / "odin", hand, name, name)
    want = sorted(json.dumps(d, sort_keys=True) for d in docs if d)
    made, why = child(got[f"odin-{name}"])
    check(f"{name}: the same {len(want)} objects as charts/odin/installations/{name}.yaml", bool(want) and made == want, err or why)
hand = yaml.safe_load((CHART / "tests/stores-of-three.yaml").read_text())
_, docs, err = helm(CHARTS / "stores", hand, "stores", "stores")
want = sorted(json.dumps(d, sort_keys=True) for d in docs if d)
made, why = child(got["hlidskjalf-stores"])
check(f"the stores: the same {len(want)} objects as a list written by hand", bool(want) and made == want, err or why)

# What keeps installations and their data apart.
check("no Application has a finalizer, so taking one off the list deletes nothing", all("finalizers" not in a["metadata"] for a in got.values()))
wave = lambda a: int(a["metadata"]["annotations"]["argocd.argoproj.io/sync-wave"])
check("the stores come before the installations", all(wave(a) > wave(got["hlidskjalf-stores"]) for n, a in got.items() if n != "hlidskjalf-stores"))
fewer = apps({**three, "installations": three["installations"][:2]})
check("one taken off the list changes no other installation", all(fewer[n] == got[n] for n in ("odin-north", "odin-south")) and "odin-east" not in fewer)

# One release after the other.
v = copy.deepcopy(three)
v["installations"][1]["release"] = "0.6.0"
later = apps(v)
check("an installation with its own release: its chart and images follow", later["odin-south"]["spec"]["source"]["targetRevision"] == "0.6.0" and given(later["odin-south"])["release"] == "0.6.0")
check("the others stay as they are", all(later[n] == got[n] for n in got if n != "odin-south"))
sha = lambda c: "sha256:" + c * 64
# The way of the README: the releases are written down, the common one goes up, then one installation after the other.
start = copy.deepcopy(three)
start["images"]["digests"] = {"0.5.2": {"odin": sha("a")}}
for i in start["installations"]:
    i["release"] = "0.5.2"
begun = apps(start)
start["release"] = "0.6.0"
start["images"]["digests"]["0.6.0"] = {"odin": sha("b")}
raised = apps(start)
check("raising the common release changes no installation", all(begun[n] == raised[n] for n in begun if n != "hlidskjalf-stores") and raised["hlidskjalf-stores"]["spec"]["source"]["targetRevision"] == "0.6.0")
start["installations"][1]["release"] = "0.6.0"
moved = apps(start)
check("then one moves alone, with the digests of its release", given(moved["odin-south"])["images"]["digests"] == {"odin": sha("b")} and all(moved[n] == raised[n] for n in raised if n != "odin-south"))
v = copy.deepcopy(three)
v["images"]["digests"] = {"0.5.2": {"odin": sha("a")}}
v["common"]["logLevel"] = "info"
v["common"]["scheduling"] = {"nodeSelector": {"a": "b"}}
before = apps(v)
v["installations"][0]["values"] = {"images": {"digests": {"odin": sha("c"), "saga": sha("d")}}, "scheduling": {"nodeSelector": {"a": "own", "c": "d"}}, "entry": {"copies": 5}, "stores": {"cache": {"tls": True}}}
after = apps(v)
check("the values of one installation reach no other", after["odin-north"] != before["odin-north"] and all(before[n] == after[n] for n in before if n != "odin-north"))
v = copy.deepcopy(three)
v["charts"] = {"repoURL": "https://git.example.org/asgard.git", "path": "charts", "revision": "v0.5.2"}
s = apps(v)["odin-north"]["spec"]["source"]
check("charts from git", s["path"] == "charts/odin" and s["repoURL"] == v["charts"]["repoURL"] and s["targetRevision"] == "v0.5.2" and "chart" not in s)
v["installations"][0].update(release="0.6.0", revision="v0.6.0")
x = apps(v)
check("charts from git: one installation moves alone", x["odin-north"]["spec"]["source"]["targetRevision"] == "v0.6.0" and all(x[n]["spec"]["source"]["targetRevision"] == "v0.5.2" for n in x if n != "odin-north"))

# The first installation, and installed.
new, old = given(apps(one())["odin-north"]), given(apps(one(installed=True))["odin-north"])
check("first installation: setup runs, no step of an upgrade", new["setup"]["enabled"] and "upgrade" not in new and "rqlite" not in new)
check("installed: upgrade.hooks, rqlite.expectData, no setup", old["upgrade"]["hooks"] == "always" and old["rqlite"]["expectData"] is True and old["setup"]["enabled"] is False)
jobs = lambda docs: {json.loads(d)["metadata"]["name"].rsplit("-", 1)[0] for d in docs if json.loads(d)["kind"] == "Job"}
a, b = child(apps(one())["odin-north"])[0], child(apps(one(installed=True))["odin-north"])[0]
check("the jobs of both", "north-setup" in jobs(a) and "north-upgrade-check" not in jobs(a) and "north-setup" not in jobs(b) and "north-upgrade-check" in jobs(b), (jobs(a), jobs(b)))
v = one()
del v["installations"][0]["owner"], v["installations"][0]["values"]
made, why = child(apps(v)["odin-north"])
check("an installed one never runs setup again", "north-setup" not in jobs(child(apps(one(installed=True, values={"setup": {"again": True, "settings": {"odin.brand.name": "N"}}}))["odin-north"])[0]))
# Built again from the copies in the bucket: no upgrade step may stand before the database, and an empty one is refused.
v = one(values={"rqlite": {"expectData": True}}, products={"yggdrasil": False})
del v["installations"][0]["owner"]
x = apps(v)["odin-north"]
made, why = child(x)
check("built again from its copies", made is not None and given(x)["rqlite"]["expectData"] is True and not {"north-setup", "north-upgrade-check"} & jobs(made), why)

# Kubernetes refuses a changed pod of a Job, so whatever changes the pod must change the name.
specs = lambda docs: {json.loads(d)["metadata"]["name"]: json.loads(d)["spec"] for d in docs if json.loads(d)["kind"] == "Job"}
for installed in (False, True):
    was = specs(child(apps(one(installed=installed))["odin-north"])[0])
    for what, change in {
        "logLevel": {"logLevel": "debug"}, "scheduling": {"scheduling": {"nodeSelector": {"a": "b"}}}, "caConfigMapName": {"caConfigMapName": "ca"},
        "registry": {"images": {"registry": "other.example.org/x"}}, "pullSecretName": {"images": {"pullSecretName": "pull"}},
        "upgrade": {"upgrade": {"deadlineSeconds": 1600, "workSize": "2Gi"}}, "lockedSettings": {"lockedSettings": {"odin.a": "b"}},
        "stores": {"stores": {"cache": {"tls": True}}}, "setup secret": {"setup": {"secretName": "other"}}, "products": {"products": {"huginn": {"services": {"meter": {"copies": 1}}}}},
        "entry": {"entry": {"copies": 1}}, "rqlite": {"rqlite": {"backupEvery": "2m"}}, "tools": {"toolClientsSecretName": "tools"}, "network": {"networkPolicy": {"enabled": False}},
    }.items():
        now, why = child(apps(one(installed=installed, values=change))["odin-north"])
        same = [n for n, spec in (specs(now) if now else {}).items() if n in was and was[n] != spec]
        check(f"a change of {what}, installed: {installed}: no job keeps its name with another pod", now is not None and not same, why or same)
check("without an owner a person installs in the browser", made is not None and "north-setup" not in jobs(made), why)

# Each product off.
for product in ("huginn", "saga", "muninn", "yggdrasil", "draupnir"):
    for installed in (False, True):
        more = {"frontEnd": "http://web.north.svc:3000"} if product == "draupnir" else {}
        made, why = child(apps(one(products={product: False}, installed=installed, **more))["odin-north"])
        there = any(json.loads(d)["kind"] == "Deployment" and json.loads(d)["metadata"]["name"].startswith(f"north-{product}-") for d in made or [])
        check(f"without {product}, installed: {installed}", made is not None and not there, why)

# Values.
v = one(values={"entry": {"ingress": {"enabled": False}, "copies": 1}, "rqlite": {"backupEvery": "2m"}})
v["common"]["entry"]["copies"] = 3
x = given(apps(v)["odin-north"])
check("values of one installation win over the common ones, also false", x["entry"]["ingress"]["enabled"] is False and x["entry"]["copies"] == 1 and x["entry"]["from"])
v = one(values={"lockedSettings": {"odin.brand.name": "Locked"}})
check("a locked setting is not given to setup again", "odin.brand.name" not in given(apps(v)["odin-north"])["setup"]["settings"])
v = one(grafana=True, namespace="elsewhere")
x = apps(v)
check("grafana and the namespace reach charts/stores", given(x["hlidskjalf-stores"])["installations"] == [{"name": "north", "namespace": "elsewhere", "secretName": "north-odin", "grafana": True}] and x["odin-north"]["spec"]["destination"]["namespace"] == "elsewhere")
v = one()
v["stores"] = {"namespace": "shared", "valkey": {"enabled": False, "outside": {"nodes": "a.example:6379 b.example:6379"}}, "nats": {"enabled": False, "outside": {"address": "tls://q.example:4222"}},
               "keyService": {"enabled": False, "outside": {"address": "https://keys.example"}}, "objectStore": {"enabled": False, "outside": {"address": "https://s3.example"}},
               "clickhouse": {"enabled": False, "outside": {"address": "https://ch.example:8443"}}}
v["common"]["stores"] = {"traceStore": {"endpoint": "ch.example:9440", "secure": True}}
refused("an object store of your own without a key", v, "objectStore.bucket and objectStore.accessKey")
v["installations"][0]["objectStore"] = {"bucket": "own-files", "accessKey": "own-id"}
x = apps(v)
want = {"cache": {"address": "a.example:6379,b.example:6379"}, "queue": {"address": "tls://q.example:4222"}, "keyService": {"address": "https://keys.example", "outside": True},
        "objectStore": {"endpoint": "https://s3.example", "bucket": "own-files", "accessKey": "own-id"}, "traceStore": {"endpoint": "ch.example:9440", "secure": True}}
check("stores of your own", given(x["odin-north"])["stores"] == want and child(x["odin-north"])[0] is not None and child(x["hlidskjalf-stores"])[0] is not None, given(x["odin-north"])["stores"])
bare = {**v, "common": {"entry": v["common"]["entry"]}}

# How long things stay: one place, locked, with an installation's own numbers, and nothing of a product that is off.
v = one(products={"muninn": False}, keep={"traceDays": 2}, installed=True)
v["keep"] = {"traceDays": 1, "traceFactsDays": 1, "eventDays": 30, "versionDays": 5, "backupDays": 3, "logDays": 1}
x = apps(v)
g = given(x["odin-north"])
check("the days are locked settings", g["lockedSettings"] == {"saga.keep.content_days": 2, "saga.keep.facts_days": 1, "odin.events.keep_days": 30}, g.get("lockedSettings"))
check("the days of the backups stand beside expectData", g["rqlite"] == {"keepDays": 3, "expectData": True}, g["rqlite"])
check("the days of the logs reach ClickHouse", given(x["hlidskjalf-stores"])["clickhouse"] == {"logDays": 1} and child(x["odin-north"])[0] is not None and child(x["hlidskjalf-stores"])[0] is not None)
v["common"]["lockedSettings"] = {"odin.events.keep_days": 60}
check("a locked setting written out wins", given(apps(v)["odin-north"])["lockedSettings"]["odin.events.keep_days"] == 60)
refused("events for less than 30 days", {**v, "keep": {"eventDays": 1}}, "eventDays")
refused("days of the shared logs in an entry", one(keep={"logDays": 1}), "logDays")

# Only the object store outside: no RustFS, and the backup of the key service goes there too.
v = one(values={"stores": {"objectStore": {"bucket": "own-files", "accessKey": "own-id"}}})
v["stores"] = {"objectStore": {"enabled": False, "region": "eu-1", "outside": {"address": "https://s3.example"}}, "keyService": {"backup": {"bucket": "own-keys"}}, "nats": {"nodes": 1, "roomOfEach": "small", "storage": "2Gi"}}
x = apps(v)
made = [json.loads(d) for d in child(x["hlidskjalf-stores"])[0]]
copy_job = next(json.dumps(d) for d in made if d["kind"] == "CronJob" and "key-service" in d["metadata"]["name"])
check("without RustFS nothing of it is made", not [d["metadata"]["name"] for d in made if d["metadata"]["name"].startswith("stores-object-store")])
check("the key service is copied to the store of your own", '"https://s3.example"' in copy_job and '"own-keys"' in copy_job and '"eu-1"' in copy_job, copy_job)
check("the small queue reaches the programs and the server", given(x["odin-north"])["stores"]["queue"].get("size") == "small" and "max_file: 1712324608" in json.dumps(made))
with tempfile.TemporaryDirectory() as folder:
    # A release with more streams changes only this number, and the nodes read their file at the start.
    other = shutil.copytree(CHARTS / "stores", pathlib.Path(folder) / "stores")
    helpers = other / "templates/_helpers.tpl"
    helpers.write_text(helpers.read_text().replace("1712324608", "1712324609"))
    source = x["hlidskjalf-stores"]
    code, later, err = helm(other, given(source), source["spec"]["source"]["helm"]["releaseName"], source["spec"]["destination"]["namespace"])
    marks = [next((d["spec"]["template"]["metadata"]["annotations"]["odin/config"] for d in docs
                   if d and d["kind"] == "StatefulSet" and d["metadata"]["name"] == "stores-nats"), "") for docs in (made, later)]
    check("another limit of the queue restarts its nodes", code == 0 and all(marks) and marks[0] != marks[1], err or str(marks))
v["stores"]["nats"]["storage"] = "1Gi"
refused("a small queue still too small", v, "stores.nats.storage")

# The stores: an address inside the cluster, their namespace, the region.
v = one()
v["stores"] = {"namespace": "shared", "objectStore": {"region": "eu-1"}}
x = given(apps(v)["odin-north"])["stores"]
check("the addresses follow the namespace of the stores", x == {"cache": {"address": "stores-valkey.shared.svc:6379"}, "queue": {"address": "nats://stores-nats.shared.svc:4222"},
      "keyService": {"address": "http://stores-key-service.shared.svc:8200"}, "objectStore": {"endpoint": "http://stores-object-store.shared.svc:9000", "region": "eu-1"}, "traceStore": {"endpoint": "stores-clickhouse.shared.svc:9000"}}, x)
services = {json.loads(d)["metadata"]["name"] for d in child(got["hlidskjalf-stores"])[0] if json.loads(d)["kind"] == "Service"}
check("the services behind the addresses are there", {"stores-valkey", "stores-nats", "stores-key-service", "stores-object-store", "stores-clickhouse"} <= services, services)


def objects(values, kind):
    return [d for d in map(json.loads, child(apps(values)["hlidskjalf-stores"])[0]) if d["kind"] == kind]


v = one()
v["stores"] = {"nats": {"enabled": False, "outside": {"address": "nats://q.example:4222"}}, "networkPolicy": {"enabled": False}}
w = copy.deepcopy(v)
w["installations"][0]["grafana"] = True
plain = lambda x: [d for k in ("ConfigMap", "StatefulSet") for d in objects(x, k)]
check("every change of the list shows in an object that is no hook", plain(v) != plain(w))
nats = lambda x: [d["spec"]["template"] for d in objects(x, "StatefulSet") if d["metadata"]["name"] == "stores-nats"]
check("grafana does not restart the queue", nats(one()) == nats(one(grafana=True)) and nats(one()))

# The Application itself.
v = copy.deepcopy(three)
v["argocd"] = {"project": "odin", "server": "https://other.example", "automated": True}
v["images"]["pullSecretName"] = "pull"
v["charts"]["repoURL"] = "oci://registry.example.org/charts"
x = apps(v)
for n, a in x.items():
    s = a["spec"]
    check(f"{n}: where it goes and how it syncs", a["metadata"]["namespace"] == "argocd" and s["project"] == "odin" and s["destination"]["server"] == "https://other.example"
          and s["source"]["repoURL"] == "registry.example.org/charts" and s["syncPolicy"] == {"automated": {"prune": True, "selfHeal": False}, "syncOptions": ["CreateNamespace=true"],
          "retry": {"limit": 5, "backoff": {"duration": "30s", "factor": 2, "maxDuration": "10m"}}}, s)
check("the Secret for pulling images", given(x["odin-north"])["images"]["pullSecretName"] == "pull")
v["argocd"]["automated"] = False
check("without automated a person syncs", all(a["spec"]["syncPolicy"] == {"syncOptions": ["CreateNamespace=true"]} for a in apps(v).values()))
made, why = child(apps(one(values={"rqlite": {"passOver": 1234567}}))["odin-north"])
check("a large number stays a number", made is not None and any('"name": "PASS_OVER", "value": "1234567"' in d for d in made), why)

# The small profile, for three installations with every product: its sums are those of README.md.
UNIT = {"Mi": 1, "Gi": 1024}
mib = lambda x: int(x[:-2]) * UNIT[x[-2:]]


def onto(base, over):
    return {**base, **{k: onto(base[k], v) if isinstance(v, dict) and isinstance(base.get(k), dict) else v for k, v in over.items()}}


def sums(docs):
    disk = asked = most = 0
    for d in map(json.loads, docs):
        if d["kind"] not in ("Deployment", "StatefulSet"):
            continue
        n = d["spec"]["replicas"]
        disk += n * sum(mib(c["spec"]["resources"]["requests"]["storage"]) for c in d["spec"].get("volumeClaimTemplates", []))
        for c in d["spec"]["template"]["spec"]["containers"]:
            asked += n * mib(c["resources"]["requests"]["memory"])
            most += n * mib(c["resources"]["limits"]["memory"])
    return disk, asked, most


small = apps(onto(yaml.safe_load((CHART / "profiles/small.yaml").read_text()), three))
made = {n: child(a) for n, a in small.items()}
check("the small profile renders", all(m is not None for m, _ in made.values()), [w for _, w in made.values()])
of_stores, of_one = sums(made["hlidskjalf-stores"][0]), sums(made["odin-north"][0])
print(f"   small profile, MiB (disk, memory asked, memory at most): stores {of_stores}, each installation {of_one}")
check("the small profile fits 45 GiB of disk with room for images", of_stores[0] + 3 * of_one[0] <= 35 * 1024)
copies = {d["metadata"]["name"]: d["spec"]["replicas"] for d in map(json.loads, made["odin-north"][0]) if d["kind"] == "Deployment"}
check("one copy of each service", set(copies.values()) == {1}, copies)

# Every refusal, with its reason in words.


def two(**more):
    v = copy.deepcopy(three)
    v["installations"][1].update(more)
    return v


refused("a trace store outside without its native address", bare, "traceStore.endpoint")
refused("a repeated name", two(name="north"), "the name north is there twice")
refused("a repeated host", two(host="NORTH.example.org"), "the same host")
refused("a repeated host with a port", two(host="north.example.org:8443"), "the same host")
refused("a repeated tenantID", two(tenantID=three["installations"][0]["tenantID"]), "the same tenantID")
refused("a repeated namespace", two(namespace="north"), "namespace north")
refused("the namespace of the stores", two(name="stores"), "namespace stores")
refused("the namespace of Argo CD", two(namespace="argocd"), "namespace argocd")
for bad in ("North", "1north", "north-one", "a" * 17, "admin", "default"):
    refused(f"the name {bad}", two(name=bad), "s name is 1 to 16 lower-case letters")
refused("a host with https://", two(host="https://a.example.org"), "HELP: host")
refused("a wrong tenantID", two(tenantID="tnt_1"), "HELP: tenantID")
refused("a release two minors ahead", two(release="0.7.0"), "more than one minor release")
refused("a release two minors behind", two(release="0.3.9"), "more than one minor release")
refused("a release of a later major", two(release="1.1.0"), "more than one minor release")
refused("a release with a v", two(release="v0.5.2"), "release")
refused("no draupnir and no front end", one(products={"draupnir": False}), "frontEnd")
refused("draupnir and a front end", one(frontEnd="http://a.b.svc:1"), "frontEnd is for")
refused("an owner who has not read the warning", one(owner={"email": "a@b.example"}), "keyServiceWarningRead")
v = one(products={"yggdrasil": False})
del v["installations"][0]["owner"]
refused("no yggdrasil and no owner", v, "give its owner")
mail = {"setup": {"mail": {"host": "smtp.example.org", "port": 587, "user": "ai", "from_address": "ai@example.org"}}}
for where, v in (("values", one(values=mail)), ("common", {**one(), "common": {**one().get("common", {}), **mail}})):
    code, out, err = helm(CHART, v)
    check(f"a mail server in {where} reaches charts/odin", code == 0 and re.search(r"host['\"]?: ['\"]?smtp.example.org", str(out)), err or "it is not in the Application")
    bad = copy.deepcopy(v)
    (bad["installations"][0]["values"] if where == "values" else bad["common"])["setup"]["mail"]["password"] = "x"
    refused(f"a password of the mail server in {where}", bad, "mail")
for where in ("common", "values"):
    for what, bad, text in (("upgrade.hooks", {"upgrade": {"hooks": "auto"}}, "installations[].installed"), ("setup.enabled", {"setup": {"enabled": True}}, "installations[].owner"),
                            ("an unknown value", {"entry": {"form": 1}}, "form")):
        v = one(values=bad) if where == "values" else one()
        if where == "common":
            v["common"] = {**v["common"], **bad}
        refused(f"{what} in {where}", v, text)
for what, bad, text in (("digests for every release", {"images": {"digests": {"odin": sha("a")}}}, "digests"), ("expectData for all", {"rqlite": {"expectData": False}}, "expectData")):
    v = one()
    v["common"].update(bad)
    refused(what, v, text)
for what, bad, text in (("an unknown value of a store", {"valkey": {"maxMemory": 1}}, "maxMemory"), ("a store that is off without an address", {"valkey": {"enabled": False}}, "stores.valkey.outside.nodes"),
                        ("a key service outside without https", {"keyService": {"enabled": False, "outside": {"address": "http://k.example"}}}, "https://"),
                        ("an ingress of the store without a host", {"objectStore": {"ingress": {"enabled": True}}}, "host"), ("a queue too small for all", {"nats": {"storage": "20Gi"}}, "stores.nats.storage")):
    refused(what, {**copy.deepcopy(three), "stores": bad}, text)
default = yaml.safe_load((CHARTS / "stores/values.yaml").read_text())["nats"]["storage"]
check("the size of the queue is judged by the default of charts/stores", f'"storage" "{default}"' in (CHART / "templates/_helpers.tpl").read_text())
v = copy.deepcopy(three)
v["charts"] = {"repoURL": "https://git.example.org/a.git", "path": "charts", "revision": "v0.5.2"}
v["installations"][0]["release"] = "0.6.0"
refused("git: a release of its own without a revision", v, "needs revision")
refused("a revision for charts from a registry", one(revision="v1"), "for charts from git")
refused("a name in the values", one(values={"name": "x"}), "name")
refused("a product switched in the values", one(values={"products": {"saga": {"enabled": False}}}), "installations[].products")
v = copy.deepcopy(three)
v["stores"]["installations"] = []
refused("a second list for the stores", v, "installations")
v = copy.deepcopy(three)
v["charts"]["path"] = "charts"
refused("git without a revision", v, "revision")

r = subprocess.run([sys.executable, str(CHART / "tests/schema.py")], capture_output=True, text=True)
check("the schema follows the two other charts", r.returncode == 0, r.stderr)
sys.exit(failed > 0)
