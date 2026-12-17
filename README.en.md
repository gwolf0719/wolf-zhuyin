<p align="center">
  <img src="docs/images/hero.png" alt="Wolf Zhuyin" width="720">
</p>

<h1 align="center">Wolf Zhuyin（狼注音）</h1>

<p align="center">
  A Zhuyin (Bopomofo) input method for Mac, Dachen keyboard layout.<br>
  Type Chinese and English in one stream without pressing a switch key.<br>
  It learns your habits over time, entirely on this computer: nothing is uploaded.
</p>

<p align="center">
  <a href="https://github.com/gwolf0719/wolf-zhuyin/releases/latest">Latest release</a> ·
  <a href="#install">Install</a> ·
  <a href="#keys">Keys</a> ·
  <a href="#settings">Settings</a> ·
  <a href="#development">Development</a> ·
  <a href="README.md">繁體中文</a>
</p>

---

## What problem it solves

When you write code, documents or messages in Traditional Chinese, the text is full of English words, file names and numbers. With a traditional Zhuyin input method you keep pressing `Shift` or switching input sources; miss one switch and you delete the whole sentence and type it again. Press one wrong Zhuyin key and the whole run turns into garbage.

Wolf Zhuyin takes that work on itself:

- **You just type.** It reads every run of keystrokes both as Chinese and as English, and keeps the most plausible segmentation of the whole sentence.
- **What you typed correctly stays as typed.** It does not rewrite your text on its own. **Only mistakes are fixed**, and fixes it is not sure about go into the candidate window for you to pick.
- **It remembers you.** The characters you picked, the words you use often and the mistakes you make often all make the next result more accurate.

Requires an Apple Silicon Mac running macOS 14 or later.

> The screenshots below are from the Chinese interface.

## Features

<table>
  <tr>
    <td width="50%" valign="top">
      <img src="docs/images/feature-mixed.png" alt="Mixed Chinese and English" width="100%">
      <h3>Mixed Chinese and English, no switching</h3>
      <p><code>ji3m/4Mac283y4</code> comes out as 「我用 Mac 打字」. Punctuation becomes full-width or half-width according to context. A half-typed syllable shows as Zhuyin symbols first, and Chinese that has already appeared does not jump back to English because of the next key. Optionally, a space is added between Chinese and English.</p>
    </td>
    <td width="50%" valign="top">
      <img src="docs/images/feature-correct.png" alt="Typo tolerance" width="100%">
      <h3>Typos are fixed, and you keep the choice</h3>
      <p>Only keystrokes that do not form valid Zhuyin are corrected: swapped order, a missing tone, a neighbouring key, one key too many or too few. Uncertain fixes go into the candidate window (<code>↓</code>). Every time you backspace and retype, it is recorded as a correction; after the same kind of mistake has been seen a few times, unseen cases are fixed too.</p>
    </td>
  </tr>
  <tr>
    <td width="50%" valign="top">
      <img src="docs/images/feature-autosend.png" alt="Automatic commit" width="100%">
      <h3>Forgetting Enter is fine</h3>
      <p>Sentence-ending punctuation (。？！) commits the whole sentence. For a long run without one: past 30 characters, a comma commits what comes before it; at 50 characters without punctuation, only the last short part stays editable. If you switch windows, hit <code>Esc</code> by accident, or the app swallows the composition, you lose one short clause at most. Can be turned off in settings.</p>
    </td>
    <td width="50%" valign="top">
      <img src="docs/images/feature-private.png" alt="Everything stays local" width="100%">
      <h3>Everything stays on your Mac</h3>
      <p>Learning records live only on your computer: you can view, search and delete them. No AI is called by default. The only network connection is one daily check with GitHub for a new version, which is installed only after its signature is verified, and that can be turned off.</p>
    </td>
  </tr>
</table>

### Also

