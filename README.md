# APT · EE3070 Smart White Cane

**English** | [简体中文](README.zh-CN.md)

Course project for CityU EE3070 (L01 · Group 7). A standard folding white cane fitted with a Raspberry Pi 5, a Raspberry Pi Pico H, range sensors and a camera. It warns about obstacles and road hazards ahead through voice and vibration. One spoken sentence starts walking navigation, and a button press asks "what's in front of me?"

> **Status**: a course demo prototype. All automated tests use simulated hardware. The real device has only had bench tests and short checks: no field trip acceptance, and no visually impaired user has used it. Every number below comes from a test record in `docs/`; see each document for its scope.

---

## What it does

| Feature | How to use it | Where it lives |
|---|---|---|
| **Voice wake** | Say "Hey APT" (or "嘿，阿帕次" in Mandarin); no button needed. The full transcript is matched against the wake phrase; there is no keyword-spotting model | `pi/cane/vision/wake_word.py`, [notes](docs/pi-voice-wake.md) |
| **Spoken-destination navigation** | "Hey APT, take me to the nearest MTR station". Searches places near the iPhone's location, reads out the nearest 3, and starts once you press **K1**. Announces each turn; if you walk the wrong way it tells you and replans | `pi/cane/vision/destination_dialogue.py`, `pi/cane/nav/` |
| **Ask what's ahead (K4)** | Press **K4**, or ask after waking it; the camera frame goes to a cloud vision model for the answer | `pi/cane/vision/wake_assistant.py`, [notes](docs/pi-k4-vision.md) |
| **Range sensors first** | When you ask "can I walk forward?" and a range sensor reads something close, the cane answers locally, "obstacle about N cm ahead", without waiting for the cloud. The cloud only describes what it sees and never says "you can walk" | `_walkable_answer` in `wake_assistant.py` |
| **Road hazard alerts** | The camera spots puddles, potholes or broken pavement, and stairs; in awareness mode it also warns about crowds | `pi/cane/vision/`, [alert rules](docs/v1-voice-alerts.md) |
| **Crossing hand-off** | At a crossing on the route the cane asks you to stop, judge for yourself, then press K1 to continue. The cane **does not decide** whether it is safe to cross | `pi/cane/nav/navigator.py` |
| **Single output arbiter** | All speech and vibration go through one queue. Safety prompts can cut into navigation sentences; no left/right instruction is given until heading is confirmed | `pi/cane/arbiter.py` |
| **Pico watchdog** | The Pi sends a heartbeat every 0.5 s; if the Pico hears nothing for 3 s it sounds the buzzer and vibrates on its own | `pico/main.py` |

English and Mandarin are supported; navigation turn prompts come in both languages.

---

## Hardware

| Part | Notes |
|---|---|
| Raspberry Pi 5 | Main computer: vision, speech, navigation and output arbitration |
| Raspberry Pi Pico H (MicroPython) | Reads range sensors and buttons, drives vibration and buzzer; talks to the Pi over USB serial (JSON lines, about 20 frames/s) |
| Benewake TFmini-S lidar | Pico UART1 (GP8/GP9), angled down at the ground ahead |
| HC-SR04 ultrasonic × 2 | Mounted on the **left and right** sides of the box, covering front-left and front-right obstacles. See the note below |
| Logitech C270 USB camera × 1 | 640×480, 15 fps |
| Buttons K1–K4 | Pico GP10–GP13 |
| Vibration motor, active buzzer, COB light | Pico GP14 (PWM), GP16, GP15 (PWM) |
| Earphones | AirPods (Bluetooth) or USB earphones via PipeWire, chosen on the preview page |
| Microphone | Earphone mic or USB mic |
| Location | From an iPhone Safari page (HTTPS); the cane has no GPS of its own |

> **Ultrasonic naming does not match the hardware**: the two HC-SR04s are mounted left and right, but the code keeps the names from an early design with one sensor facing forward and one tilted up for head height: `front`/`up` (serial fields `f`/`u`, `front_m`/`up_m` on the Pi). The head-height warning in `pi/cane/hazard.py` (`obstacle_head`, 1.2 m) was written for the tilted-up sensor and does not match the current mounting; until it is changed to left/right, do not treat it as head-height detection. Pins: `front` is GP2/GP3, `up` is GP4/GP5 (`pico/config.py`).

### Buttons

| Key | Short press | Long press |
|---|---|---|
| K1 (ok) | Confirm: start, heading aligned, crossing judged by yourself | Help tone (local only, nothing is sent out) |
| K2 (dest) | Start or end speaking a destination | Stop navigation |
| K3 (repeat) | Repeat the current navigation prompt | Switch language |
| K4 (mode) | Ask what's ahead when the cloud assistant is connected; otherwise toggle the COB light | Test mode |

---

## System overview

