# SuperSonic

A voice agent for the Mac built on Amazon Nova Sonic. You talk, it answers out loud and operates your Mac. One native app.

## Why build it

Amazon Nova Sonic hears, talks and calls tools in under a second. A voice agent feels live only if everything between a spoken request and the action on screen is as quick as that. SuperSonic is built around one rule: nothing slow sits on that path.

- One process. The app holds the voice stream, the audio, the tools and the display; there is no second program to start, talk to or keep alive.
- No model call to act. Whether an action is risky is decided by rules on the Mac, in microseconds.
- Words before pictures. The Mac already knows what is on screen and what each thing is called. That list is the main sense; a picture is taken only for what the list cannot answer.

## Where the time goes

| Step | What SuperSonic does |
|---|---|
| Hearing you, talking back | That is Nova Sonic: 0.7 to 1.0 s from the end of a request to a tool call, about 0.55 s from a tool's result to the first spoken word |
| Each click or keystroke | 0.1 to 0.3 s, most of it a short wait for the app to show what changed: rules on the Mac, no model call |
| Finding what to click | The Mac's own list of what is on screen, pressed by name; a picture only when that fails |
| "What is on my screen?" | At once from the screen's text; a picture only for what text cannot answer |
| Process hops | App, model |

The README has the times measured on one Mac.

## How it works

```
 microphone ──► echo cancel ──► Nova Sonic 2.5 (Amazon Bedrock, one live stream)
 speaker    ◄──────────────────┘        │ tool calls
                                         ▼
                              tools, run on the Mac in milliseconds
                 see · click · type · press · scroll · open · look
                    │                                        │
        Accessibility tree, mouse, keyboard        a vision model on Bedrock,
        (reads and presses things by name)         only when a picture is needed
```

- **Voice.** Amazon Nova Sonic 2.5 over Bedrock's two-way stream, signed in the app with no SDK. It hears continuously, answers in speech, and can be interrupted by talking over it.
- **Hands.** The Mac's Accessibility tree gives every button, field and link by name. SuperSonic presses them directly; where an app does not expose something, it clicks with the real mouse.
- **Eyes.** Nova Sonic cannot take pictures. For questions the screen's text cannot answer, a `look` tool sends one screenshot to a vision model on Bedrock and returns a short answer.
- **Safety.** Rules on the Mac, no model in the path: sending, deleting, paying and similar need a spoken yes; Esc twice stops everything; touching the mouse or keyboard pauses it.

## Tools the voice model gets

Few tools, because a voice model chooses better among few. The times are what the design aims for; the README has what was measured.

| Tool | What it does | Time |
|---|---|---|
| `see` | What app and window are in front and what is in it, from the Accessibility tree | under 0.1 s |
| `click` | Press something described in words ("the Send button"), or several things in a row in one call | 0.1 to 0.3 s |
| `type` | Type text where the cursor is, or into a named field | under 0.1 s |
| `press` | A key or shortcut | under 0.1 s |
| `scroll` | Scroll the window | under 0.1 s |
| `open` | Open an app or a web address | 0.3 to 1 s |
| `look` | Ask a question about a screenshot | 1 to 2 s |

`type` adds to what a field holds; with `replace` it rewrites a draft, and only text SuperSonic typed itself is ever replaced. A step the model sends a second time while its results are still coming back is not done twice.

`see`, `click`, `type`, `press` and `scroll` take an optional `app`: the app the step is for, when you name one ("in the terminal"). The tool then looks at what is in front, brings that app forward if it is another one, checks that it came, and only then acts. Every result names the app it happened in. The voice model sends steps ahead of their results, so without this a step lands in whatever window is in front.

## Where the ideas came from

SuperSonic began as work on a Nova Sonic voice mode for [Freefall](https://github.com/walidboulanouar/freefall), an open-source voice agent for the Mac that works with many models and in several modes. SuperSonic does one thing, one model on one stream in one app, so it is a much smaller program with a different shape. What it owes:

- From Freefall: pressing through Accessibility first with a real click as the fallback, Esc twice as the stop, pausing while your hands are on the mouse or keyboard, and asking before sending, deleting or paying. A few low-level Swift files are adapted from Freefall's Mac client; `THIRD-PARTY-NOTICES.md` lists them.
- From that earlier work on Nova Sonic: how to keep one conversation alive on the stream (signing, silence for a quiet microphone, a fresh stream before the 8 minute limit, recovery after a network drop), how a voice model that cannot see is given tools, echo cancellation so it can be talked over, and onboarding that asks macOS for each permission and survives the relaunch macOS forces.
- From AWS's Nova Sonic samples and the Amazon Nova user guide: plain sentences only, no narrating, and notes from the app held until the model has stopped talking.

What SuperSonic leaves out on purpose: a second process, a planner that works through long jobs, a model that judges each action, modes that act in the background or only pretend to act, and other model vendors. Each of those has its uses; none of them fits the rule above.

## What it cannot do

- It is a voice model, not a deep planner. Short, direct requests work best: open, find, click, type, read. Long multi-step jobs across apps need a stronger model behind it; that is a later addition.
- It only knows what it has asked about. It does not watch the screen.
- A voice stream lasts 8 minutes at most; SuperSonic renews it by itself.
- Nova Sonic runs in us-east-1, us-west-2, eu-north-1 and ap-northeast-1, and needs an AWS sign-in.

## Parts

| Module | Job |
|---|---|
| `SuperSonicTypes` | The contracts between the parts |
| `SonicKit` | AWS credentials, signing, the Nova Sonic stream, the vision call |
| `MacControl` | Accessibility tree, mouse, keyboard, screenshots, opening apps |
| `SonicAudio` | Microphone and speaker with echo cancellation |
| `SuperSonicCore` | Tools, prompt, safety rules, the session that ties it together |
| `SuperSonic` | The menu-bar app: onboarding, the on-screen display, settings |
| `supersonic-cli` | Runs a session from a WAV file or typed text, for tests and timing |
| `sonic-probe` | A live check of the voice stream alone, and of the vision call |
