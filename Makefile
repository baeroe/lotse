.PHONY: cert build run test live shots readme-shots target selftest eval bench stt-demo stt-bench stt-record logs trace

ROOT := $(CURDIR)
# Eigene Einstellungen ohne Commit, z. B. export LOTSE_SIGN_IDENTITY := Apple Development: … (siehe README)
-include local.mk
APP := build/Lotse.app
SELFTEST_RESULT := $(ROOT)/build/selftest.txt
TRACE ?= $(HOME)/Library/Logs/Lotse/trace-$(shell date +%F).jsonl

cert:
	scripts/make-signing-cert.sh

build:
	scripts/bundle.sh

run: build
	pkill -x Lotse || true; n=0; while pgrep -x Lotse >/dev/null && [ $$n -lt 50 ]; do sleep 0.1; n=$$((n+1)); done # sonst greift open die noch beendende Instanz (-600)
	open $(APP)

test:
	swift test

live:
	LOTSE_LIVE=1 swift test

# Direkt statt per open -W: nur so kommt der Exit-Code an (Rendern braucht keine Rechte).
shots: build
	pkill -x Lotse || true; n=0; while pgrep -x Lotse >/dev/null && [ $$n -lt 50 ]; do sleep 0.1; n=$$((n+1)); done # sonst greift open die noch beendende Instanz (-600)
	mkdir -p build/shots
	$(APP)/Contents/MacOS/Lotse --render-shots $(ROOT)/build/shots

# Bilder fürs README (englische Oberfläche, nur Demo-Daten) nach docs/screenshots/. Über das Debug-Binary von `swift build`,
# nicht über build/Lotse.app: baut das Bundle nicht neu und beendet keine laufende Lotse; LOTSE_HOME zeigt auf einen Temp-Ordner.
README_SHOTS := island-confirm-readme-dark.png:island-confirm.png island-attention-3-dark.png:island-attention.png attention-panel-dark.png:attention-panel.png settings-tools-readme-light.png:settings-tools.png settings-changes-tool-light.png:settings-changes-tool.png
readme-shots:
	swift build --product Lotse
	rm -rf build/readme-shots && mkdir -p build/readme-shots/home docs/screenshots
	LOTSE_HOME=$(ROOT)/build/readme-shots/home "$$(swift build --show-bin-path)/Lotse" --render-shots $(ROOT)/build/readme-shots --language en
	@for pair in $(README_SHOTS); do cp "build/readme-shots/$${pair%%:*}" "docs/screenshots/$${pair##*:}"; done
	@ls -l docs/screenshots

target: build
	pkill -x ClickTarget || true
	rm -f $(ROOT)/build/clicktarget.log
	build/ClickTarget --log $(ROOT)/build/clicktarget.log &

selftest: build
	pkill -x Lotse || true; n=0; while pgrep -x Lotse >/dev/null && [ $$n -lt 50 ]; do sleep 0.1; n=$$((n+1)); done # sonst greift open die noch beendende Instanz (-600)
	rm -f $(SELFTEST_RESULT)
	open -W $(APP) --args --selftest $(SELFTEST_RESULT)
	@test -f $(SELFTEST_RESULT) || { echo "Keine Ergebnisdatei: Lotse ist vermutlich abgestürzt."; exit 1; }
	@cat $(SELFTEST_RESULT)
	@! grep -q FAIL $(SELFTEST_RESULT) || { echo "Selbsttest: FAIL"; exit 1; }
	@[ "$$(tail -n 1 $(SELFTEST_RESULT))" = "DONE" ] || { echo "Selbsttest nicht bis DONE gelaufen."; exit 1; }