```
iPhone (hotspot) ── Safari location page (HTTPS 8443) ──┐
                                                       ▼
┌────────────────────── Raspberry Pi 5 ──────────────────────┐
│ python -m cane.vision.v2 (unified service, user systemd)   │
│  ├ camera → road hazard / crowd detection (local, ~1/s)    │
│  ├ wake + speech recognition (SenseVoice)                  │
│  │     → K2 destination dialogue / K4 ask what's ahead     │
│  │                  └→ cloud vision/chat model (Grok, gw)  │
│  ├ navigation (AMap / openrouteservice) + crossing handoff │
│  ├ single output arbiter → PipeWire → AirPods / USB        │
│  └ preview & assistant page 127.0.0.1:8000 (/assistant/)   │
└───────────────┬────────────────────────────────────────────┘
                │ USB serial (heartbeat, range frames, keys, vibration)
┌───────────────▼──────────── Pico H ─────────────────────────┐
│ TFmini-S · HC-SR04 ×2 · K1–K4 · motor · buzzer · COB light  │
└─────────────────────────────────────────────────────────────┘
```

Spoken answers are synthesised locally with Piper. Hazard alerts and turn prompts are pre-generated local WAV files, so no network TTS is used at runtime.

---

## Running it

### 1. Install

```bash
python3 -m venv --system-site-packages .venv && . .venv/bin/activate
pip install -e '.[camera-v2,assistant,iphone,sensevoice]'
```

Requires Python ≥ 3.11. For model setup see [ground mode install](docs/pi-ground-local.md) and [K4 and SenseVoice](docs/pi-k4-vision.md). Weights, WAVs, videos and logs are not committed.

### 2. Configuration and secrets

- `config/config.toml`: navigation and sensor settings; copy from `config/config.example.toml` and edit.
- `config/camera.unified.toml`: unified service settings; copy from `config/camera.v2.toml`. Set `[navigation] enabled = true`, set `[assistant]` to `mode = "psyche_grok"` and `asr_backend = "sensevoice"`, and set `[distance] mode = "pico"`.
- Secrets go only in the env file `~/.config/smart-cane/psyche.env` (mode 600, template in `.env.example`), **never in TOML and never committed**:
  - `PSYCHE_API_KEY`, `PSYCHE_VISION_MODEL`, `PSYCHE_BASE_URL`: cloud model
  - `AMAP_KEY` (mainland China) or `ORS_KEY` (Hong Kong, openrouteservice): maps
- Pick the map service with `[nav] provider` = `amap` or `ors`. An AMap key returns error 10045 for Hong Kong coordinates, so use `ors` in Hong Kong; see [map provider switch](docs/pi-map-provider.md).

### 3. Start

```bash
python -m cane.vision.v2 --config config/camera.unified.toml --mode awareness
```

In deployment it runs as the user service `smart-cane-camera.service`; the template is `deploy/camera-v2-user.service`. Full steps: [unified service](docs/pi-unified.md), [iPhone pairing](docs/pi5-iphone-navigation.md), [cloud gateway deployment](docs/pi-psyche-migration.md), [earphone output](docs/pi-audio-outputs.md).

### 4. Pico firmware

```bash
pip install mpremote
mpremote cp pico/*.py :
```

Copy to the Pico root; `main.py` runs after a reset. The pin table is in `pico/config.py`.

### 5. Tests

```bash
pip install -e '.[web,pi,vision,camera-v2,asr,sensevoice,assistant,test]' ruff
python -m pytest -q
python -m ruff check --select E9,F63,F7,F82 pi pico tools tests
```

GitHub Actions runs these on every PR and every push to main. CI uses simulated hardware only and cannot test volume, recognition rate, compute load or real wiring; see [development workflow](docs/workflow.md).

### Tools that need no hardware

| Tool | Purpose |
|---|---|
| `tools/cane_route_check.py` | Simulates a real-time walk on a real route at one fix per second, checks every turn prompt, and injects wrong turns, location jumps and walking back |
| `tools/cane_rehearsal.py` | Walks through K1–K4 and the wake flow on a computer |
| `tools/cane_voice_samples.py` | Local web page to record wake-phrase samples and see the SenseVoice transcript and whether it wakes |
| `tools/cane_demo_location.py` | Simulated location for demos (**say during a demo that the location is simulated**) |
| `distance_mac_viewer/` | macOS Chrome page for range and parts testing: live TFmini-S and both ultrasonic readings; tests motor, buzzer, light and buttons |

### iPhone companion app (Walk Nav)

`navigation_24h/ios/` is the companion iPhone app (v1.5, display name "Walk Nav", bundle ID `hk.ee3070.NavigationCompanion`, iOS 17). It can do voice walking navigation on its own without the cane: say "Hey APT, take me to the nearest MTR station" and it uses Apple Maps to find the place and plan the route, announces each turn, and replans if you walk the wrong way. UI and speech support English (default) and Mandarin. The turn rules (`Protocol/WalkGuide.swift`) and wake-phrase matching (`Protocol/VoiceCommands.swift`) are ported from `pi/cane/nav/navigator.py` and `pi/cane/vision/wake_word.py`; change both sides together.

