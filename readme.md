# Mac-DC

**Mac-DC** (Mac Desktop Companion) is a native macOS desktop companion (Swift, AppKit, Metal) that lives on your screen. It renders **Spine** and **Live2D** characters, talks through a speech bubble driven by any OpenAI-compatible LLM (DeepSeek, OpenAI, Ollama…), and can move around, sit on top of your windows, sleep at night, react to the app you're using, play music and run approved shell commands.

> **Characters are not included.** The repository contains only code. On first launch you can download Live2D (it comes with free sample characters) or import your own Spine/Live2D model. See [Characters](#characters).

---

## Quick start

Requirements: macOS 13+, Apple Silicon or Intel, Xcode or the Command Line Tools (Swift 5.9+).

```bash
git clone https://github.com/intfloatjohn/Mac-DC.git
cd Mac-DC/DesktopCompanion
swift build -c release
.build/release/DesktopCompanion
```

On first launch, with no character installed, the app offers to:
- **Download Live2D…**: fetches Live2D's Cubism SDK for Native from live2d.com after you accept Live2D's licenses, installs the free sample characters, then rebuilds and restarts itself with Live2D enabled (1–3 minutes). The same thing from the terminal: `scripts/setup-live2d.sh` (it downloads, installs and rebuilds).
- **Import Model…**: pick a Spine 4.2 skeleton or a Live2D `.model3.json`.

The app lives in the menu bar (✦): send away / call, chat, chat history, settings, import, sleep/rest, quit.

### Build a Mac app (Mac-DC.app)

```bash
cd DesktopCompanion
scripts/build-app.sh --install-config     # → build/Mac-DC.app
open build/Mac-DC.app                     # or drag it to /Applications
```

The script builds the release binary, draws the app icon, bundles whatever is in `Assets/` (characters, music) and ad-hoc signs the app. It is a menu-bar app (no Dock icon). When run as an app, Mac-DC keeps its data in `~/Library/Application Support/Mac-DC/`: `config.json` (your API key; `--install-config` copies `./config.json` there, the key is never put inside the app) and `Assets/` (the bundled characters are copied there on first launch; imports and Live2D downloads go there too). Settings from earlier `swift run` sessions carry over on first launch. Build the app after installing the Live2D SDK if you want Live2D in it.

### Connect an AI model

Open **Settings → AI Model**: pick a provider (DeepSeek, OpenAI, OpenRouter, Ollama or custom), check the base URL, choose a model (**Fetch models** lists what the endpoint offers), enter your API key, then **Save** and **Test connection**. The base URL can be the full `…/chat/completions` URL, a `…/v1` base, or just the server (`https://api.example.com`, which becomes `…/v1/chat/completions`). Changes apply from the next message, no restart needed. `DesktopCompanion --check-ai` does the same check from the terminal.

Settings are stored in a private `config.json` (mode 600): `~/Library/Application Support/Mac-DC/config.json` for the app, otherwise next to the sources. You can also write it by hand from `config.example.json`:

```json
{ "baseURL": "https://api.deepseek.com/chat/completions", "model": "deepseek-chat", "apiKey": "YOUR_API_KEY" }
```

Any OpenAI-compatible Chat Completions endpoint with tool calling works: e.g. Ollama at `http://localhost:11434/v1/chat/completions` (no key). Environment variables `COMPANION_BASE_URL`, `COMPANION_MODEL` and `COMPANION_API_KEY` override the file. `config.json` is git-ignored; never commit your key.

---

## Characters

Pick the character in **Settings → Appearance → Character**. Switching is live.

| Kind | How to add | Notes |
|------|-----------|-------|
| **Live2D** (`.model3.json`) | Download Live2D (installs 7 sample models), or **Import Model…** | Needs the Cubism SDK (see below). Idle/tap motions, expressions (names in English, Chinese or Japanese, e.g. `smile`, `脸红`, `生气`, `泪`), pose toggles (`姿势…`) as gestures, physics, eye blink, lip sync, eyes and head follow the mouse. Body parts for touches are found by moving the model's head and face parameters (no hit areas or readable part names needed); models without motions react with procedural nods, tilts, shakes and hops. **Generate Motions** (Settings → Appearance) writes a set of motions for the current Live2D model (see [Making Live2D motions](#making-live2d-motions)). |
| **Spine 4.2** (`.skel` / `.json` + `.atlas` + images) | **Import Model…** or `DesktopCompanion --import model.skel` | Animations are chosen by the words in their names: `idle` (front-facing preferred; no idle → setup pose; `fly`/`float` loops count as idle), `walk`/`trot`/`run` (uses `…-left`/`…-right` variants when present, otherwise mirrors), `talk`, mood words (`happy`, `laugh`, `wave`, `sad`, `cry`, `angry`, `surprise`, `jump`, `blush`, `think`…), `sleep`, `sit`, `blink`; death/hit animations are never used; the rest become idle fidgets. Skins: a `full…` preset if present, otherwise one skin per category for customization rigs (`eyes/…`, `hair/…`, `clothes/…`). Regular and premultiplied atlases both work. Tested with the official Spine examples (spineboy, celestial-circus, chibi-stickers, goblins, mix-and-match, hero, raptor, alien, owl, dragon, sack, stretchyman). |
| **Lilith** (Spine) | Place `Lilith.skel`, `Lilith.atlas`, `Lilith*.png` in `Assets/Spine/` | The original character this app was built around. Her art comes from a commercial game and is **not** included. She has the full behaviour set: sleeping in bed, resting on a sofa, sitting on windows, 146 animations. |

Imported models are copied into `Assets/Spine/<Name>/` or `Assets/Live2D/<Name>/`.

### Persona (who the AI plays)
Each character can have a Markdown **character card** that goes into every AI request, so the model knows who it is roleplaying: personality, way of speaking, background, relationship with you, things to avoid. Edit it in **Settings → Persona** (Save / Revert / Open in Editor). It is stored with the model as `persona.md` in its folder (`persona.txt`, `character.md` or `README.md` there are read too), or `Assets/Spine/Lilith.persona.md` for Lilith. The first `# Heading` becomes the character's name. Importing a model creates a fill-in template. To remove one, pick it in Settings → Appearance and press **Remove…** (its folder goes to the Trash). The app bundle's own models are copied to Application Support only once, so removed ones stay removed.

### Making Live2D motions

Many Live2D models (Nahida, for example) ship with only expressions and no motions. Pick the character and press **Settings → Appearance → Generate Motions** (or run `DesktopCompanion --make-motions "live2d:/path/Model.model3.json"`). Mac-DC writes 15 `.motion3.json` files into the model's `motions_macdc/` folder and registers them in the `model3.json` (the original is kept as `model3.json.bak`; the model's own motions stay):

