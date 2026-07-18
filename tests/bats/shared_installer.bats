#!/usr/bin/env bats

setup() {
    repository_root="$(cd -- "$(dirname -- "$BATS_TEST_FILENAME")/../.." && pwd)"
    common_library="$repository_root/setup/shared/lib/common.sh"
}

@test "run renders dry-run commands without executing them" {
    marker="$BATS_TEST_TMPDIR/must-not-exist"

    run bash -c "source '$common_library'; DRY_RUN=1; run touch '$marker'"

    [ "$status" -eq 0 ]
    [[ "$output" == *"+ touch"* ]]
    [ ! -e "$marker" ]
}

@test "load_env_file rejects unsafe environment files" {
    environment_file="$BATS_TEST_TMPDIR/platform.env"
    printf 'AI_PLATFORM_NAME=local\n' > "$environment_file"
    chmod 0666 "$environment_file"

    run bash -c "source '$common_library'; load_env_file '$environment_file'"

    [ "$status" -ne 0 ]
    [[ "$output" == *"refusing unsafe environment file"* ]]
}
