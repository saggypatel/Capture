.PHONY: all build icons clean install

all: build

build:
	./scripts/build.sh

icons:
	./scripts/generate-icons.sh

clean:
	rm -rf build

# Optional: copy the built, ad-hoc signed app into /Applications.
install: build
	rm -rf /Applications/Capture.app
	ditto build/Capture.app /Applications/Capture.app
	@echo "Installed /Applications/Capture.app"