```bash
swift test --package-path navigation_24h/ios --scratch-path /tmp/ios-build   # pure logic tests (64)
xcodebuild -project navigation_24h/ios/NavigationCompanion.xcodeproj -scheme NavigationCompanion \
  -configuration Debug -destination 'generic/platform=iOS' DEVELOPMENT_TEAM=<your team> build
```

The key for cloud destination parsing is read from the phone's Keychain, not from the code. The simulator has no on-device speech recognition, so the microphone path can only be tested on a real phone. When demoing the cane, turn off listening on the phone, or the phone and the cane will both answer the wake phrase. The Bluetooth pairing part of `navigation_24h/ios/README.md` belongs to an ESP32 portable navigation device on another branch; that code is not on main.

---

## Numbers from the test records

| Item | Result | Source |
|---|---|---|
| "Hey APT" wake | 90 of 99 wake samples recorded by one team member woke it; 0 false wakes across 3 ordinary recordings and 81 everyday sentences | [pi-voice-wake.md](docs/pi-voice-wake.md) |
| Simulated real-time walk | One fix per second on real routes; found and fixed 4 problems: no prompt when walking the wrong way, long silence after a replan, first fix cutting into speech, distance rounding | commit `e2ac572`, tool `tools/cane_route_check.py` |
| Pi on-device preview | Preview about 11.6 FPS, capture 14.9 FPS; each road check about once per second; 59.3 °C, no throttling | [pi-deployment-20261103.md](docs/pi-deployment-20261103.md) |
| K4 cloud Q&A | Cloud vision 6.4–13.0 s per call; about 18 s from button press to the start of the answer (Pi 5 + AirPods Pro, 2026-11-23) | [pi-k4-vision.md](docs/pi-k4-vision.md) |

---

## Known limitations

- **No testing with visually impaired users** and no field trip acceptance. Known vision issues: late puddle alerts, pothole false positives in mixed video, repeated stair alerts, missed crowds in top-down shots; stair acceptance did not pass, see [stair acceptance](docs/pi-stair-acceptance-results-20261030.md).
- **The cane has no GPS**; location comes from the phone, and turn prompts are unreliable in small areas.
- **The cane does not decide whether it is safe to cross a road**, and never says "you can walk".
- The wake rate was measured with one team member's voice only; CPU load of always-on listening on the Pi was not measured. The microphone also picks up nearby people talking.
- Cloud answers take more than 10 seconds. AirPods do not reconnect automatically after power-on and need a manual `bluetoothctl connect`.
- openrouteservice has not been tested on the Pi with a real phone in Hong Kong.
- The ultrasonic names in code do not match how they are mounted; see the hardware section above.

---

## Layout

```
pi/cane/            Python package for the Pi
  vision/           unified service v2, road and crowd detection, wake, cloud assistant, destination dialogue, earphone output
  nav/              map providers (amap / ors / google), navigator
  voice/            recording, recognition and preset destinations for the early python -m cane
  web/              diagnostics page, iPhone location page and pairing
  arbiter.py …      output arbiter, hazard assessment, state machine, Pico link, prompt catalogue
pico/               Pico MicroPython firmware (pins, ultrasonic, TFmini, buttons, outputs, protocol)
config/             config examples (TOML), scene and model lists
deploy/             systemd service templates
tools/              prompt generation, phone pairing, route check, rehearsal, model setup, replay checks
tests/              pytest
distance_mac_viewer/  macOS range and parts test page
navigation_24h/ios/   iPhone companion app (Walk Nav, Swift)
docs/               design, deployment and validation records
```

There is also an early entry point, `python -m cane` (`deploy/cane.service`): the standalone navigation and sensor controller from the October design. Its code still contains parts such as dual-camera depth that the current unified service does not use.

## Documentation

Most documents in `docs/` are written in Chinese.

- Current: [unified service](docs/pi-unified.md) · [voice wake](docs/pi-voice-wake.md) · [K4 ask what's ahead](docs/pi-k4-vision.md) (its "can walk / can't walk" section is out of date; the code is authoritative) · [K2 destination dialogue](docs/pi-grok-destination.md) · [map provider switch](docs/pi-map-provider.md) · [iPhone pairing](docs/pi5-iphone-navigation.md) · [cloud gateway deployment](docs/pi-psyche-migration.md) · [earphone output](docs/pi-audio-outputs.md) · [development workflow](docs/workflow.md)
- Vision: [latest on-device deployment](docs/pi-deployment-20261103.md) · [alert rules](docs/v1-voice-alerts.md) · [crowd grouping](docs/crowd-grouping-fix.md) · [four-video combined test](docs/comprehensive-video-round-20261103.md) · [ground mode](docs/pi-ground-local.md)
- History: [2026-10-08 original plan, budget and hardware list](docs/plan-20261008.md)

## License

MIT, see `LICENSE`.
