#!/usr/bin/env bash
#
set -o errexit
set -o nounset
set -o pipefail

if [[ "${DEBUG:-no}" == "true" ]]; then
    set -o xtrace
fi

VESPADEV_RPM_SOURCE="${1:-external}"

# Change git reference for a specific version of the vespa.spec.tmpl file. Use a tag or SHA to allow for reproducible builds.
: ${GIT_REF:="master"}
GIT_REPO="https://github.com/vespa-engine/vespa"

# Enable and install repositories
dnf -y install epel-release
dnf -y install dnf-plugins-core dnf-plugin-ovl
dnf -y install 'dnf-command(config-manager)'
dnf config-manager --enable powertools
case "$VESPADEV_RPM_SOURCE" in
    external)
        dnf -y config-manager --add-repo=$GIT_REPO/raw/$GIT_REF/dist/vespa-engine.repo
        ;;
    test)
        /work/setup-test-repo
        ;;
    *)
        echo "Bad \$VESPADEV_RPM_SOURCE: $VESPADEV_RPM_SOURCE" 1>&2
        exit 1
        ;;
esac

# Java requires proper locale for unicode
export LANG=C.UTF-8

# Use newest packages
dnf -y upgrade

# Install OpenTofu in the Build
/include/install-opentofu.sh

# Install DNF repo for gcloud
CLOUD_SDK_REPO="cloud-sdk-el9-$(uname -m)"
export CLOUD_SDK_REPO
tee -a /etc/yum.repos.d/google-cloud-sdk.repo << EOM
[google-cloud-cli]
name=Google Cloud CLI
baseurl=https://packages.cloud.google.com/yum/repos/${CLOUD_SDK_REPO}
enabled=1
gpgcheck=1
repo_gpgcheck=0
gpgkey=https://packages.cloud.google.com/yum/doc/rpm-package-key.gpg
EOM

# Use newer maven
dnf -y module enable maven:3.8

dnf -y install \
    rpm-sign \
    ccache \
    createrepo \
    curl \
    git-core \
    google-cloud-cli \
    iputils \
    jq \
    pinentry \
    rpmdevtools \
    ShellCheck \
    sudo \
    time \
    valgrind

# Fetch the RPM spec template for vespa
curl -Lf -O $GIT_REPO/raw/$GIT_REF/dist/vespa.spec.tmpl

# Pick runtime dependencies
sed -e '/^BuildRequires:/d' \
    -e '/^Requires: %{name}/d' \
    -e 's/^Requires:/BuildRequires:/' < vespa.spec.tmpl > vesparun.spec

# Install vespa build and runtime dependencies
dnf builddep --nobest -y --spec vespa.spec.tmpl vesparun.spec
rm -f vespa.spec.tmpl vesparun.spec

# Install Ruby in build image that is required for running system test in PR jobs for both Vespa and system tests
dnf -y module enable ruby:3.1
dnf -y install \
    libffi-devel \
    libxml2-devel \
    ruby \
    ruby-devel \
    rubygems \
    rubygems-devel \
    rubygem-bigdecimal \
    rubygem-builder \
    rubygem-builder-doc \
    rubygem-concurrent-ruby \
    rubygem-concurrent-ruby-doc \
    rubygem-parallel \
    rubygem-parallel-doc \
    rubygem-rexml \
    rubygem-test-unit

# Compile two rubygems
gem install ffi libxml-ruby

#  Install extra compiler tools
gcc_version=$(rpm -qa | sed -ne "s/vespa-toolset-\([0-9][0-9]\)-meta.*/\1/p")
dnf -y install \
    clang \
    "gcc-toolset-$gcc_version-libasan-devel" \
    "gcc-toolset-$gcc_version-libtsan-devel" \
    "gcc-toolset-$gcc_version-libubsan-devel"

# shellcheck disable=SC1091
. /opt/rh/gcc-toolset/enable
/usr/lib/rpm/redhat/redhat-annobin-plugin-select.sh

printf '%s\n' \
       '# for cmake, ccache, protobuf etc:' \
       'export PATH="/opt/vespa-deps/bin:${PATH}"'              >  /etc/profile.d/enable-vespa-deps.sh

printf '%s\n'  "* soft nproc 102400"   "* hard nproc 102400"    > /etc/security/limits.d/99-nproc.conf
printf '%s\n'  "* soft core 0"         "* hard core unlimited"  > /etc/security/limits.d/99-coredumps.conf
printf '%s\n'  "* soft nofile 262144"  "* hard nofile 262144"   > /etc/security/limits.d/99-nofile.conf

if [ "$(arch)" = x86_64 ]; then
  GOARCH=amd64
else
  GOARCH=arm64
fi

# We want the newest version of golang:
GOTGZ="go1.26.0.linux-$GOARCH.tar.gz"
curl -sSL -O "https://go.dev/dl/$GOTGZ"
rm -rf /usr/local/go && tar -C /usr/local -xzf $GOTGZ
rm -f $GOTGZ
ln -sf /usr/local/go/bin/go /usr/local/bin/go
ln -sf /usr/local/go/bin/gofmt /usr/local/bin/gofmt

# Install recent aws CLI
curl -sSLf "https://awscli.amazonaws.com/awscli-exe-linux-$(arch).zip" -o "awscliv2.zip"
unzip -q awscliv2.zip
./aws/install
rm -rf aws awscliv2.zip

