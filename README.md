<p align="center">
  <img src="typeshit/Resources/Assets.xcassets/AppIcon.appiconset/icon_128x128@2x.png" width="104" height="104" alt="typeshit icon: a kid in round glasses going shh">
</p>

<h1 align="center">typeshit</h1>

<p align="center"><strong>Speak. Polish. Paste.</strong></p>

<p align="center">
  Local dictation for your Mac.<br>
  Qwen3-ASR hears you, Qwen4-35B-A3B on a local engine cleans it up, and the text lands at your cursor.
</p>

<p align="center">
  <strong>v1.0.0</strong> · macOS 14+ · Apple Silicon
</p>

<p align="center">
  <img src="assets/models.png" width="900" alt="typeshit Models settings with Qwen3-ASR ready and Qwen4-35B-A3B running on the local engine">
</p>

## What it does

- **Dictate anywhere.** Hold **Right ⌥**, speak, and release to insert text at your cursor. Or switch to pressing once to start and again to stop. You can change the shortcut, or add a mouse shortcut on the middle or a side button.
- **Clean up natural speech.** Remove filler and false starts, add punctuation, and keep your meaning, tone, uncertainty and emphasis.
- **Polish with Qwen4-35B-A3B on a local engine,** [Splash](https://github.com/incoai/splash) or [Strata](https://github.com/Niko1221/Strata). typeshit sends each transcript to the engine on this Mac, with thinking turned off.
- **Start the engine only when needed.** If no engine is running when you start dictating, typeshit starts one through enginebay.
- **Learn your vocabulary.** Add names, products and phrases to help both models recognize their spelling.
- **Keep it simple.** A menu bar app with a small recording indicator and the latest 10 transcripts in History.

The default polishing rules expect Chinese and English, often mixed in one sentence. Chinese comes out in Taiwan Traditional Chinese, English stays in English, and neither is translated into the other. Cantonese wording, Japanese or Korean in a transcript is treated as a recognition error and rewritten as the Chinese or English most likely said. Dictated questions and commands remain text to edit. You can customize the system prompt in **Models → System prompt → Edit…**.

## Requirements

- An Apple Silicon Mac with **macOS Sonoma 14 or later**.
- **Splash or Strata** serving Qwen4-35B-A3B through an OpenAI-compatible API at `http://127.0.0.1:41817/v1`.
- **enginebay** (formerly Strata Menu) in `~/Applications` or `/Applications`, so typeshit can start the engine selected there. It runs Splash or Strata on the same port and model id. Without it, typeshit polishes only while you keep an engine running yourself.
- An internet connection for the first launch, which downloads the speech runtime and model.

## Install

1. Build the app:

   ```sh
   scripts/build-dmg.sh
   ```

   It signs with your Developer ID certificate when one is in the keychain, and writes `dist/typeshit-1.0.0.dmg`.
2. Open the DMG and drag **typeshit** into **Applications**.
3. Open **typeshit**. Its Settings window opens, and it prepares its speech runtime and downloads the selected speech model.
4. In **General → Accessibility → Open Settings**, allow typeshit to listen for **Right ⌥** and insert text into other apps. Allow microphone access when you first start dictation.

If setup needs attention, expand **General → Environment check**.

## Use

1. Place your cursor in a text field.
2. Hold **Right ⌥** (the Option key on the right) and speak.
3. Release **Right ⌥** when you finish.

typeshit transcribes, polishes and inserts your text.

To open Settings again, open **typeshit** from Applications or choose **Settings…** from its menu bar icon.

Pressing **Right ⌥** with another key, such as ⌥ E to type an accent, does not start dictation, so the key keeps working as Option. **Left ⌥** never starts dictation.

To change the shortcut, click it in **General → Keyboard shortcut** and press the new combination. It needs ⌘, ⌥ or ⌃, unless it is an F-key or a right-hand modifier (⌥, ⌘, ⌃ or ⇧) pressed on its own. By default, **Recording mode** is **Hold to talk**: it records only while the shortcut is held, and a tap shorter than 0.3 seconds is ignored. Set it to **Press to toggle** to press once to start and again to stop.

To dictate with the mouse as well, choose a button in **General → Mouse shortcut**: the middle button, or the side button for Back or Forward. Hold it to record and release it to transcribe, the same as the keyboard shortcut, which keeps working. **Recording mode** applies to both. While a button is chosen, it starts only dictation: other apps no longer see it, so the Back button stops going back a page in your browser. Set **Mouse shortcut** to **Off** to give it back.

While you speak, typeshit pauses whatever is playing, such as music in Spotify or Music or a video in your browser, and resumes it when you stop recording. Media you had already paused stays paused. To leave it playing, turn off **General → Pause media while recording**.

If automatic insertion is unavailable, the result stays on your clipboard. Press **⌘V** to paste it. If the engine is not running yet or polishing fails, the original transcript is inserted.

| Settings | What you can do |
| --- | --- |
| **General** | Check setup, enable Accessibility, change the keyboard shortcut, mouse shortcut or recording mode, and choose whether to pause media while recording. |
| **Models** | Choose the speech model, select a language, see the engine's state, or edit the polishing prompt. |
| **Vocabulary** | Save names, technical terms and phrases. |
| **History** | Review and copy your latest 10 transcripts. |

## Local engine

- **When you start dictating,** typeshit checks the engine. If it runs, typeshit sends the polishing prompt ahead while you speak, so the engine has its weights in memory by the time the transcript arrives. If it does not, typeshit runs `enginebay --start`.
- **While the engine starts,** which can take a minute or two, dictations insert the raw transcript. **Models** shows the progress and any error.
- **The engine keeps running** after typeshit quits. Stop it from enginebay when you need the memory back.
- **Start Engine** in **Models** starts it without dictating.

## Models

Speech recognition uses [moona3k/mlx-qwen3-asr-1.7b-4bit](https://huggingface.co/moona3k/mlx-qwen3-asr-1.7b-4bit) by default, or the smaller [moona3k/mlx-qwen3-asr-0.6b-4bit](https://huggingface.co/moona3k/mlx-qwen3-asr-0.6b-4bit), which typeshit downloads into its own folder. Polishing uses the model the local engine serves, Qwen4-35B-A3B.

**Language** is Chinese by default. English words and whole English sentences still come out in English, and unclear audio is less likely to be misheard as English. Choose **Automatic** to let the model decide for each recording.

## Privacy

- Audio and text are processed on this Mac, including polishing.
- Temporary recordings are deleted after processing.
- Only the latest 10 transcripts are kept in local History.

Once setup finishes, dictation works offline.

## Help

<details>
<summary>Transcripts are inserted without polishing</summary>

Open **Models**. If the engine is starting, wait until the check mark appears. If it shows an error, start it from enginebay and look at its log there.

</details>

<details>
<summary>Right ⌥ does nothing</summary>

typeshit needs Accessibility access to notice a modifier key pressed on its own. Enable it in **System Settings → Privacy & Security → Accessibility**. The shortcut also does not work while a password field is focused, because macOS hides key presses from other apps there.

</details>

<details>
<summary>The mouse button does nothing</summary>

typeshit needs Accessibility access to take over a mouse button. Enable it in **System Settings → Privacy & Security → Accessibility**. Mouse utilities can turn a button into a key press before typeshit sees it. If one manages your mouse, set the button back to its default there. If **Back button** does nothing on your mouse, try **Forward button**: some mice number their side buttons the other way.

</details>

<details>
<summary>Text is copied instead of inserted</summary>

Enable typeshit in **System Settings → Privacy & Security → Accessibility**, then focus an editable text field. If an older permission entry no longer works, remove it and add the installed app from Applications again. You can paste the copied result with **⌘V** meanwhile.

</details>

## Acknowledgements

Powered by [Qwen](https://github.com/QwenLM), [MLX](https://github.com/ml-explore/mlx), [Splash](https://github.com/incoai/splash) and [Strata](https://github.com/Niko1221/Strata). The icon is original artwork; its SVG sources are in `scripts/icon-source`. The polishing rules were informed by the public prompts in [VoiceInk](https://github.com/Beingpax/VoiceInk), [OpenWhispr](https://github.com/OpenWhispr/openwhispr) and [Murmur](https://github.com/paretoimproved/murmur), with original wording for typeshit.
