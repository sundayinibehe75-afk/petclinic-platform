#!/usr/bin/env bash
set -euo pipefail

#
# build-push-images.sh — First-time build + push of all 8 service images to ECR (PETPLAT-85)
#
# What it does:
#   1. Pre-flight: tools, Java 17+, Docker running, buildx can build linux/arm64,
#      AWS credentials, the 8 ECR repositories exist.
#   2. Clones the application repo (READ-ONLY, never written to) at its current
#      HEAD commit into a temporary folder. The image tag is that commit's
#      7-character SHA (never "latest"). Uncommitted changes are NOT built.
#   3. Builds the 8 JARs with Maven (natively, fast). No buildDocker profile.
#   4. Logs Docker in to ECR (scripts/ecr-login.sh).
#   5. For each service: docker buildx build --platform linux/arm64 using the
#      app repo's shared docker/Dockerfile, and pushes straight to
#      {account}.dkr.ecr.{region}.amazonaws.com/petclinic-{env}/{service}:{sha}
#   6. Checks each pushed image in ECR: tag exists and architecture is arm64.
#   7. Deletes the temporary folder and logs Docker out of ECR.
#
# Why arm64: EKS nodes are Graviton (t4g). An amd64 image fails there with
# "exec format error". On an x86 machine buildx emulates ARM with QEMU; only the
# small Dockerfile RUN steps run emulated, the Java compile runs natively.
#
# Works on macOS (bash 3.2+), Linux and Git Bash on Windows.
# Spec: docs/technical-spec.md#docker-build, docs/technical-spec.md#ecr-container-registry
#
# Usage (from the repo root):
#   ./scripts/build-push-images.sh                                   # dev, all 8 services
#   ./scripts/build-push-images.sh --services api-gateway,vets-service
#   ./scripts/build-push-images.sh --app-repo ../spring-petclinic-microservices
#
# Re-running is safe: a service whose {sha} tag is already in ECR is skipped
# (use --force in dev to rebuild and overwrite it; prod tags are immutable).
#

REGION="eu-central-1"
ENVIRONMENT="dev"
PLATFORM="linux/arm64"
FORCE="false"
RUN_TESTS="false"

ALL_SERVICES="config-server discovery-server api-gateway customers-service visits-service vets-service genai-service admin-server"
SERVICES="$ALL_SERVICES"

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
APP_REPO="$REPO_ROOT/../spring-petclinic-microservices"

# Runtime port per service (EXPOSE metadata only). Taken from the spec's
# Service Inventory, NOT from pom.xml (several pom values are wrong).
service_port() {
  case "$1" in
    config-server)     echo 8888 ;;
    discovery-server)  echo 8761 ;;
    api-gateway)       echo 8080 ;;
    customers-service) echo 8081 ;;
    visits-service)    echo 8082 ;;
    vets-service)      echo 8083 ;;
    genai-service)     echo 8084 ;;
    admin-server)      echo 9090 ;;
    *) return 1 ;;
  esac
}

usage() {
  cat <<EOF
Usage: $0 [options]
  --env <dev|prod>        Target ECR namespace petclinic-<env>/ (default: dev)
  --app-repo <path>       Application repo (default: ../spring-petclinic-microservices)
  --services <a,b,...>    Only these services (default: all 8)
  --region <region>       AWS region (default: eu-central-1)
  --run-tests             Run the Maven unit tests (default: skipped)
  --force                 Dev only: rebuild and overwrite tags that already exist in ECR
  -h, --help              Show this help
EOF
  exit "${1:-1}"
}

die() { echo "Error: $*" >&2; exit 1; }

# --- Parse arguments ---------------------------------------------------------
while [ $# -gt 0 ]; do
  case "$1" in
    --env)       [ $# -ge 2 ] || usage; ENVIRONMENT="$2"; shift 2 ;;
    --app-repo)  [ $# -ge 2 ] || usage; APP_REPO="$2"; shift 2 ;;
    --services)  [ $# -ge 2 ] || usage; SERVICES="$(echo "$2" | tr ',' ' ')"; shift 2 ;;
    --region)    [ $# -ge 2 ] || usage; REGION="$2"; shift 2 ;;
    --run-tests) RUN_TESTS="true"; shift ;;
    --force)     FORCE="true"; shift ;;
    -h|--help)   usage 0 ;;
    *) echo "Unknown argument: $1"; usage ;;
  esac
done

case "$ENVIRONMENT" in dev|prod) ;; *) die "--env must be dev or prod (got '$ENVIRONMENT')" ;; esac
case "$REGION" in [a-z][a-z]-*-[0-9]) ;; *) die "invalid region '$REGION' (expected e.g. eu-central-1)" ;; esac
[ "$ENVIRONMENT" = "prod" ] && [ "$FORCE" = "true" ] && die "--force is not allowed for prod (tags are IMMUTABLE)"
[ -n "$(echo "$SERVICES" | tr -d ' ')" ] || die "--services is empty"
for svc in $SERVICES; do
  service_port "$svc" >/dev/null || die "unknown service '$svc' (valid: $ALL_SERVICES)"
