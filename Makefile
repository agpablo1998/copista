# Copista: common tasks. `make help` lists them.

# `swift test` needs Xcode's test frameworks. With only Apple's Command Line Tools installed
# they exist but are not on the default search path, so point at them.
CLT_FRAMEWORKS := /Library/Developer/CommandLineTools/Library/Developer/Frameworks
CLT_LIB := /Library/Developer/CommandLineTools/Library/Developer/usr/lib
ifeq ($(shell xcode-select -p 2>/dev/null),/Library/Developer/CommandLineTools)
TEST_FLAGS := -Xswiftc -F -Xswiftc $(CLT_FRAMEWORKS) -Xlinker -F -Xlinker $(CLT_FRAMEWORKS) \
	-Xlinker -rpath -Xlinker $(CLT_FRAMEWORKS) -Xlinker -L -Xlinker $(CLT_LIB) -Xlinker -rpath -Xlinker $(CLT_LIB)
endif

BIN = $(shell swift build -c release --show-bin-path)/copista
ACCURACY_DIR ?= .build/accuracy

.PHONY: help build test app install uninstall status accuracy clean

help: ## Show this list
	@grep -E '^[a-z-]+:.*##' $(MAKEFILE_LIST) | awk -F ':.*## ' '{printf "  make %-10s %s\n", $$1, $$2}'

build: ## Compile the command-line binary
	swift build -c release

test: ## Run the unit tests
	swift test $(TEST_FLAGS)

app: ## Build dist/Copista.app
	scripts/build-app.sh

install: ## Build, install to /Applications, start it and start at login
	scripts/install.sh

uninstall: ## Stop and remove the app (settings are kept)
	scripts/uninstall.sh

status: ## Print the installed app's state as JSON
	@if [ -x /Applications/Copista.app/Contents/MacOS/copista ]; then /Applications/Copista.app/Contents/MacOS/copista status; \
	else "$(HOME)/Applications/Copista.app/Contents/MacOS/copista" status; fi

accuracy: build ## Score text capture against rendered pages with known content (needs Google Chrome)
	@for set in "" --holdout --languages --styles --styles-holdout --symbols --symbols-holdout --symbols-holdout-b; do \
		name=$${set:-"--tuning"}; echo "== $${name#--}"; \
		python3 Tests/accuracy/validate.py "$(BIN)" "$(ACCURACY_DIR)/$${name#--}" $$set | sed -n '/SUMMARY/,$$p'; \
	done

clean: ## Remove build output
	swift package clean
	$(RM) -r dist
