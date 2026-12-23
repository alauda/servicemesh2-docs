#!/usr/bin/env bash
set -e
: "${FRAMEWORK_ROOT:?请通过 docs-runme-tests/run.sh 运行}"
source "$DOC_REPO_ROOT/docs/en/installing/sidecar-injection/injection-steps.sh"

test_identifying_the_revision_name() {
    local rev version
    _injection_revision injection-rev:list
}