- **Idle** loops: a gentle sway, looking around, humming along.
- **Touch reactions**, one per body part: `TapHead` (happy nod), `TapFace` (shy, blushing), `TapChest` (startled), `TapHand` (waves a gesture), `TapSkirt` (angry head shake), `TapLeg` (hop).
- **Fidget**: thinking, yawning, giggling, stretching, glowing, striking a pose.

The motions use the standard Cubism parameters (head angle, eyes, brows, mouth) plus the model's own expressions where they exist: blush, stars, tears, anger, glow and `姿势…`/pose layers become part of the motions, so a model with a hands-clasped pose expression clasps her hands when she is shy. Parameters driven by physics are left to physics. Running it again replaces the generated set.

### Live2D setup

Live2D's Cubism Core is proprietary, so it is downloaded by you rather than shipped here. Either:
- in the app: **Download Live2D…** (menu bar, Settings → Appearance, or the first-run dialog), or
- in the terminal: `scripts/setup-live2d.sh` (asks you to accept the licenses; `--yes` skips the prompt, `--no-build` skips the rebuild).

Both download `CubismSdkForNative-5-r.4.1.zip` from live2d.com, verify its SHA-256, install the Core and Framework into `ThirdParty/` and the sample models into `Assets/Live2D/`. `Package.swift` detects the SDK and compiles Live2D support in automatically; without it the app builds Spine-only. (SwiftPM caches the evaluated manifest, so both installers clear `~/Library/Caches/org.swift.swiftpm/manifests` once; if you install the SDK by hand, do the same before building.)

