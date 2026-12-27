"""Makes values.schema.json from the schemas of charts/odin and charts/stores.
  tests/schema.py          compares
  tests/schema.py write    writes it anew
What a person gives here is a part of the values of those charts, so nothing in it is required."""
import copy, json, pathlib, sys

CHART = pathlib.Path(__file__).resolve().parent.parent
read = lambda c: json.loads((CHART.parent / c / "values.schema.json").read_text())["properties"]
odin, stores = read("odin"), read("stores")
text = {"type": "string"}


def closed(properties, **more):
    return {"type": "object", "additionalProperties": False, "properties": properties, **more}


def part(schema):
    """The schema without what only the whole can meet."""
    if isinstance(schema, list):
        return [part(s) for s in schema]
    if not isinstance(schema, dict):
        return schema
    out = {}
    for k, v in schema.items():
        if k in ("required", "allOf", "if", "then", "else", "dependencies", "minProperties"):
            continue
        # What a "not" refuses stays whole: without its "required" it would refuse everything.
        out[k] = v if k == "not" else {n: part(p) for n, p in v.items()} if k == "properties" else part(v)
    return out


def helped(field, schema, words):
    # The message of a pattern does not say what is wanted, so the common mistakes get one in words, as in the other charts.
    return {"if": {"required": [field], "properties": {field: {"not": schema}}}, "then": {"required": ["HELP: " + words]}}


IDENTITY = ("global", "name", "baseURL", "tenantID", "release", "secretName", "frontEnd")
values = {k: part(v) for k, v in odin.items() if k not in IDENTITY}
common = copy.deepcopy(values)
# A digest belongs to one release, and an empty database to one installation.
del common["images"]["properties"]["digests"], common["rqlite"]["properties"]["expectData"]
namespace = {"type": "string", "pattern": "^[a-z0-9]([-a-z0-9]*[a-z0-9])?$", "maxLength": 63}
products = ["huginn", "saga", "muninn", "yggdrasil", "draupnir"]
host = {"type": "string", "description": "a host name, with a port if it is not 443; no https:// and no path",
        "pattern": "^[A-Za-z0-9]([A-Za-z0-9.-]*[A-Za-z0-9])?(:[0-9]+)?$"}
days = lambda least, most: {"type": "integer", "minimum": least, "maximum": most}
keep = {"traceDays": days(1, 3650), "traceFactsDays": days(1, 36500), "eventDays": days(30, 3650), "fileDays": days(1, 365), "jobDays": days(1, 30),
        "versionDays": days(1, 3650), "backupDays": odin["rqlite"]["properties"]["keepDays"]}
own = odin["stores"]["properties"]["objectStore"]["properties"]
one = closed({
    "name": odin["name"], "host": host, "tenantID": odin["tenantID"], "namespace": namespace, "release": odin["release"],
    "revision": text, "installed": {"type": "boolean", "description": "false: the first installation; true: it has ended"},
    "products": closed({p: {"type": "boolean"} for p in products}),
    "frontEnd": odin["frontEnd"]["properties"]["address"], "grafana": {"type": "boolean"},
    "keep": closed(keep), "objectStore": closed({"bucket": own["bucket"], "accessKey": own["accessKey"]}),
    "owner": closed({"email": text, "displayName": text, "keyServiceWarningRead": {"type": "boolean"}}),
    "values": closed(values, description="values of charts/odin; name, baseURL, tenantID, release, secretName and frontEnd follow from the entry"),
}, required=["name", "host", "tenantID"], allOf=[
    helped("name", odin["name"], "an installation's name is 1 to 16 lower-case letters and digits beginning with a letter, and not one that a store or a product has for itself, such as root or odin"),
    helped("host", host, "host is a host name without https:// and without a path"),
    helped("tenantID", odin["tenantID"], "tenantID is tnt_ and a ULID of 26 characters in lower case")])
digests = closed({p: {"type": "string", "pattern": "^sha256:[0-9a-f]{64}$"} for p in ["heimdall", "odin", *products]})
filled = {"type": "string", "minLength": 1}
schema = {"$schema": "http://json-schema.org/draft-07/schema#", **closed({
    "global": {"type": "object"}, "release": odin["release"],
    "charts": closed({"repoURL": filled, "path": text, "revision": text}, required=["repoURL"],
                     allOf=[{"if": {"required": ["path"], "properties": {"path": {"minLength": 1}}},
                             "then": {"required": ["revision"], "properties": {"revision": {"minLength": 1}}}}]),
    "images": closed({"registry": filled, "pullSecretName": text,
                      "digests": {"type": "object", "additionalProperties": False, "patternProperties": {odin["release"]["pattern"]: digests}}},
                     required=["registry"]),
    "stores": closed({**{k: part(v) for k, v in stores.items() if k not in ("installations", "global")}, "namespace": namespace},
                     description="values of charts/stores, and namespace"),
    "common": closed(common, description="values of charts/odin for every installation"),
    "keep": closed({**keep, "logDays": stores["clickhouse"]["properties"]["logDays"]}),
    "installations": {"type": "array", "items": one},
    "argocd": closed({"project": filled, "server": filled, "automated": {"type": "boolean"}}),
}, required=["release", "charts", "images", "stores", "common", "installations", "argocd"])}
file, made = CHART / "values.schema.json", json.dumps(schema, indent=1) + "\n"
if sys.argv[1:] == ["write"]:
    file.write_text(made)
elif file.read_text() != made:
    sys.exit("FAILED: values.schema.json is not what tests/schema.py makes of the two other charts")
else:
    print("ok: the schema follows the two other charts")
