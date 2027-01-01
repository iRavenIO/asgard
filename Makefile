VALUES = charts/proof/north.yaml

.PHONY: test data stores

test:
	helm lint charts/stores -f charts/proof/stores.yaml
	helm lint charts/odin -f $(VALUES)
	helm lint charts/hlidskjalf -f charts/hlidskjalf/examples/three.yaml
	charts/odin/tests/render.sh $(VALUES)
	charts/odin/tests/installations.sh
	python3 charts/odin/tests/names.py
	python3 charts/odin/tests/routes.py
	charts/odin/tests/entry.sh charts/odin/installations/north.yaml
	charts/odin/tests/guest-proxy.sh $(VALUES)
	charts/hlidskjalf/tests/render.sh
	charts/stores/tests/grafana-lock.sh
	charts/proof/check.sh
	charts/tests/release.sh

data:
	charts/odin/tests/small-data.sh
	charts/odin/tests/faults.sh
	charts/odin/tests/disk.sh

stores:
	charts/stores/tests/mutations.sh
	charts/stores/tests/logs.sh