---

## Features

- **Rendering**: own Metal renderers on the official runtimes: [spine-c 4.2](https://github.com/EsotericSoftware/spine-runtimes) (meshes, clipping, blend modes, physics) and the Cubism Core + Framework (render order, clipping and inverted masks, multiply/screen colours, blend modes). Transparent click-through window with wide margins around the character (so swinging hair and clothes are never clipped): only the character itself takes clicks.
- **AI agent** with tools: `say` (paced dialogue with moods), `ask_user` (input box and choice buttons in the bubble), `pause`, `hide_bubble`, `get_time`, `set_reminder`, `get_active_window`, `set_state` (awake / resting / sleeping, optionally for some minutes: "sit on the sofa", "go to bed"), `leave` (walks off the screen, optionally coming back after some minutes), `move_to` (moves there), `play_animation` / `list_animations`, music, and `run_command` (only after you approve the exact command). It always knows the date and time, its own state and schedule.
- **Touch**: tap different body parts (head, face, chest, hands, skirt, legs) for different reactions; hold on the head for a head pat, swipe back and forth on it for a head rub; drag her to carry her around: she dangles while carried and falls when you let go (keeping your throw), landing with a stumble; catch her mid-air by clicking. Repeated pokes escalate from shy to annoyed, and the third quick click brings up a line of small talk (written by your AI model) or opens the chat bubble. While she sleeps, a click makes her mumble, three quick clicks wake her, and she dozes off again a few minutes after you stop.
- **Air physics**: hair and clothes trail, stream and settle as she is carried, thrown or falls (the window's motion drives the Spine physics constraints / Live2D physics). **Air thickness** (Settings → Behavior) sets how fast she falls and how quickly hair and dress settle; **Hair & dress reaction** sets how strongly they respond to being moved.
- **Chat in the bubble**: the input box sits inside her speech bubble and her replies appear there, like a daily chat; it stays open until you press ✕ or Esc or go quiet for two minutes (menu bar → Chat, ⌘T). The full log is in Chat History.
- **Chat History and memory**: each character has her own saved conversation (`~/Library/Application Support/Mac-DC/History/`), shown in Chat History with times and day headers. **Auto-compact** (Settings → Agent, default after 40 messages): when the conversation gets long, the older part is summarised by your AI model into her memory, which stays in her system prompt; the recent messages are kept word for word. Chat History shows what she remembers at the top and has **Compact Now** and **Clear…** (clear just the log, or forget everything including her memory).
- **Send away / call** (⌃⌥C anywhere, or menu bar → Send Away / Call): she says goodbye and walks off the nearer side of the screen (Lilith in her side-view walk; characters without a walk, or asleep, resting or on a window, fade out). While she is away nothing runs: no rendering, wandering, check-ins or window reactions. Called back, she walks in from the side she left by to where she was and says hello. Your chat messages and reminders also bring her back; her own check-ins and greetings don't (they only go into Chat History).
- **Proactive loop**: checks in on an interval you choose and stays silent when there's nothing natural to say.
- **Life**: idle fidgets, wandering, click reactions; Lilith moves by fading out and reappearing (her walk animations are kept for leaving and coming back), imported Spine models use their `walk` animation, Live2D models waddle; sleep and rest hours; daylight tint (warm at dawn/dusk, blue at night).
- **Sitting on windows** (Lilith): appears on the front window's top edge, rides along when you move it, hops to the next window, falls off if it closes. Live2D and imported Spine characters stay on the desktop.
- **Awareness** (off by default): sees the frontmost app (optionally the window title) and can comment when you switch apps; ignore list. When on, that information is sent to your AI model.

## Settings (menu bar ✦ → Settings…, ⌘,)

| Tab | Contents |
|-----|----------|
| Appearance | Character, Import Model, Download Live2D, Generate Motions (Live2D), size 40–160 %, bubble linger, keep above windows |
| Posture | Lilith's seat height on windows, with a live preview and window-edge guide |
| AI Model | Provider presets, base URL, model (with Fetch models), API key, Save, Test connection |
| Agent | Check-in interval (off / 5–120 min), max tool steps per turn, auto-compact after (off / 10–120 messages), greet on launch, check in now |
| Behavior | Idle fidgets, click reactions, sit on windows, air thickness, hair & dress reaction, wandering |
| Schedule | Sleep hours, rest hours, daylight tint (sunrise/sunset, strength), wake/rest/sleep now |
| Awareness | Active app / window title, reactions with cooldown, ignore list |

---

## Project layout

```text
DesktopCompanion/
├── Package.swift                 # detects the Live2D SDK in ThirdParty/ and adds Live2D targets if present
├── config.example.json           # copy to config.json (git-ignored)
├── scripts/setup-live2d.sh       # downloads + installs the Cubism SDK and sample models
├── scripts/build-app.sh          # builds build/Mac-DC.app (icon drawn by scripts/make-icon.swift)
├── Assets/{Spine,Live2D,Music}/  # user-provided characters and music (git-ignored except READMEs)
├── ThirdParty/                   # Cubism SDK goes here after setup (git-ignored)
└── Sources/
    ├── CSpine/                   # spine-c 4.2 runtime (Spine Runtimes License)
    ├── CLive2D/                  # C wrapper around the Cubism Framework (built only with the SDK)
    └── DesktopCompanion/
        ├── AppDelegate.swift, Routines.swift, Perch.swift, Settings*.swift, AgentController.swift, …
        ├── Character.swift        # renderer/rig protocols, camera, character catalog + import
        ├── SpineRenderer.swift, CompanionDirector.swift (Lilith), GenericSpineDirector.swift (imported Spine)
        ├── Live2DRenderer.swift, Live2DDirector.swift, Live2DInstaller.swift, MotionMaker.swift
        └── CompanionWindow.swift, CharacterView.swift, BubbleView.swift, ChatPanel.swift
```

### Developer hooks

```bash
.build/release/DesktopCompanion --dump                         # Lilith: list skins & animations
.build/release/DesktopCompanion --import path/to/model.skel    # import a model from the terminal
.build/release/DesktopCompanion --check-ai                     # show the AI config, list models, send a test request
.build/release/DesktopCompanion --touch-map spine:lilith       # which body part each spot of a character maps to
.build/release/DesktopCompanion --snapshot-character out.png "live2d:/path/Model.model3.json" 1.5 "expression/Smile"
.build/release/DesktopCompanion --make-motions "live2d:/path/Model.model3.json"   # write idle/touch/fidget motions
.build/release/DesktopCompanion --param-sheet "live2d:/path/Model.model3.json" outdir  # min|default|max image per parameter
.build/release/DesktopCompanion --test-window                  # a window that slides and closes (perch testing)
COMPANION_DEMO=1 .build/release/DesktopCompanion               # scripted smoke test (Lilith)
COMPANION_TOUCH_LOG=1 / COMPANION_GESTURE_SCRIPT="3:tap:face,6:pet:head,9:rub:head,12:drag:chest,16:throw:chest,20:openchat,22:chat:Hello" / COMPANION_PERCH_LOG=1 / COMPANION_SETTINGS=<tab> / COMPANION_LIFE=sleeping|resting|awake / COMPANION_SCALE_AT="13:0.7,20:1.2"
```

---

## Licensing and third-party software

- This project's own source code is released under the **MIT License** (see [`LICENSE`](LICENSE)). The components below are not covered by it; see [`THIRD_PARTY_NOTICES.md`](THIRD_PARTY_NOTICES.md).
- **spine-c runtime** (`Sources/CSpine`): Spine Runtimes License (see `Sources/CSpine/LICENSE`). Using it requires a Spine Editor license for your own products.
- **Live2D Cubism SDK** (downloaded, not included): Cubism Core under the Live2D Proprietary Software License; Cubism Framework under the Live2D Open Software License; sample models under the Free Material License. Free for individuals and small businesses; read the terms before distributing anything that contains them.
- **Lilith** character art and the game's music are third-party copyrighted material and are not part of this repository.
