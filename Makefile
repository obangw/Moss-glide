.PHONY: build test run
build:
	./Scripts/build.sh
test:
	./Scripts/test.sh
run: build
	open .build/OpenGlide.app

.PHONY: check-audio
check-audio:
	./Scripts/test.sh .build --audio-graph