# Modell-Prüfstand in der Sandbox (Tests/Eval): nur Ollama ist echt, MCP-Server, Bildschirm und Opener sind Attrappen.
# Schwelle 75 %: Im Modellvergleich (docs/bench/2026-12-16-1924.md) lag qwen4-128k auf Stufe Niedrig je Lauf bei 76-88 %.
# make eval [SCENARIOS="id …"]: nur diese Szenarien.
# FIXTURES=<ordner> (eval und bench): eigenes Fixture-Bündel statt Tests/Eval (Aufbau wie dort, z. B. Tests/Eval/private).
# In Anführungszeichen übergeben (Pfade mit Leerzeichen gehen); ein führendes ~/ löst das Makefile selbst auf.
FIXTURES_DIR = $(patsubst ~/%,$(HOME)/%,$(FIXTURES))
EVAL_MIN_PASS := 75
eval:
	swift run LotseBench --eval --min-pass $(EVAL_MIN_PASS) $(if $(FIXTURES),--fixtures "$(FIXTURES_DIR)") $(if $(SCENARIOS),--scenarios "$(SCENARIOS)")

# make bench [MODELS="a b"] [THINK="Niedrig"] [RUNS=3] [SCENARIOS="id …"] [PROMPT=en|de] [FIXTURES=<ordner>]: alle oder gewählte Modelle aus
# Tests/Eval/models.json, alle oder gewählte Stufen; PROMPT=en|de erzwingt eine Fassung des Systemprompts (sonst die zur Antwortsprache).
RUNS ?= 3
bench:
	swift run LotseBench --runs $(RUNS) $(if $(FIXTURES),--fixtures "$(FIXTURES_DIR)") $(if $(MODELS),--models "$(MODELS)") $(if $(THINK),--think "$(THINK)") $(if $(SCENARIOS),--scenarios "$(SCENARIOS)") $(if $(PROMPT),--prompt $(PROMPT))

# Prüfstand der Spracherkennung (docs/voice.md): make stt-bench [SAMPLES=<ordner>] [STT_URL=http://…] [STT_MODEL=whisper-1] [NOISE=20]
# Apple (SpeechAnalyzer) und ohne STT_URL nichts weiter; mit STT_URL auch der OpenAI-kompatible Endpunkt, je mit und ohne words.md.
# Ohne SAMPLES die synthetischen Proben aus Tests/STT/demo (make stt-demo erzeugt sie per `say` aus sentences.tsv).
# Über das Debug-Binary wie readme-shots: baut build/Lotse.app nicht neu und beendet keine laufende Lotse.
SAMPLES ?= Tests/STT/demo
SAMPLES_DIR = $(patsubst ~/%,$(HOME)/%,$(SAMPLES))
STT_MODEL ?= whisper-1
stt-demo: Tests/STT/demo/.generated
Tests/STT/demo/.generated: Tests/STT/demo/sentences.tsv scripts/stt-demo.sh
	scripts/stt-demo.sh Tests/STT/demo
	@touch $@
stt-bench: $(if $(filter Tests/STT/demo,$(SAMPLES)),stt-demo)
	swift build --product Lotse
	"$$(swift build --show-bin-path)/Lotse" --stt-bench "$(SAMPLES_DIR)" --model "$(STT_MODEL)" $(if $(STT_URL),--url "$(STT_URL)",--engines apple) $(if $(NOISE),--noise $(NOISE))

# Eigene Proben aufnehmen: startet build/Lotse.app mit LOTSE_STT_SAMPLES; jede Aufnahme der Sprechtaste landet als WAV plus
# Vorschlag (# ungeprüft) im Ordner. Zurück zum Normalbetrieb: make run. RECORD=<ordner> (Standard Tests/STT/private, gitignored).
RECORD ?= Tests/STT/private
stt-record: build
	pkill -x Lotse || true; n=0; while pgrep -x Lotse >/dev/null && [ $$n -lt 50 ]; do sleep 0.1; n=$$((n+1)); done # sonst greift open die noch beendende Instanz (-600)
	mkdir -p "$(RECORD)"
	open --env LOTSE_STT_SAMPLES="$(abspath $(patsubst ~/%,$(HOME)/%,$(RECORD)))" $(APP)
	@echo "Lotse nimmt Proben nach $(RECORD) auf. Danach: .txt prüfen, erste Zeile löschen, make stt-bench SAMPLES=$(RECORD) …"

logs:
	log stream --predicate 'subsystem == "dev.hauss.lotse"' --level debug

trace:
	@jq -s -r -f scripts/trace.jq "$(TRACE)"
