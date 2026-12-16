# SuperSonic

You talk. Your Mac moves.

SuperSonic is a voice agent for the Mac built on Amazon Nova Sonic 2.5. It hears you, answers out loud, and operates the app in front of you: opens things, clicks, types, scrolls, reads the screen back. One native app, no helper process, no third-party packages.

## Start it

You need a Mac with Xcode and an AWS account that can use Amazon Nova Sonic on Amazon Bedrock. The package asks for macOS 14 and Swift 6.0 at least; it was built and tested with Swift 6.2 on macOS 26.

```bash
scripts/bundle.sh            # builds build/SuperSonic.app
open build/SuperSonic.app
```

The first time, setup walks through four things: Microphone, Accessibility, Screen Recording (macOS asks to quit and reopen the app; setup carries on where it was), and your AWS sign-in (profile and Region). Then say hello.

| Key | What it does |
|---|---|
| ⌃⌥S | Start or stop a session |
| ⌃⌥M | Mute the microphone |
| Esc, twice | Stop whatever it is doing |

The menu-bar icon has the same controls, a box to type a request instead of saying it, Settings, and Quit.

## What to say

Short, direct requests work best:

- "What is on my screen?"
- "Open Calculator and work out twelve plus thirty."
- "Open Dictionary and type supersonic."
- "Open Safari and go to example dot com. Click the more information link."
- "Scroll down." "Go back." "Close this window."
- "What colour is the equals button?" (this one takes a picture, so it is a second slower)
- "Click send." It asks first. "Yes." Then it does.
- "Open Terminal, make a folder on the Desktop called demo, go into it and start Claude Code." Then: "Ask it to build a hello world web page." "How is it going?"

- "Start recording the screen." ... "Stop recording. Cut the best twenty seconds." It says it will take a moment, then tells you when the clip is ready; the clip is in `~/Movies/SuperSonic` and on the clipboard, so Cmd+V attaches it to a post.
- "In the video called demo, find where the chart appears." It answers with the times.
- "Find the spot in my launch video where the logo comes in, then open the video and play it from there." It opens in QuickTime Player at that second and plays. The first time, macOS asks whether SuperSonic may control QuickTime Player (`SuperSonic --allow-quicktime` asks ahead of time).
- A video's name is taken as it is heard: "nick roman seawalk" finds `nick_robin_c_walks.mp4`. When two names are about as near, it asks which.
- "Open tldraw dot com and draw a cat." It thinks for about five seconds, then draws with the mouse for about ten.

In Terminal it reads what is on screen now, not the old lines above. When a program there asks a question (Claude Code asking which plan to use, an installer asking yes or no), it reads you the question and waits: it never answers for you. Say your choice and it picks that line in the list. It never types `rm`, `sudo`, or a download piped into a shell.

With several windows open, say which one you mean ("in the terminal, …", "on the web page in Safari, …"): it brings that app to the front and checks it is there before it types or presses anything. With nothing named, it works in the window in front.

**Notes.** Settings has a Notes box for what it should know about your Mac, in your own words: "My browser is Chrome." "Start Claude Code with the command my-claude." It is told them at the next Start.

Talk over it to interrupt. It stops speaking in about a third of a second.

## How it works

```
 microphone ──► echo cancel ──► Nova Sonic 2.5 on Amazon Bedrock (one live stream)
 speaker    ◄──────────────────┘        │ tool calls
                                         ▼
                              tools, run on the Mac in milliseconds
                 see · click · type · press · scroll · open · look
                    │                                        │
        Accessibility tree, mouse, keyboard        a vision model on Bedrock,
        (reads and presses things by name)         only when a picture is needed
```

Nova Sonic cannot take pictures. So the Mac's own Accessibility tree is the main sense: every button, field and link by name, read in tens of milliseconds and pressed directly. A screenshot goes to a vision model (Claude Haiku 5.5 by default, chosen by measurement) only for what text cannot answer.

Safety is rules on the Mac, with no model call in the way: sending, deleting, paying and the like need a spoken yes; Esc twice stops everything; when your hands are on the mouse or keyboard it waits.

## Measured on one Mac

These are measurements from one Mac, against Amazon Bedrock in us-east-1, in December 2026. Yours will differ with the Mac, the network and the Region.

| Step | Time |
|---|---|
| Connect to Nova Sonic | about 0.4 s |
| You stop talking to a tool call | 0.7 to 1.0 s |
| Read the window in front | 6 to 41 ms |
| Press a button | 3 to 32 ms through Accessibility, about 40 ms as a real click |
| Type 133 characters | about 40 ms |
| A tool result to the first spoken word | about 0.55 s |
| A look at a picture of the screen | about 1 s |
| You interrupt to silence | 0.3 s |
| Echo of its own voice in the microphone | about 34 dB lower with echo cancellation |

## Build and test

