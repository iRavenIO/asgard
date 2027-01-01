"""The charts refuse the names of installations that the program refuses: pkg/instance/instance.go and pkg/product/product.go of odin.
A name that only the program refuses gives an installation that never comes up. Needs helm, and the repository odin beside this one or in ODIN_REPO.
  tests/names.py"""
import concurrent.futures, json, os, pathlib, re, subprocess, sys

CHARTS = pathlib.Path(__file__).resolve().parent.parent.parent
source = pathlib.Path(os.environ.get("ODIN_REPO") or CHARTS.parent.parent / "odin") / "pkg/instance/instance.go"
failed = 0


def check(what, good, why=""):
    global failed
    failed += not good
    print(f"ok: {what}" if good else f"FAILED: {what}: {why}")


def lists(schema):
    """Every list of refused names in a schema: that of the rule, and that of the sentence that helps."""
    if isinstance(schema, dict):
        if "default" in schema.get("enum", []) and "root" in schema["enum"]:
            yield schema["enum"]
        for v in schema.values():
            yield from lists(v)
    elif isinstance(schema, list):
        for v in schema:
            yield from lists(v)


if not source.exists():
    sys.exit(f"NOT RUN: there is no {source}; ODIN_REPO names the repository odin")
block = re.search(r"^var reserved = map\[string\]string\{\n(.*?)^\}", source.read_text(), re.S | re.M)
reserved = re.findall(r'^\t"([^"]+)":', block[1], re.M) if block else []
# The products are in a table of their own. A front end keeps nothing in a store, so its name is free.
products = re.findall(r'^\t\{Name: "([^"]+)"(.*)', (source.parent.parent / "product/product.go").read_text(), re.M)
check("the table of the products is read", len(products) > 5, products)
reserved += [name for name, rest in products if "Front: true" not in rest]
# The others have a form that no name has. dev is the development stack, which no chart installs.
wanted = {"dev"} | {n for n in reserved if re.fullmatch("[a-z][a-z0-9]{0,15}", n)}
check("the list of the program is read", len(wanted) > 10 and {"odin", "root"} <= wanted, wanted)
for chart in ("odin", "stores", "hlidskjalf"):
    found = list(lists(json.loads((CHARTS / chart / "values.schema.json").read_text())))
    check(f"charts/{chart} refuses the names that the program refuses", len(found) == 2 and all(set(f) == wanted for f in found),
          [sorted(set(f) ^ wanted) for f in found])


def said(chart, name):
    values = ["--set-string", f"name={name}"] if chart == "odin" else ["--set-json", json.dumps({"n": name}).replace('{"n": ', 'installations=[{"name": ').replace("}", "}]")]
    return subprocess.run(["helm", "template", "x", str(CHARTS / chart), *values], capture_output=True, text=True).stderr


with concurrent.futures.ThreadPoolExecutor(4) as pool:
    for chart in ("odin", "stores", "hlidskjalf"):
        words = "name is 1 to 16"
        names = sorted(wanted)
        silent = [n for n, text in zip(names, pool.map(lambda n: said(chart, n), names)) if words not in text]
        check(f"helm says so in words for each of them, charts/{chart}", not silent, silent)
        good = [n for n, text in zip(("north", "odinsite", "odin2"), pool.map(lambda n: said(chart, n), ("north", "odinsite", "odin2"))) if words in text]
        check(f"names like them are allowed, charts/{chart}", not good, good)
sys.exit(failed > 0)
