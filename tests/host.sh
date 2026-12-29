#!/usr/bin/env bash
# Tests for the host scripts behind cs build and cs run, and the project detection they share.
# docker and the scripts they hand over to are stubs.
set -uo pipefail

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
WORK=$(mktemp -d)
trap 'find "${WORK}" -delete' EXIT

BIN="${WORK}/bin"; H="${WORK}/host"; LOG="${WORK}/log"; PROJ="${WORK}/Some Project"
mkdir -p "${BIN}" "${H}" "${PROJ}"
for f in /usr/bin/* /bin/*; do
    case "${f##*/}" in docker) continue ;; esac
    ln -sf "$f" "${BIN}/${f##*/}" 2>/dev/null || true
done
cp "${ROOT}/host/lib.sh" "${ROOT}/host/run.sh" "${ROOT}/host/start.sh" "${ROOT}/host/build.sh" "${H}/"
# The scripts run and build.sh hand over to: they record how they were called.
printf '#!/bin/bash\necho "claude-sandbox $* name=$CS_CONTAINER_NAME tag=$CS_IMAGE_TAG instance=$CS_INSTANCE pwd=$PWD" >> "%s"\n' "${LOG}" > "${H}/claude-sandbox.sh"
printf '#!/bin/bash\necho "build-image $* plugins=$PLUGINS tag=$CS_IMAGE_TAG" >> "%s"\n' "${LOG}" > "${H}/build-image.sh"
chmod +x "${H}"/*.sh
# docker: "$RUNNING" lists containers that are running; rm and inspect are recorded.
cat > "${BIN}/docker" <<EOS
#!/bin/bash
echo "docker \$*" >> "${LOG}"
[ "\$1 \$2" = "image inspect" ] && exit "\${NO_IMAGE:-0}"
[ "\$1" = pull ] && exit "\${NO_PULL:-0}"
if [ "\$1" = inspect ]; then
    for r in \${RUNNING:-}; do [ "\$4" = "\$r" ] && { echo true; exit 0; }; done
    exit 1
fi
EOS
chmod +x "${BIN}/docker"

PASS=0; FAIL=0; OUT=""
pass() { PASS=$((PASS + 1)); echo "ok   - $1"; }
fail() { FAIL=$((FAIL + 1)); echo "FAIL - $1"; echo "${OUT}" | sed 's/^/       /'; }
check() { local name=$1; shift; if "$@"; then pass "${name}"; else fail "${name}"; fi; }
logged() { grep -qF -- "$1" "${LOG}"; }
not_logged() { ! logged "$1"; }
run() { : > "${LOG}"; OUT=$(env -i PATH="${BIN}" HOME="${WORK}" "$@" 2>&1); }   # ENV=... COMMAND...

# --- project detection ----------------------------------------------------------
project() { ( cd "$1" || exit; . "${H}/lib.sh"; cs_project_env; echo "${CS_PROJECT_DIR}|${CS_PROJECT_NAME}|${CS_PROJECT_TAG}" ); }
git -C "${PROJ}" init -q
mkdir -p "${PROJ}/.claude/sandbox"; : > "${PROJ}/.claude/sandbox/plugin.sh"
check "with no remote the project is its directory" test "$(project "${PROJ}")" = "${PROJ}|Some Project|some-project"
git -C "${PROJ}" remote add origin git@github.com:o/Demo_App.Next.git
check "the name comes from the origin remote, the tag from the name" test "$(project "${PROJ}")" = "${PROJ}|Demo_App.Next|demo_app.next"
mkdir -p "${PROJ}/sub/dir"
check "from a subdirectory the project is the git root" test "$(project "${PROJ}/sub/dir")" = "${PROJ}|Demo_App.Next|demo_app.next"
check "CS_PROJECT_DIR and CS_PROJECT_NAME win" test "$(cd "${WORK}" && CS_PROJECT_DIR=/x CS_PROJECT_NAME=Other bash -c '. "$1"; cs_project_env; echo "$CS_PROJECT_DIR $CS_PROJECT_TAG"' _ "${H}/lib.sh")" = "/x other"

# --- cs build -------------------------------------------------------------------------
run CS_PROJECT_DIR="${PROJ}" CS_PROJECT_NAME=Demo-App bash "${H}/build.sh" --no-push
check "build hands over to build-image.sh with its arguments" logged "build-image --no-push"
check "...the project's plugin.sh" logged "plugins=${PROJ}/.claude/sandbox/plugin.sh"
check "...and the project's image tag" logged "tag=demo-app"
run CS_PROJECT_DIR="${PROJ}" CS_PROJECT_NAME=Demo-App PLUGINS=go bash "${H}/build.sh"
check "PLUGINS overrides the project's plugin.sh" logged "plugins=go "
run CS_PROJECT_DIR="${WORK}" CS_PROJECT_NAME=Demo-App bash "${H}/build.sh"
check "with no plugin.sh and no PLUGINS the base image is built" logged "plugins= "
# A downloaded copy can sit where files are not executable (a noexec /tmp), so the scripts
# hand over with bash and never run a sibling directly.
chmod -x "${H}/build-image.sh"
run CS_PROJECT_DIR="${PROJ}" CS_PROJECT_NAME=Demo-App bash "${H}/build.sh" --no-push
check "build works when its sibling scripts are not executable" logged "build-image --no-push"
chmod +x "${H}/build-image.sh"
check "no script runs a sibling script directly" test -z "$(grep -nE '^[^#]*(^|[ (;&|])(exec )?"[$][{]?(HOST_DIR|HOST)[}]?/[a-z-]+[.]sh"' "${ROOT}"/cs "${ROOT}"/host/*.sh | grep -vE 'bash "|^[^:]*:[0-9]+:[[:space:]]*(source|[.]) ')"
run CS_IMAGE_TAG=mine CS_PROJECT_DIR="${PROJ}" CS_PROJECT_NAME=Demo-App bash "${H}/build.sh"
check "CS_IMAGE_TAG overrides the default tag" logged "tag=mine"

# --- cs run ---------------------------------------------------------------------------
run CS_PROJECT_DIR="${PROJ}" CS_PROJECT_NAME=Demo-App bash "${H}/run.sh" --continue "two words"
check "run starts the launcher with --name and the claude arguments" logged "claude-sandbox --name Demo-App --continue two words"
check "...from the project directory" logged "pwd=${PROJ}"
check "...with the project's image tag" logged "tag=demo-app"
check "...in a container named after the project" logged "name=cs-demo-app "
check "...removing a stopped container of that name first" logged "docker rm cs-demo-app"
run RUNNING="cs-demo-app cs-demo-app-2" CS_PROJECT_DIR="${PROJ}" CS_PROJECT_NAME=Demo-App bash "${H}/run.sh"
check "a second sandbox gets the next free name" logged "name=cs-demo-app-3 "
run CS_CONTAINER_NAME=fixed RUNNING="fixed" CS_PROJECT_DIR="${PROJ}" CS_PROJECT_NAME=Demo-App bash "${H}/run.sh"
check "CS_CONTAINER_NAME is used as given" logged "name=fixed "
check "...without looking for a container" not_logged "docker inspect"
check "...or removing one" not_logged "docker rm"

# --- a missing image --------------------------------------------------------------------
I=(CS_PROJECT_DIR="${PROJ}" CS_PROJECT_NAME=Demo-App)
for s in run start; do
    run "${I[@]}" bash "${H}/${s}.sh"
    check "${s} neither pulls nor builds an image that is here" not_logged "docker pull"
    run NO_IMAGE=1 "${I[@]}" bash "${H}/${s}.sh"
    check "${s} pulls a missing image" logged "docker pull ghcr.io/tartale/claude-sandbox:demo-app"
    check "...and does not build it" not_logged "build-image"
    run NO_IMAGE=1 NO_PULL=1 "${I[@]}" bash "${H}/${s}.sh"
    check "${s} builds an image it cannot pull, without pushing" logged "build-image --no-push plugins=${PROJ}/.claude/sandbox/plugin.sh tag=demo-app"
    check "...and then starts it" logged "claude-sandbox --name Demo-App"
done
run NO_IMAGE=1 NO_PULL=1 CS_IMAGE_TAG=go-1.25 "${I[@]}" bash "${H}/run.sh"
check "another image tag is left to docker run" not_logged "build-image"
run NO_IMAGE=1 NO_PULL=1 RUNNING=cs-demo-app "${I[@]}" bash "${H}/start.sh"
check "start leaves a running container alone, image or not" not_logged "build-image"
printf '#!/bin/bash\nexit 1\n' > "${H}/build-image.sh"
run NO_IMAGE=1 NO_PULL=1 "${I[@]}" bash "${H}/run.sh"; rc=$?
check "a failed build is an error" test "${rc}" -ne 0
check "...and starts nothing" not_logged "claude-sandbox --name"

# --- --instance: a second sandbox of the same project ------------------------------------
P=(CS_PROJECT_DIR="${PROJ}" CS_PROJECT_NAME=Demo-App)
run "${P[@]}" bash "${H}/run.sh" --instance review --continue
check "an instance gets a container of its own" logged "name=cs-demo-app.review "
check "...is named in the claude session" logged "claude-sandbox --name Demo-App.review --continue"
check "...and tells the launcher, which gives it its own Claude state" logged "instance=review "
check "...removing a stopped container of that name first" logged "docker rm cs-demo-app.review"
run RUNNING="cs-demo-app.review" "${P[@]}" bash "${H}/run.sh" --instance review
check "a second run of the same instance gets the next free name" logged "name=cs-demo-app.review-2 "
run RUNNING="cs-demo-app" "${P[@]}" bash "${H}/run.sh" --instance review
check "an instance is not blocked by the default sandbox running" logged "name=cs-demo-app.review "
run "${P[@]}" bash "${H}/run.sh" --continue
check "without --instance the launcher is told none" logged "instance= "
run CS_INSTANCE=ambient "${P[@]}" bash "${H}/run.sh"
check "an instance in the environment is ignored" logged "name=cs-demo-app "
run "${P[@]}" bash "${H}/run.sh" --instance 'my review/2'
check "an instance name is made safe for a container name" logged "name=cs-demo-app.my-review-2 "
run "${P[@]}" bash "${H}/run.sh" --instance; rc=$?
check "--instance without a name is an error" test "${rc}" -ne 0
check "...and starts nothing" not_logged "claude-sandbox"
run "${P[@]}" bash "${H}/start.sh" --instance review --resume
check "start takes --instance too" logged "name=cs-demo-app.review "
check "...passing the claude arguments on" logged "claude-sandbox --name Demo-App.review --resume"
check "...and checks that instance's container" logged "docker inspect -f {{.State.Running}} cs-demo-app.review"

echo; echo "${PASS} passed, ${FAIL} failed"
[ "${FAIL}" -eq 0 ]
