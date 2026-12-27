"""The entry leads every path of the products' openapi.yaml to the right product. A path without a route answers 404 to everybody.
Needs the repositories of the products beside this one, or in REPOS: tests/routes.py"""
import os, pathlib, re, sys

CHARTS = pathlib.Path(__file__).resolve().parent.parent.parent
repos = pathlib.Path(os.environ.get("REPOS") or CHARTS.parent.parent)
helpers = (CHARTS / "odin/templates/_helpers.tpl").read_text()
routes = [(product, re.compile(path)) for product, path in re.findall(r"- \{product: (\w+), service: \w+, path: '([^']+)'\}", helpers)]
failed = 0 if len(routes) > 10 else 1
for product in ("odin", "heimdall", "huginn", "saga", "muninn"):
    file = repos / product / "openapi.yaml"
    if not file.exists():
        sys.exit(f"NOT RUN: there is no {file}; REPOS names the folder of the repositories")
    paths = re.findall(r"^  (/[^:]+):", file.read_text(), re.M)
    wrong = [p for p in paths if next((to for to, r in routes if r.search(re.sub(r"\{[^}]+\}", "x1", p))), None) != product]
    failed += bool(wrong) or not paths
    print(f"FAILED: {product} has no route for {wrong}" if wrong or not paths else f"ok: {product}: {len(paths)} paths reach it")
sys.exit(failed > 0)
