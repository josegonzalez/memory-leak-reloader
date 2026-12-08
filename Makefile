# memory-leak-reloader Makefile. The e2e target uses an ISOLATED kubeconfig and
# a dedicated kind cluster; it never touches ~/.kube/config or the current
# context.

IMG ?= ghcr.io/josegonzalez/memory-leak-reloader:dev
KIND_CLUSTER ?= memreload-e2e
KUBECONFIG_E2E ?= ./tmp/claude/$(KIND_CLUSTER).kubeconfig

# CLI tools are pinned as Go modules under tools/<name> (one module per tool so
# their dependencies don't collide), which lets dependabot keep them current.
# `make tools` builds them all into bin/tools.
TOOLS_BIN := $(CURDIR)/bin/tools
HELM := $(TOOLS_BIN)/helm
HELM_DOCS := $(TOOLS_BIN)/helm-docs
CONTROLLER_GEN := $(TOOLS_BIN)/controller-gen
SETUP_ENVTEST := $(TOOLS_BIN)/setup-envtest

.PHONY: all build tools test unit envtest e2e lint vet fmt docker-build helm-lint helm-docs clean generate manifests

all: build

build:
	go build -o bin/manager ./cmd

tools:
	@for dir in tools/*/; do GOBIN=$(TOOLS_BIN) go -C $$dir install tool || exit 1; done

# Code generation. controller-gen is pinned in tools/controller-gen.

# generate writes api/v1alpha1/zz_generated.deepcopy.go.
generate: tools
	$(CONTROLLER_GEN) object:headerFile=hack/boilerplate.go.txt paths=./api/...

# manifests writes the MemoryLeakPolicy CRD to the chart's files/ dir, the single
# generated source consumed by both the Helm chart and the envtest harness.
manifests: tools
	$(CONTROLLER_GEN) crd paths=./api/... output:crd:dir=charts/memory-leak-reloader/files

fmt:
	gofmt -w $(shell find . -name '*.go' -not -path './vendor/*')

vet:
	go vet ./...

lint: vet
	@command -v golangci-lint >/dev/null 2>&1 && golangci-lint run ./... || echo "golangci-lint not installed; ran go vet only"

# Unit tests (no cluster needed).
unit:
	go test ./... -race -count=1

# envtest-backed tests (controller-runtime test apiserver). Requires setup-envtest.
ENVTEST_K8S_VERSION ?= 1.34.0
envtest: tools
	KUBEBUILDER_ASSETS="$$($(SETUP_ENVTEST) use $(ENVTEST_K8S_VERSION) -p path)" go test ./test/envtest/... -count=1

test: unit

# Full kind-based e2e with an isolated kubeconfig. The cluster is created and
# destroyed by the suite; KUBECONFIG points only at the isolated file.
e2e: tools
	@mkdir -p $(dir $(KUBECONFIG_E2E))
	PATH=$(TOOLS_BIN):$$PATH KIND_CLUSTER=$(KIND_CLUSTER) KUBECONFIG=$(KUBECONFIG_E2E) IMG=$(IMG) \
		go test ./test/e2e/... -tags e2e -timeout 30m -count=1 -v

docker-build:
	docker build -t $(IMG) .

helm-lint: tools
	$(HELM) lint charts/memory-leak-reloader
	$(HELM) template memreload charts/memory-leak-reloader --set scope.mode=cluster >/dev/null

# helm-docs regenerates the chart README from README.md.gotmpl and the `# --`
# annotations in values.yaml. Pinned in tools/helm-docs so local and CI output
# are byte-identical; the CI drift check reruns this target and fails on any
# diff.
helm-docs: tools
	$(HELM_DOCS) --chart-search-root charts --sort-values-order file

clean:
	rm -rf bin ./tmp/claude/$(KIND_CLUSTER).kubeconfig
