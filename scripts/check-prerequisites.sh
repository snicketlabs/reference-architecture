#!/usr/bin/env bash
# check-prerequisites.sh
#
# Checks that the tools listed under "Prerequisites" in README-aws.md are
# installed at a supported version: AWS CLI, Terraform, kubectl, Helm and Git.
#
# Prints "True: continue" (exit 0), or "False: install or upgrade these" with
# what was found, followed by the commands to fix it on this machine (exit 1).
# It only prints install commands; it never runs them.
#
# Usage:  ./scripts/check-prerequisites.sh
#
# Supported: macOS (Homebrew) and Linux (x86_64 / arm64). On Windows, run it
# inside WSL2.
#
# When this passes, run scripts/check-aws-permissions.sh to check your AWS
# access.
set -uo pipefail

# Minimum versions. Keep in step with "Prerequisites" in README-aws.md.
MIN_AWS=2.0          # AWS CLI v2
MIN_TERRAFORM=1.13   # README-aws.md; provider.tf itself only says >= 1.0
MIN_KUBECTL=1.35     # kubectl supports its own minor +/- 1; the example cluster
                     # defaults to 1.36 (kubernetes_version in variables.tf)
MIN_HELM=3.0
MIN_GIT=2.0

# First dotted version number in a string: "Terraform v1.13.1" -> 1.13.1
extract_version() { grep -oE '[0-9]+(\.[0-9]+)+' <<<"$1" | head -n1; }

# version_ge A B: true when A >= B, comparing up to three numeric parts.
version_ge() {
  local IFS=.
  # shellcheck disable=SC2206 # splitting on IFS=. is the point
  local a=($1) b=($2) i
  for i in 0 1 2; do
    ((10#${a[i]:-0} > 10#${b[i]:-0})) && return 0
    ((10#${a[i]:-0} < 10#${b[i]:-0})) && return 1
  done
  return 0
}

tool_version() {
  case $1 in
    aws)       aws --version 2>&1 ;;
    terraform) CHECKPOINT_DISABLE=1 terraform version 2>/dev/null | head -n1 ;;
    kubectl)   kubectl version --client 2>/dev/null | head -n1 ;;
    helm)      helm version --short 2>/dev/null ;;
    git)       git --version 2>/dev/null ;;
  esac
}

OS=$(uname -s)
ARCH=$(uname -m)
case $ARCH in
  x86_64 | amd64) GOARCH=amd64; AWSARCH=x86_64 ;;
  aarch64 | arm64) GOARCH=arm64; AWSARCH=aarch64 ;;
  *) GOARCH=$ARCH; AWSARCH=$ARCH ;;
esac

PKG=""
if [[ $OS == Linux ]]; then
  if command -v apt-get >/dev/null; then PKG=apt-get
  elif command -v dnf >/dev/null; then PKG=dnf
  elif command -v yum >/dev/null; then PKG=yum
  elif command -v zypper >/dev/null; then PKG=zypper
  elif command -v apk >/dev/null; then PKG=apk
  fi
fi

pkg_install() { # pkg_install <packages...>: the distro's install command
  case $PKG in
    apt-get) echo "sudo apt-get update && sudo apt-get install -y $*" ;;
    dnf | yum | zypper) echo "sudo $PKG install -y $*" ;;
    apk) echo "sudo apk add $*" ;;
    *) echo "# install with your package manager: $*" ;;
  esac
}

brew_cmd() { # brew_cmd <formula>: upgrade if brew already manages it, else install
  if command -v brew >/dev/null && brew list --formula "$1" >/dev/null 2>&1; then
    echo "brew upgrade $1"
  else
    echo "brew install $1"
  fi
}

# Homebrew's own "terraform" formula stopped at 1.5.7 when Terraform's licence
# changed; current releases come from HashiCorp's tap, which conflicts with it.
brew_terraform_cmd() {
  local installed
  installed=$(brew list --full-name --formula 2>/dev/null)
  if grep -qx 'hashicorp/tap/terraform' <<<"$installed"; then
    echo "brew upgrade hashicorp/tap/terraform"
  elif grep -qx 'terraform' <<<"$installed"; then
    echo "brew uninstall terraform && brew tap hashicorp/tap && brew install hashicorp/tap/terraform"
  else
    echo "brew tap hashicorp/tap && brew install hashicorp/tap/terraform"
  fi
}

