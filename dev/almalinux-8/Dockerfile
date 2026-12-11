# Copyright Vespa.ai. Licensed under the terms of the Apache 2.0 license. See LICENSE in the project root.

FROM docker.io/vespaengine/vespa-build-almalinux-8:latest@sha256:8c6f94b45af6412a6e115bd5a40cf988ff844c9534f35558fd2ef71a886a71a3

# Install sshd, man-db, nice-to-have packages and system test dependencies
RUN dnf -y install \
        vespa-cmake \
        vespa-ccache \
        bind-utils \
        openssh-server \
        xorg-x11-xauth \
        rsync \
        nmap-ncat \
        vim \
        wget \
        emacs \
        gcc-toolset-15-gdb \
        man-db \
        man-pages \
        hunspell-en \
        kdesdk-kcachegrind \
        python3-pip \
        graphviz && \
    pip3 install --upgrade pip && \
    pip3 install numpy xgboost scikit-learn cbor2 requests && \
    dnf -y module install nodejs:18 && \
    npm install -g @anthropic-ai/claude-code && \
    npm install -g @openai/codex && \
    dnf clean all --enablerepo=\*

RUN useradd -M -d /opt/vespa -s /usr/sbin/nologin vespa

STOPSIGNAL SIGRTMIN+3

CMD [ "/usr/sbin/init" ]