- **Candidate window**: `↓` lists alternatives for the word before the cursor; pick with the number keys. A picked character can be changed again, and picks are remembered per preceding character. A fresh pick is honoured for an hour; after that it only overrides a more common homophone (開新 vs 開心) if it is the one you actually use more. When the cursor is moved back into the composition, the window shows which character it is on (some apps do not draw this themselves). The last entries on the first page are possible typo fixes, the keys as plain English, and the Zhuyin symbols themselves.
- **`↑` jumps to the character it is least sure about**: a close call between homophones, or keys it did not recognise, without stepping there one arrow key at a time.
- **Missing tone**: if you forget the tone, `↓` lists characters of every tone by frequency. If the last syllable after Chinese text has no tone and you press `Enter`, the most common tone is filled in (a lone run of letters or an English word is left alone).
- **Tone pressed before the final**: `qu40` meant as 「片」 becomes 「片」, preferring a result that forms a word with the preceding character (`u/3qu40` → 「影片」), also in the middle of a sentence. If you really want the literal text, press `↓` and pick the second entry. Digits followed by digits or a unit (「是9點」「共8個」) stay as typed.
  - The same applies to a first-tone space pressed too early (`tj /` → 「充」).
  - When the final sits on the comma, period or semicolon key (ㄝ ㄡ ㄤ), "character + punctuation" is too common, so it is only changed when it forms a word with the preceding character (`yj/3ru6,` → 「總結」).