done

# --- Pre-flight checks -------------------------------------------------------
echo "==> Pre-flight checks"
for tool in git aws docker; do
  command -v "$tool" >/dev/null 2>&1 || die "$tool not found"
done

# Java 17+ is needed to compile (mvnw uses JAVA_HOME if set, else java on PATH).
if [ -n "${JAVA_HOME:-}" ] && [ -x "$JAVA_HOME/bin/java" ]; then JAVA_BIN="$JAVA_HOME/bin/java"
elif [ -n "${JAVA_HOME:-}" ] && [ -x "$JAVA_HOME/bin/java.exe" ]; then JAVA_BIN="$JAVA_HOME/bin/java.exe"
elif command -v java >/dev/null 2>&1; then JAVA_BIN="java"
else die "Java not found (install JDK 17+ or set JAVA_HOME)"; fi
JAVA_MAJOR=$("$JAVA_BIN" -version 2>&1 | head -1 | sed -E 's/.*version "([0-9]+).*/\1/')
case "$JAVA_MAJOR" in ''|*[!0-9]*) die "could not read the Java version from '$JAVA_BIN -version'" ;; esac
[ "$JAVA_MAJOR" -ge 17 ] || die "Java 17+ required (found $JAVA_MAJOR)"
echo "    Java $JAVA_MAJOR"

docker info >/dev/null 2>&1 || die "Docker daemon is not running (start Docker Desktop / dockerd)"
docker buildx version >/dev/null 2>&1 || die "docker buildx not available (update Docker)"
if ! docker buildx inspect --bootstrap 2>/dev/null | grep -i '^platforms:' | grep -q 'linux/arm64'; then
  cat >&2 <<EOF
Error: the current buildx builder cannot build $PLATFORM.
Register QEMU ARM64 emulation once (privileged container, changes only the Docker VM):
    docker run --privileged --rm tonistiigi/binfmt --install arm64
Then check that 'docker buildx inspect --bootstrap' lists linux/arm64 and re-run this script.
EOF
  exit 1
fi
echo "    buildx can build $PLATFORM"

IDENTITY=$(aws sts get-caller-identity --query '[Account,Arn]' --output text) \
  || die "AWS credentials not configured (aws sts get-caller-identity failed)"
ACCOUNT_ID=$(echo "$IDENTITY" | cut -f1)
echo "    AWS identity: $(echo "$IDENTITY" | cut -f2)"
REGISTRY="${ACCOUNT_ID}.dkr.ecr.${REGION}.amazonaws.com"
NAMESPACE="petclinic-${ENVIRONMENT}"

for svc in $SERVICES; do
  if ! out=$(aws ecr describe-repositories --region "$REGION" --repository-names "$NAMESPACE/$svc" 2>&1 >/dev/null); then
    if echo "$out" | grep -q 'RepositoryNotFoundException'; then
      die "ECR repository $NAMESPACE/$svc not found in $REGION (apply module.ecr for $ENVIRONMENT first)"
    fi
    die "cannot read ECR repository $NAMESPACE/$svc: $out"
  fi
done
echo "    ECR repositories found under $NAMESPACE/"

# --- Application repo: commit SHA = image tag ---------------------------------
[ -d "$APP_REPO" ] || die "application repo not found at $APP_REPO (use --app-repo)"
APP_REPO="$(cd "$APP_REPO" && pwd)"
git -C "$APP_REPO" rev-parse --git-dir >/dev/null 2>&1 || die "$APP_REPO is not a git repository"
FULL_SHA=$(git -C "$APP_REPO" rev-parse HEAD)
TAG="${FULL_SHA:0:7}"   # exactly 7 chars (--short may return more)
echo "    App repo: $APP_REPO"
echo "    Commit:   $TAG ($(git -C "$APP_REPO" log -1 --format=%s))"
if [ -n "$(git -C "$APP_REPO" status --porcelain)" ]; then
  echo "    WARNING: the app repo has uncommitted changes. They are NOT built; images contain commit $TAG only."
fi

# --- Temporary build folder (cleaned up on exit) ------------------------------
BUILD_DIR="$(mktemp -d)"
SRC="$BUILD_DIR/src"
LOGGED_IN="false"
# Note: logging out also ends any other ECR login for this registry on this machine.
cleanup() {
  [ "$LOGGED_IN" = "true" ] && docker logout "$REGISTRY" >/dev/null 2>&1 || true
  case "$BUILD_DIR" in
    ""|"/") ;;
    *) chmod -R u+w "$BUILD_DIR" 2>/dev/null || true   # git objects are read-only on Windows
       rm -rf "$BUILD_DIR" ;;
  esac
}
trap cleanup EXIT

