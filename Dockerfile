FROM registry.redhat.io/openshift/golang-builder:golang-builder-v1.27-rhel9 as builder
WORKDIR /go/src/github.com/openshift/jobset-operator
COPY . .

ENV GOEXPERIMENT=strictfipsruntime
ENV GOFIPS140=v1.26.0
ENV CGO_ENABLED=0

RUN make build --warn-undefined-variables

FROM registry.access.redhat.com/ubi9/ubi-minimal:latest@sha256:47b58c9be571650bbf7007cd1a8249889cf72c0bfc2b01e62256284911d9d986
COPY --from=builder /go/src/github.com/openshift/jobset-operator/jobset-operator /usr/bin/
RUN mkdir /licenses
COPY --from=builder /go/src/github.com/openshift/jobset-operator/LICENSE /licenses/.

LABEL com.redhat.component="Job Set Operator"
LABEL description="JobSet is a Kubernetes-native API for managing a group of k8s Jobs as a unit. It aims to offer a unified API for deploying HPC (e.g., MPI) and AI/ML training workloads (PyTorch, Jax, Tensorflow etc.) on Kubernetes."
LABEL name="job-set/jobset-rhel9-operator"
LABEL cpe="cpe:/a:redhat:job_set:1.0::el9"
LABEL release="1.0.2"
LABEL version="1.0.2"
LABEL summary="JobSet is a Kubernetes-native API for managing a group of k8s Jobs as a unit."
LABEL io.k8s.display-name="Job Set" \
      io.k8s.description="This is an operator to manage the Job Set" \
      io.openshift.tags="openshift,jobset-operator" \
      com.redhat.delivery.appregistry=true \
      maintainer="AOS workloads team, <aos-workloads@redhat.com>"
USER 1001
