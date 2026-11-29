# Fixture for mutate.py's timeout reaping (rip-cage-jqmj); not a suite test.
# Run as both --target and --tests: unmutated it exits 0 at once; the single
# mutant (-eq->-ne) falls through to a forked subshell that spins, so the
# per-test timeout fires while a grandchild is busy. The spin is bounded at
# 60 s so a red run cannot leave a permanent runaway behind.
# usage: uv run tests/lib/mutate.py --target tests/lib/fixtures/subshell-loop.sh \
#            --tests tests/lib/fixtures/subshell-loop.sh --timeout 2
if [ 1 -eq 1 ]; then echo "PASS unmutated"; exit 0; fi
( end=$((SECONDS + 60)); while [ "$SECONDS" -lt "$end" ]; do :; done )
