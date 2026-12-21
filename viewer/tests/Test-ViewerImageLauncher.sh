#!/bin/sh
set -eu
image=${1:?Provide the locally built Maester runtime image}
fixture=$(CDPATH= cd -- "$(dirname -- "$0")/fixtures" && pwd)/ViewerLauncherRunner.ps1
run() {
    docker run --rm --network none \
        --mount "type=bind,source=$fixture,target=/opt/maester/Invoke-MaesterContainerJob.ps1,readonly" \
        "$image" "$@"
}
test "$(run)" = viewer-disabled
test "$(run /bin/sh /opt/maester/Start-MaesterContainerJob.sh acr -EnableCaddyViewerProjection \
    -CaddyViewerTenantId 11111111-1111-4111-8111-111111111111 -CaddyViewerEnvironment fixture-1)" = viewer-arguments-forwarded
for mode in acr nonacr; do
    set -- -EnableCaddyViewerProjection -CaddyViewerTenantId 11111111-1111-4111-8111-111111111111 \
        -CaddyViewerEnvironment fixture-1
    if [ "$mode" = acr ]; then set -- "$@" -ValidateRuntimeOnly; fi
    status=0
    output=$(run /bin/sh /opt/maester/Start-MaesterContainerJob.sh "$mode" "$@" 2>&1) || status=$?
    test "$status" -eq 2
    test "$output" != viewer-arguments-forwarded
done
status=0
output=$(run /bin/sh /opt/maester/Start-MaesterContainerJob.sh acr -EnableCaddyViewerProjection \
    -CaddyViewerTenantId 111-1111-1111-4111-8111-111111111111 -CaddyViewerEnvironment fixture-1 2>&1) || status=$?
test "$status" -eq 2
test -z "$output"
