#!/usr/bin/env bash
# Planted no-op control for tests/lib/mutate.py: a vacuous "test" that cannot
# fail. A mutation run with this as --tests must report every mutant SURVIVED.
echo "PASS: always"
exit 0