- **Committing without a tone**: for finals on punctuation keys (`ru,`), the most common character 「接」 is committed, not the English letters.
- **A single picked character does not override context**: picking 「各」 once does not change 「一個」 afterwards; picked words of two or more characters still take priority. The first `↓` entry is always what the composition currently shows.
- **Prediction**: while composing, the most likely continuation is suggested; `Tab` applies it and pressing again cycles. Right after a commit, `Tab` predicts the start of the next sentence. Sources are your own typing and the dictionary.
- **On-device model prediction (experimental, off by default)**: on macOS 26 with Apple Intelligence enabled, the built-in model can continue the sentence by meaning. The model is asked twice and a suggestion is shown only when both answers agree. Fully on device.
- **Context-aware choice**: complete words first (明天再說), measure words after numbers (100元), 第 before numbers (第2次), sentence-final particles (go吧).
- **Symbol table**: `\` opens it; the first page holds common symbols, including half-width `[` `]`. Press twice for a backslash. Symbols you use often move forward (stored locally in `symbols.json`).
- **Wrap the selection**: select some text, press `\`, and pick a pair of brackets or quotes (「」『』（）《》【】…) to wrap it.
- **Fix right after committing**: press Backspace immediately after a commit to pull the whole segment back into the composition.
- **Web form autocomplete**: when the composition holds only English letters and digits, a pause of under a second writes it into the field so the page's suggestions can appear; `Enter`, `Esc` and `↓` then go straight to the page. Can be turned off.
- **Learning records**: input menu → 「學習紀錄…」 shows the learned picks, words and typos; you can search them and delete what you do not want. The time of each typo correction is kept locally in `typos-log.tsv` (used by `wolf typos`) and is removed together with the typo entry.

## Install

Run in Terminal:

```bash
curl -fsSL https://raw.githubusercontent.com/gwolf0719/wolf-zhuyin/main/install.sh | bash
```

Then open System Settings → Keyboard → Input Sources → Edit → ＋ → Traditional Chinese, and add 「狼注音」.

> Why not a `.dmg` or `.pkg`? The build has no Apple Developer ID signature, so an app downloaded with a browser is blocked by Gatekeeper. Files downloaded with `curl` are not quarantined, hence the install script.

### Updates

The input method checks GitHub once a day. A download is installed only after its Ed25519 signature is verified, and the new version is swapped in at a moment when you switch input sources.

Check for an update now:

```bash
~/Library/Input\ Methods/WolfZhuyin.app/Contents/MacOS/WolfZhuyin --check-update
```

Turn automatic updates off:

```bash
defaults write tw.foso.inputmethod.WolfZhuyin AutoUpdateDisabled -bool true
```

### Uninstall

Remove 狼注音 from Input Sources in System Settings first, then run:

```bash
pkill -x WolfZhuyin; rm -rf ~/Library/Input\ Methods/WolfZhuyin.app ~/Library/Application\ Support/WolfZhuyin
```

## Keys

| Key | Effect |
|---|---|
| Just type | Chinese or English is decided automatically; punctuation becomes full-width or half-width |
| `Enter` | Commit the composition |
| `。` `？` `！` | Commit the whole sentence without Enter; see above for long runs without punctuation |
| `←` `→` | Move the cursor inside the composition |
| `↑` | Jump to the character the input method is least sure about and open the candidate window; press again for the next one to the left |
| `↓` | Open the candidate window for the word before the cursor, pick with number keys; after punctuation, switch back to the half-width form as typed (「」→ `[]`) |
| `\` | Symbol table; press twice for a backslash |
| `\` with text selected | List bracket and quote pairs to wrap the selection |
| `Tab` | Apply the first prediction; press again for the next (`↑` for the previous). Keep typing to accept, `Esc` or Backspace to drop it. Predictions appear only when confident enough |
| Backspace | Delete one character; a mistyped run of Zhuyin keys is deleted at once. **Right after a commit**: pull the whole segment back into the composition (deletes one character as usual in apps that cannot support it) |
| `Esc` | Close the candidate window, or clear the composition |

## Settings

Input menu → 「狼注音設定…」:

| Option | Default |
|---|---|
| Add a space between Chinese and English | Off |
| Correct Zhuyin typos automatically | On |
| Remember my word choices | On |
| Predict the next words while typing | On |
| Predict with the macOS built-in model (experimental) | Off |
| Commit automatically when a run gets long without Enter | On |
| Pass English straight to web pages | On |
| Automatic updates | On |

## Development

Xcode is not needed, only the Command Line Tools (Swift 6.3).

```bash
swift run wolf type "ji3m/4Mac283y4"   # → 我用Mac打字
swift run wolf steps "因為他不在"        # type key by key and show the composition at each step
make test                               # unit tests, invariant tests, accuracy thresholds
make eval                               # print results for the mixed Chinese/English evaluation set
make install                            # test → build → install into ~/Library/Input Methods → type in a real window
make personal                           # evaluate against your local learning records (they never leave the machine)
scripts/release.sh 0.5.0 "notes"        # release (needs the signing key)
```

```
Sources/WolfEngine/   pure Swift engine (no InputMethodKit): Dachen layout, dictionary, Chinese/English segmentation, composition state machine, learning
Sources/wolf/         command-line tool
Sources/WolfIME/      input method shell (InputMethodKit), candidate window, settings window
Sources/WolfUpdate/   update logic (version comparison, signature verification)
Sources/WolfRelease/  release signing tool
Sources/WolfE2E/      end-to-end test in a real window
App/                  input method bundle configuration and icon
scripts/              packaging, release and e2e scripts that do not need Xcode
Tests/                tests
Eval/                 evaluation sets (dev for tuning, test held out)
Data/mcbopomofo/      Chinese dictionary
docs/decisions.md     decision log (in Chinese)
```

All typing behaviour (keys → composition → commit) lives in the engine's `Composer`; the shell only forwards events, so everything can be verified directly by tests. The evaluation set turns expected sentences back into keystrokes and checks whether the engine restores them. `Eval/test.txt` is a held-out set: only its numbers are reported, and nothing is tuned against it.

Debugging: after `touch ~/Library/Logs/WolfZhuyin.debug`, the input method writes which app it is connected to and whether each keystroke was handled to `~/Library/Logs/WolfZhuyin.log` (never the keys themselves). Delete the file to turn it off.

## License

MIT, see [LICENSE](LICENSE). The Chinese dictionary comes from [McBopomofo](https://github.com/openvanilla/McBopomofo) (MIT), see [Data/mcbopomofo](Data/mcbopomofo/NOTICE.md).