# Install command for one tool on this OS. Linux uses each project's own
# release downloads, so it works the same on any distribution.
install_cmd() {
  # A version manager owns terraform: installing another copy would fight it.
  if [[ $1 == terraform ]] && command -v terraform >/dev/null &&
    [[ "$(command -v terraform) $(readlink "$(command -v terraform)" 2>/dev/null)" == *tfenv* ]]; then
    echo "tfenv install latest && tfenv use latest"
    return
  fi
  if [[ $OS == Darwin ]]; then
    case $1 in
      aws)       brew_cmd awscli ;;
      terraform) brew_terraform_cmd ;;
      kubectl)   brew_cmd kubernetes-cli ;;
      helm)      brew_cmd helm ;;
      git)       brew_cmd git ;;
    esac
    return
  fi
  case $1 in
    aws)
      echo "curl -fsSL \"https://awscli.amazonaws.com/awscli-exe-linux-${AWSARCH}.zip\" -o /tmp/awscliv2.zip && unzip -qo /tmp/awscliv2.zip -d /tmp && sudo /tmp/aws/install --update" ;;
    terraform)
      # shellcheck disable=SC2028 # \\1 is meant literally, for sed in the printed command
      echo "TF_VER=\$(curl -fsSL https://checkpoint-api.hashicorp.com/v1/check/terraform | sed -E 's/.*\"current_version\":\"([^\"]+)\".*/\\1/') && curl -fsSL \"https://releases.hashicorp.com/terraform/\${TF_VER}/terraform_\${TF_VER}_linux_${GOARCH}.zip\" -o /tmp/terraform.zip && unzip -qo /tmp/terraform.zip terraform -d /tmp && sudo install -m 0755 /tmp/terraform /usr/local/bin/terraform" ;;
    kubectl)
      echo "curl -fsSL \"https://dl.k8s.io/release/\$(curl -fsSL https://dl.k8s.io/release/stable.txt)/bin/linux/${GOARCH}/kubectl\" -o /tmp/kubectl && sudo install -m 0755 /tmp/kubectl /usr/local/bin/kubectl" ;;
    helm)
      echo "curl -fsSL https://raw.githubusercontent.com/helm/helm/main/scripts/get-helm-3 | bash" ;;
    git)
      pkg_install git ;;
  esac
}

PROBLEMS=()
COMMANDS=()
NEED_UNZIP=false
NEED_HELM_DEPS=false

check() { # check <tool> <minimum>
  local tool=$1 min=$2 found
  if ! command -v "$tool" >/dev/null 2>&1; then
    PROBLEMS+=("$(printf '%-10s not installed (need >= %s)' "$tool" "$min")")
  else
    found=$(extract_version "$(tool_version "$tool")")
    if [[ -z $found ]]; then
      PROBLEMS+=("$(printf '%-10s installed at %s but its version could not be read (need >= %s)' "$tool" "$(command -v "$tool")" "$min")")
    elif ! version_ge "$found" "$min"; then
      PROBLEMS+=("$(printf '%-10s %s found at %s (need >= %s)' "$tool" "$found" "$(command -v "$tool")" "$min")")
    else
      return 0
    fi
  fi
  COMMANDS+=("$(install_cmd "$tool")")
  [[ $tool == aws || $tool == terraform ]] && NEED_UNZIP=true
  [[ $tool == helm ]] && NEED_HELM_DEPS=true
  return 0
}

check aws "$MIN_AWS"
check terraform "$MIN_TERRAFORM"
check kubectl "$MIN_KUBECTL"
check helm "$MIN_HELM"
check git "$MIN_GIT"

if ((${#PROBLEMS[@]} == 0)); then
  echo "True: continue"
  exit 0
fi

# Things the install commands themselves need.
PRE=()
if [[ $OS == Darwin ]] && ! command -v brew >/dev/null; then
  # shellcheck disable=SC2016 # printed for the user to run, not expanded here
  PRE+=('/bin/bash -c "$(curl -fsSL https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh)"')
fi
if [[ $OS == Linux ]]; then
  missing=()
  command -v curl >/dev/null || missing+=(curl)
  $NEED_UNZIP && ! command -v unzip >/dev/null && missing+=(unzip)
  # Helm's installer verifies its download with openssl and unpacks a .tar.gz.
  if $NEED_HELM_DEPS; then
    for dep in openssl tar gzip; do
      command -v $dep >/dev/null || missing+=("$dep")
    done
  fi
  ((${#missing[@]})) && PRE+=("$(pkg_install "${missing[@]}")")
fi

echo "False: install or upgrade these"
printf '  %s\n' "${PROBLEMS[@]}"
echo
case $OS in
  Darwin) echo "Commands to fix this (macOS, Homebrew):" ;;
  Linux)  echo "Commands to fix this (Linux ${ARCH}):" ;;
  *)      echo "Unsupported OS ($OS): run this script inside WSL2, or install the tools from:"
          echo "  https://docs.aws.amazon.com/cli/latest/userguide/getting-started-install.html"
          echo "  https://developer.hashicorp.com/terraform/install"
          echo "  https://kubernetes.io/docs/tasks/tools/"
          echo "  https://helm.sh/docs/intro/install/"
          echo "  https://git-scm.com/downloads"
          exit 1 ;;
esac
printf '  %s\n' "${PRE[@]+"${PRE[@]}"}" "${COMMANDS[@]}"
echo
echo "If a tool is upgraded but the old version still shows, an older copy is earlier"
echo "on your PATH (see the path above): remove it, or put the new one first."
exit 1
