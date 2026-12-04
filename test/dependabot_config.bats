#!/usr/bin/env bats

setup() {
  CONFIG="${BATS_TEST_DIRNAME}/../.github/dependabot.yml"
}

@test "dependabot.yml targets the github-actions ecosystem" {
  grep -Eq '^[[:space:]]*-?[[:space:]]*package-ecosystem:[[:space:]]*"?github-actions"?[[:space:]]*$' "$CONFIG"
}

@test "dependabot.yml sets cooldown with default-days" {
  grep -Eq '^[[:space:]]+cooldown:[[:space:]]*$' "$CONFIG"
  grep -Eq '^[[:space:]]+default-days:[[:space:]]*[1-9][0-9]*[[:space:]]*$' "$CONFIG"
}