# Install session manager
if [ "$(arch)" = x86_64 ]; then
    dnf install -y https://s3.amazonaws.com/session-manager-downloads/plugin/latest/linux_64bit/session-manager-plugin.rpm
else
    dnf install -y https://s3.amazonaws.com/session-manager-downloads/plugin/latest/linux_arm64/session-manager-plugin.rpm
fi

# Install docker client  to avoid doing this in all pipelines.
dnf config-manager --add-repo https://download.docker.com/linux/centos/docker-ce.repo
dnf -y install docker-ce docker-ce-cli containerd.io

# Env wrapper for git access via ssh
cp -a /include/ssh-env-config.sh /usr/local/bin

# FIXME @marlon remove hardcoded versions and fetch latest after updating usage
# Refer to https://blog.sigstore.dev/cosign-3-0-available/
# COSIGN_VERSION=$(curl https://api.github.com/repos/sigstore/cosign/releases/latest | grep tag_name | cut -d : -f2 | tr -d "v\", ")
COSIGN_VERSION=2.6.1
echo "✍️ Installing cosign version ${COSIGN_VERSION}"
dnf install -y "https://github.com/sigstore/cosign/releases/download/v${COSIGN_VERSION}/cosign-${COSIGN_VERSION}-1.$(arch).rpm"

# syft generates SBOMs for the container images built with this image
SYFT_VERSION=1.56.0
echo "📦 Installing syft version ${SYFT_VERSION}"
case "$(arch)" in
  x86_64)  SYFT_ARCH=amd64; SYFT_SHA256=536d114826817e44becf9ac7e19b9543685bbcad17a143624004a09b3f6579be ;;
  aarch64) SYFT_ARCH=arm64; SYFT_SHA256=9faa25b9d9951a4e7314e04b3787e069d51a08ddb240a18b9a590bec183d2a94 ;;
esac
curl -sSfL -o /tmp/syft.rpm "https://github.com/anchore/syft/releases/download/v${SYFT_VERSION}/syft_${SYFT_VERSION}_linux_${SYFT_ARCH}.rpm"
echo "${SYFT_SHA256}  /tmp/syft.rpm" | sha256sum --check --strict
dnf install -y /tmp/syft.rpm
rm -f /tmp/syft.rpm

TRIVY_VERSION=$(curl -sSL https://api.github.com/repos/aquasecurity/trivy/releases/latest |  jq -re '.tag_name|sub("^v";"")')
KUBECTL_VERSION="1.34.3"
echo "⎈ Installing trivy version ${TRIVY_VERSION} and kubectl version ${KUBECTL_VERSION}"
if [ "$(arch)" = x86_64 ]; then
  dnf install -y "https://github.com/aquasecurity/trivy/releases/download/v${TRIVY_VERSION}/trivy_${TRIVY_VERSION}_Linux-64bit.rpm"
  curl -L -o /usr/local/bin/kubectl "https://dl.k8s.io/release/v${KUBECTL_VERSION}/bin/linux/amd64/kubectl"
else
  dnf install -y "https://github.com/aquasecurity/trivy/releases/download/v${TRIVY_VERSION}/trivy_${TRIVY_VERSION}_Linux-ARM64.rpm"
  curl -L -o /usr/local/bin/kubectl "https://dl.k8s.io/release/v${KUBECTL_VERSION}/bin/linux/arm64/kubectl"
fi
chmod 755 /usr/local/bin/kubectl

# Install helm for package management in Kubernetes
/include/get_helm.sh --version 3.19.4

# Install crane for image management
GOPATH=/usr/local go install github.com/google/go-containerregistry/cmd/crane@v0.21.5

# Install siad for Buildkite provider
# FIXME @marlon remove hardcoded version and fetch latest after updating usage
ATHENZ_VERSION="1.11.67"
echo "🔑 Installing athenz version ${ATHENZ_VERSION} and building siad for buildkite"
curl -Lf -O https://github.com/AthenZ/athenz/archive/refs/tags/v${ATHENZ_VERSION}.tar.gz
tar zxf v${ATHENZ_VERSION}.tar.gz
(
  cd "/athenz-${ATHENZ_VERSION}/provider/buildkite/sia-buildkite"
  GOTOOLCHAIN=auto /usr/bin/go build -v ./cmd/siad
  mv ./siad /usr/local/bin
)
rm -rf v${ATHENZ_VERSION}.tar.gz athenz-${ATHENZ_VERSION} /root/go

echo "🐍 Set default python to the newest installed and make sure it has pip"
PYBIN="$(ls /usr/bin/python3* | grep -E "/usr/bin/python3.[0-9]+$" |sort -n -k2 -t.|tail -1)"
alternatives --set python3 "$PYBIN"
dnf install -y "$(basename "$PYBIN")"-pip

# Install pip dependencies
pip3 install --upgrade pip
pip3 install requests

# Add factory command
curl -L -o /usr/local/bin/factory-command "https://raw.githubusercontent.com/vespa-engine/vespa/refs/heads/master/.buildkite/factory-command.sh"
chmod 755 /usr/local/bin/factory-command

# Cleanup
dnf clean all --enablerepo='*'
rm -rf /var/cache/yum
