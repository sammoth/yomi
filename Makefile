# `make app` builds build/Yomi.app; the scripts say more.
.PHONY: app icon test

app:
	scripts/build-app.sh

icon:
	scripts/build-icon.sh

test:
	swift test
