# Project test entry point used by CI-equivalent local runs and the release gate.
.PHONY: test
test:
	bash tests/run_tests.sh