echo ""
echo "==> Cloning app repo at $TAG into a temporary folder (app repo is not modified)"
# autocrlf=false: keep LF endings so ./mvnw runs under bash on Windows too.
git clone --quiet --no-hardlinks -c core.autocrlf=false "$APP_REPO" "$SRC"
git -C "$SRC" -c advice.detachedHead=false checkout --quiet "$FULL_SHA"

# --- Maven: build the JARs only ------------------------------------------------
echo ""
echo "==> Building JARs with Maven (no buildDocker profile)"
MVN_ARGS="clean package --batch-mode --no-transfer-progress"
[ "$RUN_TESTS" = "true" ] || MVN_ARGS="$MVN_ARGS -DskipTests"
# shellcheck disable=SC2086
(cd "$SRC" && bash ./mvnw $MVN_ARGS)

# --- ECR login ------------------------------------------------------------------
echo ""
echo "==> Logging Docker in to ECR"
bash "$SCRIPT_DIR/ecr-login.sh" --region "$REGION"
LOGGED_IN="true"

# Prints "yes" if the tag exists in ECR, "no" if not; fails on any other error.
tag_exists() {
  local out
  if out=$(aws ecr describe-images --region "$REGION" --repository-name "$1" \
             --image-ids imageTag="$2" --query 'imageDetails[0].imageDigest' --output text 2>&1); then
    echo "yes"
  elif echo "$out" | grep -q 'ImageNotFoundException'; then
    echo "no"
  else
    echo "$out" >&2; return 1
  fi
}

# --- Build + push each service ---------------------------------------------------
PUSHED=""
SKIPPED=""
for svc in $SERVICES; do
  REPO="$NAMESPACE/$svc"
  IMAGE="$REGISTRY/$REPO:$TAG"
  echo ""
  echo "==> $svc -> $IMAGE"

  EXISTS=$(tag_exists "$REPO" "$TAG")   # assignment: an AWS error stops the script
  if [ "$EXISTS" = "yes" ] && [ "$FORCE" != "true" ]; then
    echo "    Tag $TAG already in ECR, skipping (use --force in dev to overwrite)"
    SKIPPED="$SKIPPED $svc"
    continue
  fi

  TARGET_DIR="$SRC/spring-petclinic-$svc/target"
  # Exactly one boot JAR (the repackaged one; *.jar.original does not match).
  set -- "$TARGET_DIR"/spring-petclinic-"$svc"-*.jar
  [ $# -eq 1 ] && [ -f "$1" ] || die "expected exactly one JAR in $TARGET_DIR, found: $*"
  ARTIFACT_NAME="$(basename "$1" .jar)"

  # Context = the module's target/ folder (the Dockerfile COPYs ${ARTIFACT_NAME}.jar).
  # --provenance/--sbom=false: push one plain arm64 image manifest (no attestation index).
  docker buildx build \
    --platform "$PLATFORM" \
    --file "$SRC/docker/Dockerfile" \
    --build-arg ARTIFACT_NAME="$ARTIFACT_NAME" \
    --build-arg EXPOSED_PORT="$(service_port "$svc")" \
    --provenance=false \
    --sbom=false \
    --label org.opencontainers.image.revision="$FULL_SHA" \
    --tag "$IMAGE" \
    --push \
    "$TARGET_DIR"

  # Verify: tag is in ECR and the image architecture is arm64.
  EXISTS=$(tag_exists "$REPO" "$TAG")
  [ "$EXISTS" = "yes" ] || die "$IMAGE not found in ECR after push"
  # Fails on a multi-platform index (.Image is then a map), so only a plain image passes.
  PLATFORM_SEEN=$(docker buildx imagetools inspect "$IMAGE" --format '{{.Image.OS}}/{{.Image.Architecture}}') \
    || die "$IMAGE: could not read the image platform (multi-platform index or missing image?)"
  [ "$PLATFORM_SEEN" = "$PLATFORM" ] || die "$IMAGE is $PLATFORM_SEEN, expected $PLATFORM"
  echo "    Pushed and verified: $PLATFORM_SEEN"
  PUSHED="$PUSHED $svc"
done

# --- Summary -------------------------------------------------------------------
echo ""
echo "==> Done. Tag: $TAG   Registry: $REGISTRY/$NAMESPACE"
echo "    Pushed: ${PUSHED:- none}"
echo "    Skipped (already in ECR): ${SKIPPED:- none}"
echo ""
echo "List the images in ECR:"
echo "    for s in $ALL_SERVICES; do aws ecr describe-images --region $REGION --repository-name $NAMESPACE/\$s --image-ids imageTag=$TAG --query 'imageDetails[0].[repositoryName,imageTags[0],imagePushedAt]' --output text; done"
echo "Use this tag in helm-values (E-16): image.tag: \"$TAG\""
