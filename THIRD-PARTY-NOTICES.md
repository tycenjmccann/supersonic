# Third-party notices

SuperSonic uses no third-party packages. Some of its source files are adapted from one other project. That project's licence asks that its notice travel with the code, so it is given here in full.

## Freefall

<https://github.com/walidboulanouar/freefall>, MIT License.

Adapted from it, in part:

| File in SuperSonic | From, under Freefall's `app/Sources/` | What |
|---|---|---|
| `Sources/SuperSonicTypes/JSONValue.swift` | `FreefallCore/JSONValue.swift` | The JSON value type |
| `Sources/MacControl/KeyCodes.swift`, `KeyCombo.swift` | `FreefallCore/Keys.swift` | The tables of key codes, and some of the other names for keys |
| `Sources/MacControl/KeyboardLayout.swift` | `FreefallClient/KeyboardLayout.swift` | Reading the keyboard layout in use |
| `Sources/MacControl/AXElement.swift` | `FreefallClient/AX.swift` | The wrapper over the Accessibility calls |
| `Sources/MacControl/SystemEventSink.swift` | `FreefallClient/EventPoster.swift` | Posting mouse and keyboard events |
| `Sources/MacControl/InputWatcher.swift` | `FreefallClient/InputTap.swift` | The listen-only event tap |
| `Sources/MacControl/ScreenCapture.swift`, `FrontApp.swift` | `FreefallClient/Displays.swift`, `Capture.swift` | The display list, the capture filter, the JPEG writing, the window list |
| `Sources/SonicAudio/PCM.swift` | `FreefallClient/Audio.swift` | The audio converter and the chunker |
| `Sources/SuperSonic/UI/Theme.swift` | `FreefallClient/UI/Theme.swift` | The light and dark colour helper, a colour from a hex number |
| `Sources/SuperSonic/UI/Highlight.swift`, `HUDPanel.swift`, `TypePanel.swift` | `FreefallClient/UI/Overlay.swift` | The set-up of a panel that floats over other apps |
| `Sources/SuperSonic/App/AppMain.swift` | `FixtureApp/main.swift` | The Edit menu |

One live check, `Tests/MacControlTests/Live/LiveFixtureAppTests.swift`, runs against Freefall's FixtureApp when it is given the path of a built copy. FixtureApp itself is not part of this repository.

```
MIT License

Copyright (c) 2026 Freefall contributors

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
```