```bash
swift build                          # everything
swift test                           # 530 tests: 515 run offline, 15 drive the real Mac and are skipped
.build/debug/SuperSonic --selftest   # the app's own checks; it prints how many passed

SUPERSONIC_SIGN_ID="Apple Development: Your Name (TEAMID)" scripts/bundle.sh
```

Sign it with a real identity. macOS ties the microphone, Accessibility and Screen Recording permissions to the signature, and an ad-hoc build loses them on every rebuild.

The 15 skipped tests open apps, move the pointer and type. They work only in windows they open themselves and close those afterwards:

```bash
SUPERSONIC_LIVE_MAC=1 swift test --filter MacControlTests.LiveChecks
```

Other tools in the package:

- `supersonic-cli --text "open Calculator"` or `--wav request.wav`: a whole session without the app, with a timeline and a table of timings. `--dry` reads the Mac and does nothing to it.
- `sonic-probe --wav request.wav`: the voice stream alone.
- `SuperSonic --shot all --out pictures/`: every state of the interface drawn off screen.
- `scripts/quiet-run.sh .build/debug/SuperSonic --smoke --real --type "What is on my screen?"`: a real session with the Mac's sound muted and put back afterwards.

The prompt and the tool descriptions were tuned against the live model: 39 requests in 32 short conversations, three times each, counting how often Nova Sonic made the right tool calls (117 of 117 at the last run). `supersonic-cli --print-spec` prints the prompt and tools as they ship, and `--system <file>` tries another wording.

## What needs AWS

A sign-in (profile, access keys or IAM Identity Center) with `bedrock:InvokeModel` on `amazon.nova-2-5-sonic` and on the vision model, and `bedrock:ListInferenceProfiles`. The video tools also call TwelveLabs Pegasus 1.5 (each question is sent twice and the first answer is used, because a single call sometimes loses the sound), and drawing calls Claude Opus 5.5; without access to those, only those tools fail, and they say so. IAM Identity Center and assumed roles are read through the AWS CLI, so it has to be installed for those. Nova Sonic runs in us-east-1, us-west-2, eu-north-1 and ap-northeast-1. A Bedrock API key alone does not work: the voice stream only takes signed requests.

Your voice goes to Amazon Bedrock in your own AWS account. So does the text of the window in front when the model reads it (the names of buttons and fields and what they hold; never the content of a password field), and a screenshot only when it has to look. Nothing goes anywhere else. SuperSonic keeps no sound and no pictures. The session log in Settings is off unless you turn it on; it keeps the words of the newest 30 sessions in `~/Library/Logs/SuperSonic`, readable only by you. Its settings hold the name of your AWS profile, never a key.

## What it cannot do

- It is a voice model, not a deep planner. Long jobs across several apps need a stronger model behind it; that is not built.
- It only knows what it has asked about. It does not watch the screen.
- Recording the screen needs macOS 15 or later. A video over about 19 MB is shrunk before the video model sees it, and one longer than about 50 minutes is refused.
- Drawing is a simple line drawing in the middle of the window in front. It chooses the pen itself in tldraw and Excalidraw; in other apps choose the pen first.
- Apps that hide their contents from Accessibility (some Electron apps) are worked by picture, which is slower.
- A voice stream lasts 8 minutes at most. SuperSonic renews it by itself and keeps the conversation.

## Layout

| Module | Job |
|---|---|
| `SuperSonicTypes` | The contracts between the parts |
| `SonicKit` | AWS sign-in and signing, the Nova Sonic stream, the vision, video and drawing models |
| `MacControl` | Accessibility tree, mouse, keyboard, screenshots, opening apps, recording the screen |
| `SonicAudio` | Microphone and speaker on one engine with echo cancellation |
| `SonicVideo` | Cutting a video file and making a small copy for the video model |
| `SuperSonicCore` | Tools, prompt, safety rules, the session that ties it together |
| `SuperSonic` | The menu-bar app: setup, the on-screen display, settings |

`docs/PLAN.md` has the reasoning behind the design. `CONTRIBUTING.md` has the rules for changes.

## Acknowledgements

- [Freefall](https://github.com/walidboulanouar/freefall), an open-source voice agent for the Mac, for the idea of a voice agent that presses things through Accessibility first and clicks with the real mouse only when it must, for Esc twice as the stop, for pausing while your hands are on the mouse or keyboard, and for asking before it sends, deletes or pays. SuperSonic began as work on a Nova Sonic voice mode for Freefall, and a few of its low-level Swift files are adapted from Freefall's Mac client. `THIRD-PARTY-NOTICES.md` lists them with Freefall's licence.
- AWS's Nova Sonic samples and the Amazon Nova user guide, for how a voice model wants to be spoken to: plain sentences, no narrating, and notes from the app held until it has stopped talking.

## Licence

MIT. See `LICENSE`.
