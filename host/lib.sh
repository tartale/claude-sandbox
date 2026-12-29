# shellcheck shell=bash
# Shared by the host scripts; sourced, not run.

# cs_project_env -- works out the project the command is for and exports
#   CS_PROJECT_DIR   the project's root (default: the git root of the current directory)
#   CS_PROJECT_NAME  its repo name (default: from the origin remote, else the directory name)
#   CS_PROJECT_TAG   that name as an image tag and container-name suffix
# The project's .claude/sandbox stubs set the first two, so a command works from any directory.
cs_project_env() {
    : "${CS_PROJECT_DIR:=$(git rev-parse --show-toplevel 2>/dev/null || pwd)}"
    if [ -z "${CS_PROJECT_NAME:-}" ]; then
        CS_PROJECT_NAME=$(git -C "$CS_PROJECT_DIR" remote get-url origin 2>/dev/null | sed -E 's#.*[/:]##; s#\.git$##') || true
        : "${CS_PROJECT_NAME:=$(basename "$CS_PROJECT_DIR")}"
    fi
    CS_PROJECT_TAG=$(printf '%s' "$CS_PROJECT_NAME" | tr 'A-Z' 'a-z' | tr -c 'a-z0-9_.\n-' '-')
    export CS_PROJECT_DIR CS_PROJECT_NAME CS_PROJECT_TAG
}

# cs_instance_name RAW -- an instance name that is safe in a container name and a directory name.
cs_instance_name() {
    local n
    n=$(printf '%s' "${1:-}" | sed 's#[^a-zA-Z0-9_-]#-#g')
    [ -n "$n" ] || cs_die "--instance needs a name"
    printf '%s' "$n"
}

# cs_take_instance "$@" -- a leading --instance NAME names a second sandbox of the same project:
# its own container and its own Claude state (transcripts, history). Sets CS_INSTANCE (empty
# without it), and CS_TAKEN to the number of arguments it used, for the caller to shift.
# The environment is ignored, so one is chosen per launch.
# shellcheck disable=SC2034  # CS_TAKEN is read by the scripts that source this file
cs_take_instance() {
    CS_INSTANCE=""; CS_TAKEN=0
    if [ "${1:-}" = --instance ]; then CS_INSTANCE=$(cs_instance_name "${2:-}"); CS_TAKEN=2; fi
    export CS_INSTANCE
}
# cs_container_name -- cs-<repo>, or cs-<repo>.<instance>
cs_container_name() { printf 'cs-%s%s' "$CS_PROJECT_TAG" "${CS_INSTANCE:+.$CS_INSTANCE}"; }

# cs_ensure_image -- gets the project's own image when this machine does not have it: from the
# registry, else by building it here without pushing, so a fresh clone starts with one command.
# A CS_IMAGE_TAG other than the project's names an image this cannot build; docker run handles it.
cs_ensure_image() {
    local image="${CS_IMAGE_REPO:-ghcr.io/tartale/claude-sandbox}:${CS_IMAGE_TAG}"
    [ "$CS_IMAGE_TAG" = "$CS_PROJECT_TAG" ] || return 0
    docker image inspect "$image" >/dev/null 2>&1 && return 0
    docker pull "$image" >&2 && return 0
    echo "could not pull $image; building it for this machine (first start only)" >&2
    bash "${HOST_DIR}/build.sh" --no-push >&2
}

# --- owner commands (cs pr, cs release): they act on GitHub with your admin login ---------------

# cs_owner_guard -- say which version is running (when downloaded), and refuse unless gh is signed in as an admin of
# the repo. Sets CS_REPO (OWNER/NAME; --repo overrides the current directory's) and CS_ME (your login).
cs_owner_guard() {
    if [ -n "${CS_FETCHED:-}" ]; then
        case "${CS_REF_SOURCE:-}" in
            pin) echo "running claude-sandbox ${CS_VERSION:-?}, this project's pinned ref" >&2 ;;
            env) echo "running claude-sandbox ${CS_VERSION:-?} from CS_REF=${CS_REF_USED:-?}" >&2 ;;
            *) echo "running claude-sandbox ${CS_VERSION:-?} from ${CS_REF_USED:-main}, not pinned: run init.sh to pin this project, or set CS_REF=<commit>" >&2 ;;
        esac
    fi
    command -v gh >/dev/null || cs_die "gh is required"
    CS_REPO=${CS_REPO_OVERRIDE:-$(gh repo view --json nameWithOwner -q .nameWithOwner 2>/dev/null || true)}
    [ -n "$CS_REPO" ] || cs_die "could not tell which repository: run this inside its checkout, or pass --repo OWNER/NAME"
    CS_ME=$(gh api user --jq .login 2>/dev/null || true)
    [ -n "$CS_ME" ] || cs_die "gh is not signed in"
    [ "$(gh api "repos/$CS_REPO" --jq .permissions.admin 2>/dev/null || true)" = true ] \
        || cs_die "$CS_ME is not an admin of $CS_REPO: sign in as the owner (gh auth switch --user <you>)"
}

cs_die() { echo "error: $*" >&2; exit 1; }

# cs_confirm QUESTION YES -- asks [y/N] unless YES is true.
cs_confirm() {
    [ "$2" = true ] && return 0
    local a; printf '%s [y/N] ' "$1" >&2; read -r a || true
    [[ "$a" =~ ^[Yy] ]]
}
