# ============================================================
# SHELL SETTINGS
# ============================================================

SHELL := /bin/bash
.SHELLFLAGS := -eu -o pipefail -c
.ONESHELL:

.DEFAULT_GOAL := help

FRAMEWORK_ROOT := $(abspath $(dir $(lastword $(MAKEFILE_LIST))))

PROJECT_ROOT ?= $(CURDIR)

export PROJECT_ROOT

# ============================================================
# USER CONFIGURABLE VARIABLES
# ============================================================

PYTHON ?= python3

CONFIG ?=
CONFIGS ?=
SEED ?=
SEEDS ?=
CYCLES ?=
TIMEOUT ?=

RUN ?=
STAGE ?= detailedplacement
WAVE ?=

SKY130_LIBERTY ?=

export PYTHON CONFIG CONFIGS
export SEED SEEDS CYCLES TIMEOUT
export RUN STAGE WAVE
export SKY130_LIBERTY

FLOW := bash "$(FRAMEWORK_ROOT)/scripts/flow.sh"

TARGETS := help doctor versions validate elaborate compile \
           lint-verible lint-verilator regression coverage negative \
           fault-injection synth synth-tech schematic wave physical \
           layout klayout report dashboard clean

.PHONY: $(TARGETS) sim directed lint regression-seeded code-coverage \
        invalid-params openlane all full

$(TARGETS):
	@$(FLOW) $@

sim: compile
	@$(FLOW) sim-only

lint: lint-verible lint-verilator
directed: sim
regression-seeded: regression
code-coverage: coverage
invalid-params: negative
openlane: physical

all:
	+@$(MAKE) elaborate
	$(MAKE) lint
	$(MAKE) sim
	$(MAKE) synth

full:
	+@$(MAKE) all
	$(MAKE) regression
	$(MAKE) negative
	$(MAKE) coverage
	$(MAKE) synth-tech
	$(MAKE) physical
	$(MAKE) report


# ============================================================
# Docker-based reproducible verification
# ============================================================

DOCKER_IMAGE ?= rtl-eda:202612

.PHONY: docker-build docker-run docker-regression

# Build the centralized Docker image
docker-build:
	docker build -t "$(DOCKER_IMAGE)" "$(FRAMEWORK_ROOT)"

# Enter the Docker environment interactively
docker-run:
	docker run --rm -it \
		--user "$$(id -u):$$(id -g)" \
		-v "$(PROJECT_ROOT):/project" \
		-v "$(FRAMEWORK_ROOT):/framework:ro" \
		-e PROJECT_ROOT=/project \
		-e FRAMEWORK_ROOT=/framework \
		-w /project \
		"$(DOCKER_IMAGE)" bash

# Build the image and execute regression
docker-regression: docker-build
	docker run --rm \
		--user "$$(id -u):$$(id -g)" \
		-v "$(PROJECT_ROOT):/project" \
		-v "$(FRAMEWORK_ROOT):/framework:ro" \
		-e PROJECT_ROOT=/project \
		-e FRAMEWORK_ROOT=/framework \
		-w /project \
		"$(DOCKER_IMAGE)" \
		bash -c 'make versions && \
		         make lint-verilator && \
		         make sim && \
		         make regression'
