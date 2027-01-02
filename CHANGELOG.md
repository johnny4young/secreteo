# Changelog

User-visible changes, newest first. Dictation history before Secreteo is in [Portavoz's changelog](https://github.com/johnny4young/portavoz/blob/main/CHANGELOG.md).

## Unreleased

- 🧠 **Cleaner Gemma 4 Polish output**: local Polish and Rewrite now strip Gemma 4 `<|channel>thought...<channel|>` headers and `<thought>` reasoning blocks, keep tags that are part of your own text, and keep your dictation if a block never closes, so raw reasoning tokens do not leak on `llama-server`, `mlx_lm.server`, or older Ollama builds.
- 📦 **Shareable offline packs**: Settings › Text now adds **Packs** to export selected vocabulary, text replacements, and custom Polish recipes as a `secreteo-pack/1` JSON file with optional metadata, and to preview and selectively import packs (plus legacy dictionary backups) without overwriting existing entries.
- 🛡️ **Ollama cloud models are recognized behind a local proxy**: Polish and Rewrite now refuse a cloud model that a proxy serves under a path such as `/ollama/v1`, or that is named another way, such as `model:local`. A server under a path is also refused when `/api/tags` at a parent path of the proxy gives an unreadable answer.
- 🛡️ **No silent switch from your chosen microphone at start**: if it disappears or cannot be selected just as you start dictating, dictation now fails instead of recording from the system default input.
- 🔒 **Safer update installs**: Secreteo now uses Sparkle 2.11.2, which fixes a high-severity flaw in how updates are installed by copies built without a Developer ID signature.
- 🛡️ **Polish accepts more good rewrites with a negation**: it no longer refuses a rewrite that fixes `dont`, `couldnt`, `cant` or `jamas`, writes `idk` as `I don't know`, or turns `he dont know nothing` into `He doesn't know anything`.
- 📖 **Opt-in shared dictionary with Portavoz**: Settings › Text now includes **Share Dictionary With Portavoz** (off by default, with a consent sheet explaining what is shared on this Mac) backed by an owner-only, locked local sync file that you can reset there if it gets damaged. When the shared dictionary has more entries than Secreteo can hold, Settings shows how many are not in use and a slot you free stays free for what you add. Also, **Import Dictionary…** now accepts `portavoz-settings` v1 exports.
- ⌨️ **Typed delivery and optional Return per app profile**: choose **Type** in Settings › Text › Application Profiles to type text instead of pasting it, and optionally **Press Return** after verified insertion in non-terminal apps. Text with line breaks or tabs is still pasted.
- 📋 **Refused voice corrections keep your words**: when the last insertion was already sent, has changed or cannot be read, or its field rejects the change, the phrase you dictated stays on screen with **Copy**.
- ⚡ **Polish for long dictations**: without a recipe, Polish no longer gives up past 2,000 characters. From there it works on finished sentences while you are still talking, with Apple's model or Ollama on Macs with at least 32 GB of memory, and it says so when only part of the text was polished.
- 📝 **Spoken ordinal lists become bulleted lists**: Clean and Polish now format explicit Spanish and English enumerations (such as `primero, … segundo, …`, `first, … second, …`, and `punto uno, … punto dos, …`) as `- ` bullet lines while leaving prose, Literal mode, Code / Terminal mode, and known terminal apps untouched.
- 🔌 **Local OpenAI-compatible servers for Polish**: Settings › Polish now supports LM Studio, `llama-server` / `mlx_lm`, and custom loopback URLs alongside Ollama, each with its own model. Secreteo asks once before using a server other than Ollama, because that server decides where the model runs.
- 🎙️ **Dictate Text in Shortcuts**: a new action listens once, cleans what you said with your Personal Vocabulary and returns the text to your shortcut, without pasting it or touching the clipboard.
- 🩺 **MCP setup checks**: `secreteo-mcp --doctor` reports why an agent cannot read your history and how to fix it, and `--print-config` prints the setup for Claude Code, Cursor or any client that takes JSON.
- ⚡ **Smoother delivery to slow apps**: Reading the caret and the text around it no longer holds up the panel or menu bar while a dictation is pasted into an app that answers slowly.
- ⚠️ **Catches more macOS Dictation shortcut conflicts**: Settings › Dictation › Triggers now also warns when macOS's **Press 🌐 key to** setting starts Dictation, not only when Dictation's own shortcut is set.
- ⚡ **One-shot mode override shortcut**: assign an optional secondary shortcut in Settings › Dictation to dictate a single turn in **Polish** or **Literal** mode without changing your global or per-app mode. The capsule marks active override sessions with `1×`.
- 🔌 **Bounded MCP request size**: `secreteo-mcp` caps incoming stdio requests at 1 MiB, answers oversized lines with a JSON-RPC invalid-request error, and keeps serving subsequent requests.
- 🗂️ **Speech Models shows only Secreteo's models**: Settings › General now lists only the speech models Secreteo uses (no longer showing other apps' models from the shared folder), lets you download Parakeet Ultra directly from the list, and distinguishes Secreteo Dev from release claims.
- 🧠 **Easier Ollama setup and faster Polish**: Settings › Polish now tells a missing Ollama from a stopped one, installs models that fit your Mac's memory, and leaves out embedding-only models. Polish turns thinking off on models that support it.
- ✨ **Clearer Apple Intelligence recovery in Settings**: when Apple Intelligence is off or its on-device model is not ready yet, Settings › Polish now offers **Open Apple Intelligence & Siri Settings** and **Check Again**.

## 1.7.0

- 🛡️ **Rewrite Selection does not read a field that cannot say whether it holds a password**: in apps that report the focused field, it now says so as the rewrite starts, for selections read directly as well as for copies.
- 📋 **A clipboard that cannot be backed up says so**: Rewrite Selection no longer answers "Select some text first" when it is your clipboard that stops the copy.
- 🛡️ **No paste into an app you switched to while Secreteo was saving your clipboard**: dictation now checks the app again after saving it, and keeps your text instead of pasting.
- 🛡️ **Rewrite Selection does not copy from a field you moved to**: if you switch apps or the app quits while Secreteo is still waiting to copy, nothing is copied. Moving to another field, or a field that turns secure, is caught in apps that report which one has focus, and in those nothing is copied while a field will not say whether it holds a password.
- 🛡️ **Unreadable text replacements are never overwritten**: if your saved Text Replacements list cannot be read, Settings › Text now shows a notice with **Reset Text Replacements**, and dictionary imports, Portavoz imports and learned corrections leave the stored value untouched until you reset it. Exporting the dictionary is refused until then, so a backup is never missing them. The import from Portavoz also says when your saved Polish Recipes cannot be read, and keeps them.
- 🔢 **Amounts, `@file` mentions and `literal`**: Clean and Polish write English and Spanish currencies, percentages and model sizes as figures (`twenty dollars and fifty cents` → `$20.50`, `seis mil millones de parámetros` → `6B parámetros`), and leave ranges, approximate counts and other doubtful amounts as heard. Amounts stay in words while **Correct the Last Dictation by Voice** is on. With code tokens kept, `arroba Sources slash Foo punto swift` or `at Foo dot swift` becomes a mention. Say `literal` before a spoken command, address or mention to keep its words, and before an amount at the start of a sentence or after a verb such as `type` or `escribe`. Polish keeps mentions exactly as written, and a rewrite that changes the currency, percent sign or scale of a figure is refused.
- 📖 **Choose which Portavoz dictionary entries to import**: when Vocabulary or Text Replacements has no room for all of them, the import lists the new entries and you pick which ones take the free slots, so an entry you removed no longer takes the slot by itself.
- 🔍 **See what changed in Dictation History**: opening **Original** marks the words that were removed, replaced or added, and offers misheard names and terms as a ready **Teach Replacement**. **Original** no longer appears when only the spaces around the text differ.
- 🌐 **Translate in Rewrite Selection**: on macOS 26 and later, translate a selection between English and Spanish on your Mac, from the card or with **Say how**, and check it before replacing. When a rewrite changes the language, Polish and Rewrite now say so instead of blaming a fact, name or number.
- 💻 **More reliable dictation in terminals**: the Code / Terminal preset adds WezTerm, Kitty, Alacritty and Herdr. In terminals, a live redraw no longer refuses the paste and a trailing line break is removed so it cannot submit a command; spoken correction and edit learning stay off there. Code mode leaves branch names, paths and flags alone, and vocabulary catches near misses of five-letter terms such as `Codex`.
- 🎛️ **Settings and History in motion**: the selected tab and segment slide to the choice, rows ease in and out, and the Settings window follows their height. Every pop-up in Settings and History shares one look, and the lists of one choice show a check beside it. In History, a row's actions appear when the pointer or the keyboard reaches it, deleted rows fade out, Copy answers with a check, and an empty page shows why. Nothing moves under Reduce Motion.
- 🎙️ **Closing punctuation on longer Parakeet dictations**: updated the Parakeet speech runtime (`FluidAudio 0.18.8`) so longer dictations ending in silence keep their final sentence punctuation.
- 🧽 **Deleted text is cleared without a relaunch**: if another app is reading your history while you delete, Secreteo now tries again within the same session to clear the leftover text, instead of waiting for your next delete or launch.
- 🧭 **A livelier menu**: menu rows carry icons, and the header, the capsule and the last-dictation card ease between states instead of jumping. Today's word count rolls to its new value and the week's bars rise when the menu opens. When the menu offers **Turn On Dictation**, that is the one control that turns dictation on, and icon-only buttons in Settings, History and the cards now show a tooltip. Nothing moves under Reduce Motion.
- 📖 **Imports say what did not fit**: importing from Portavoz or a dictionary file now tells you whether vocabulary, text replacements or both are full, or an entry is too long. With a full list the Portavoz import stays in Settings › General, with a button to edit your dictionary, and text replacements can be removed in every Text Mode.
- 🔒 **Safer updates**: Secreteo now uses Sparkle 2.11.1, accepts only a list of updates signed by Secreteo, checks each download before opening it, and refuses installer packages as updates.
- 🔒 **Ollama works behind a proxy**: Polish and Rewrite now connect straight to Ollama on your Mac even when macOS uses a proxy, so your text never passes through it.
- 🖱️ **Buttons answer the pointer**: buttons, tabs, segments and chips in the menu, Settings, History, onboarding and the capsule's cards now respond to hover and press the same way, and History's buttons match the rest of the app. Small text sits on one type scale that never goes below 10 points, and none of it moves under Reduce Motion.
- 🌐 **Website rules in slow tabs**: a browser that takes a moment to answer no longer makes the dictation skip that site's mode or language.
- 🪟 **Website rules in split view**: when Secreteo cannot tell which page holds your field, it uses the browser's profile instead of the first site in the window. The address bar uses it too.

## 1.6.0

- 🧽 **Leftover deleted text is cleared at launch**: if another app was reading your history while you deleted, such as through `secreteo-mcp`, that text could stay in the database's log even after a restart. Secreteo now empties the log when it starts; if something is still reading then, the text stays until a later delete or launch.
- 🛡️ **Safer Rewrite Selection in code editors**: with nothing selected in VS Code it says so instead of offering the current line, a whole line that the editor may have copied on its own is confirmed first and offered as Copy only, and a selection read with ⌘C is checked again before it is replaced.
- 🔒 **Ollama Polish blocks cloud models**: Ollama can run cloud models through its local address, so Settings no longer lists them, and Polish and Rewrite refuse one that was already chosen before sending any text.
- 🛡️ **Polish keeps your amounts and negations**: a rewrite that loses a decimal mark, changes a number word (“cinco mil” to “seis mil”), drops one of several negations or, outside recipes, swaps two amounts is now refused, while “cinco mil” can become “5,000”.
- 🧹 **Spoken layout phrases stay literal inside sentences**: Clean and Polish modes no longer break the line at “una nueva línea de crédito” or “each new line of code”, and a “borra eso” or “olvida eso” that ends the text after only a comma or no pause, as in “Llama hoy, borra eso.”, is now typed instead of deleting.
- 🩹 **Clean mode keeps ordinary “no espera” and “no wait” sentences**: before a repeated preposition or article they now count as a self-correction only after a pause (a comma, or before a preposition also a semicolon, dash or ellipsis).
- ⚡ **Speech model always ready**: **Keep Model in Memory** now defaults to **Always Ready**, which replaces **At Launch** and keeps the model loaded between dictations until memory runs critically low. If a load takes too long, your shortcut works again right away.
- ⏸️ **Hold Space to mute hands-free dictation**: turn on **Hold Space to Mute** in Settings › Dictation › Triggers to pause microphone capture while thinking during a hands-free dictation without inserting spaces or triggering **Stop After a Pause**, while normal typing and quick taps keep their spaces.
- 🌐 **Website rules in any browser**: Settings › Text › Application Profiles › Add Website… now discovers any installed HTTP/HTTPS browser, including beta, developer, and third-party builds outside the curated list.
- ⚠️ **Warns when macOS Dictation shares your double-tap key**: Settings › Dictation › Triggers now warns when macOS Dictation's double-press shortcut uses the same key as **Double-Tap for Hands-Free Dictation**, with a link to Keyboard Settings.
- ⌨️ **Double-tap your modifier key for hands-free dictation**: turn on **Double-Tap for Hands-Free Dictation** in Settings › Dictation › Triggers to start a long dictation with two quick taps of `Fn`, `Right Option`, or `Right Command` and finish it with one tap, without changing hold-to-talk.
- 🎯 **Parakeet listens for your vocabulary**: the final pass on Parakeet and Parakeet Ultra now biases decoding toward your Personal Vocabulary and, in Clean and Polish with **Use Words From Active Window** on, identifiers and names visible in the focused window.
- 🎙️ **Fewer dropped words at dictation boundaries**: updated the Parakeet speech runtime (`FluidAudio 0.18.7`) to repair utterances cut off at audio ends, stray punctuation boundaries, and partially recovered seam gaps.
- 🖥️ **Installs on macOS 15 (Sequoia) and later**: Apple Speech, Apple Intelligence, and on-device translation still need macOS 26, and Secreteo says so in Settings instead of offering them.
- 🪟 **Solid capsule**: Settings › Dictation › Capsule Appearance makes the dictation capsule, its cards and Rewrite Selection solid instead of glass. Increase Contrast now does too, as Reduce Transparency already did.
- ♿ **Clearer Light Mode contrast, keyboard focus, and VoiceOver in Settings**: raised light-mode and Increased Contrast legibility across Settings, History, Vocabulary, model pickers, and Onboarding; added visible focus rings, `Tab` escape from prompt editors, and `Escape` dismissal for search and popovers; and fixed VoiceOver labels, values, and row descriptions so every control announces clearly.

## 1.5.0

- 🚀 **Ready right after first-run setup**: finishing onboarding on a Mac with no other dictation app automatically activates Secreteo for global dictation, lets you test your hold key or shortcut directly on the Try It Here step, and brings Onboarding back to the front when reopening the app.
- 🔒 **MCP and Shortcuts respect retention**: `secreteo-mcp` and the Search Dictations Shortcut no longer return dictations older than your retention window before the next purge.
- 🧰 **Pre-release polish across Settings, Rewrite, Apple Speech and History**: Text Replacements chips and long snippets wrap cleanly inside Settings, Application Profile rows no longer clip in Spanish, re-recording a push-to-talk mouse button pauses the active trigger, cancelling Selection Rewrite while listening stops the microphone, JSON dictionary imports deduplicate before applying limits, `snake_case` vocabulary terms work in Clean mode, Apple Speech stops reliably with vocabulary rewrites and numbers, spoken `"delete that"` clears Paste Last cleanly, History stops spinning if the database cannot open, and Spanish labels (`Editar`, singular `"1 palabra"`, `"Ajustes"`) are consistent across the app.
- 🗣️ **Apple Speech can listen for your vocabulary**: "Prioritize Vocabulary Over Punctuation" makes Apple Speech recognize your Personal Vocabulary as you speak, with less punctuation. It is off by default and may ask to download a second Apple model.
- 🌎 **Apple Speech uses your region**: it prefers your Mac's regional model, or US English and Mexican Spanish when Apple has none for it, over an unrelated one such as New Zealand. If only another region is installed, dictation keeps working with it and Settings offers yours.
- 📖 **Dictionary limits you can see**: Personal Vocabulary shows when it reaches the 100 terms dictation can use, and Text Replacements when it reaches 500, instead of taking entries that never applied or could not be backed up.
- 🎙️ **The right message for a lost microphone**: losing the microphone while the speech model loads no longer blames the model.
- 🌐 **Website rules on deeply nested pages**: in split view, a field far down a complex page keeps its own site's rule.
- 🔌 **MCP answers as JSON text**: clients that read only text now get the same JSON as `structuredContent`.
- 🍎 **Apple Speech finishes after you stop**: on recent macOS versions a dictation with Apple Speech could stay open after you stopped, and one with a pause or a silent end could fail with “unconfirmed live text”.
- ⚡ **Faster microphone start in browsers with website rules**: browser domain detection now runs off the main thread in parallel with starting capture, with per-call Accessibility timeouts bounded to the remaining budget so slow pages cannot delay recording.
- 🔌 **Modernized MCP server**: `secreteo-mcp` now negotiates protocol versions through `2026-07-28`, advertises `readOnlyHint` annotations, titles and output schemas, returns `structuredContent` alongside text results, and responds to `server/discover`.
- 📚 **Portavoz import merges your dictionary**: importing settings from Portavoz now merges Personal Vocabulary and Text Replacements into Secreteo instead of overwriting existing terms and rules, and shows how many entries will be added or skipped at the limit.
- 🎙️ **Reports lost microphone instead of listening forever**: if a microphone disappears mid-dictation and no usable input returns after bounded retries, Secreteo stops retrying and surfaces recovery with any words already heard.
- 🖱️ **Responsive mouse clicks while dictating**: the push-to-talk mouse button listener now runs on its own background thread so main-thread work never delays auxiliary clicks in other apps, and global shortcut hold detection uses a monotonic clock.
- ⏱️ **Faster fallback when the final accuracy pass stalls**: releasing dictation now enforces the 1.5-second limit even when on-device batch inference ignores cancellation, delivering your live transcript on time.
- ⌨️ **Paste and copy on custom keyboard layouts**: `⌘V` and `⌘C` now read the active keyboard layout's Command modifier table directly instead of a hardcoded layout list, fixing delivery on custom layouts that keep shortcuts on QWERTY positions (such as Command-QWERTY and Ukelele bundles).
- 🌐 **Website rules skip embedded iframes**: a field inside a cross-origin iframe, or on a local page, no longer takes the embedded site's rule or another split-view pane's.
- 🗂️ **Settings › Text in four groups**: Text Mode and editing, Application Profiles, Vocabulary, and Text Replacements with **Learn From Your Corrections** and Dictionary Backup beside them.
- 👋 **Clearer first run**: setup's first step ends in one **Turn On Dictation** button, the 🌐 key fix is a row beside the permissions, and the model step says **Download Speech Model** when there is something to download.
- 🩹 **Clean mode keeps real words**: removing fillers no longer deletes `ER`, `uh-huh` or a closing `¿eh?`, and a replacement trigger stays protected after an earlier “scratch that”.
- 📋 **Paste Last keeps Paste Without Polish**: pasting or reinserting the same dictation again no longer drops its original text.
- ⏱️ **Auto-stop survives a device change**: switching microphone or headphones mid-dictation no longer counts the gap as the pause that ends it.
- 🧰 **Settings, history and Rewrite fixes**: the dictionary import message stays visible, a shortcut recorder stops listening when its window closes, a history row that retention already removed can be cleared from the list, the Rewrite card no longer says Copied for a new preview, the stats tooltip names the weekday, and moving Secreteo to Applications relaunches reliably.
- 🔌 **MCP argument errors**: `list_dictations` reports a wrongly typed argument instead of silently returning the first page, and a number too large to read no longer stops the server.
- 🔘 **Turn dictation off from the menu**: the menu's header has a switch for dictation, the 🌐 key fix is a full row, and **Stop Dictating** is no longer cut short by its key hints.
- 🎨 **A quieter look**: the app is now ink and paper, with amber kept for your voice alone; not-sent and delete are rose so they no longer look like links, and the capsule's leading edge lights up while you speak.
- 🌐 **Website profiles inside browsers**: Application Profiles in Settings › Text now support per-domain rules for browsers via **Add Website…**—automatically seeding presets like `github.com` / `linear.app` → Code, `mail.google.com` → Polish (Formal), and `app.slack.com` → Clean when the browser exposes the active page URL over Accessibility (falling back to the browser's app profile otherwise), without requesting Apple Events permission or storing URL paths.
- 🪟 **Active-window vocabulary**: turning on **Use Words From Active Window** in Settings › Text › Vocabulary reads up to 24 technical identifiers, acronyms, and proper names from the focused window's titles, headings, tabs, buttons, links and short labels into session-only memory (skipping password fields, editable text and web page content) to guide Clean and Polish without saving or logging screen text.
- 🎯 **Higher accuracy on release without losing live streaming**: Parakeet and Parakeet Ultra keep streaming words live in the capsule while you speak and run a fast in-memory full-turn pass when you release the trigger (up to 45 seconds), while 8 GB Macs now default to standard Parakeet alongside Lightweight memory.
- 🧹 **Smarter mid-sentence repairs, question marks, and Ollama model hint**: Clean and Polish modes now collapse parallel conversational repairs (`en unit tests, no espera, en smoke tests` → `en smoke tests`, `on Tuesday, actually wait, make it Wednesday` → `on Wednesday`), add question marks to unambiguous direct questions in Spanish and English, and suggest a memory-sized `ollama pull` model in Settings › Polish when Ollama has no models yet.
- 🎙️ **Cleaner seams on longer dictations**: longer dictations with Parakeet and Parakeet Ultra no longer drop stray mid-sentence periods or repeat words across window boundaries, and currency symbols stay intact when the language is Automatic.
- 🛠️ **No crash on launch with the held modifier key**: fixed a crash when Secreteo's background Fn/modifier key listener received its first keyboard event after opening the app.

## 1.4.0

- 🎙️ **Apple Speech profile assets, capsule language badge, and direct recovery paste**: Apple Speech readiness in Settings › Dictation now checks and prepares missing English and Spanish assets for both the global language and Application Profiles (and missing-asset failures name the required language), the dictation capsule shows an inline language badge when an Application Profile overrides the language, and clipboard-blocked recovery cards offer **Paste Without Restoring** alongside Copy, which clears the pasted text from the clipboard afterwards.
- 🌍 **Per-app dictation language and portable dictionary backup**: Application Profiles in Settings › Text now support an optional per-app language override (`Default`, `Automatic`, `English`, or `Spanish`) applied to recognition (including Apple Speech locale selection), translation, and History, and **Dictionary Backup (Export… / Import…)** lets you back up or merge Personal Vocabulary and Text Replacements via a versioned JSON file without overwriting existing entries.
- 🎓 **Faster accent learning**: edits made up to about 13 seconds after a paste still offer **Always write**, spoken corrections match across pause punctuation and accents, confirmed accent corrections join Personal Vocabulary, Text Replacements accepts comma-separated heard variants, and History › Teach Replacement shows up to 24 quick-pick words.
- 🌐 **Spoken URLs and accent-aware Polish**: Clean and Polish assemble spoken web addresses and paths in English and Spanish (`https dos puntos slash slash github dot com slash secreteo` → `https://github.com/secreteo`), Personal Vocabulary joins spoken-dot and accented split terms (`node dot js` → `Node.js`, `guit hub` → `GitHub`), and Polish and Rewrite share short learned replacement pairs with Apple Intelligence and Ollama as accent hints.
- 📝 **Add several vocabulary terms at once**: pasting comma or line separated terms into Personal Vocabulary adds each one and updates the casing of a term you already have.
- 🧠 **Automatic Lightweight memory on 8 GB Macs**: Macs with 8 GB of memory now default to the Lightweight model memory profile so speech weights release quickly when idle (explicit choices in Settings still win).
- 🎯 **Adapts to your accent and learns from corrections**: Personal Vocabulary now matches bilingual phonetic misspellings (like `cubernetis` → `Kubernetes`, `kognosus` → `Cognosos`, `sekretio` → `Secreteo`), Polish guides Apple Intelligence and Ollama on phonetically misheard vocabulary, History rows have a 1-click **Teach Replacement** popover with quick-pick words and vocabulary chips, and turning on **Learn From Your Corrections** in Settings › Text offers a 1-click “Always write” pill when you manually fix a misheard phrase right after pasting.
- 🧹 **Smarter Clean mode without an LLM**: Clean and Polish modes now understand spoken punctuation in English and Spanish (`question mark`, `exclamation mark`, `semicolon`, `open/close parenthesis`, `signo de interrogación`, `punto y coma`, `abrir/cerrar paréntesis`) plus safe clause-discard self-corrections (`scratch that`, `borra eso`, `olvida eso`), while leaving prose mentions and user triggers intact.
- 🧩 **Application Profile presets and Code / Terminal mode**: add one-click Chat, Email (Polish: Formal), and Code / Terminal profiles from Settings › Text › Application Profiles (or pick a known app to seed its preset automatically). Code / Terminal profiles preserve `camelCase`, `snake_case`, CLI flags, inline code, and lowercase shell commands, and a built-in `Code` Polish recipe is available for technical prose.
- 📚 **Personal Vocabulary works everywhere**: terms you add in Settings › Text › Vocabulary now fix spelling and casing with Parakeet (including split compounds like “fast api” → `FastAPI` and close misspellings while leaving real words and URLs alone), guide Apple Intelligence and Ollama in Polish and Rewrite, and stay protected from cursor capitalization.
- 📝 **Multiline voice snippets**: Text Replacements accept multiline blocks (press `⌥↩` in “Type Instead” for a line break) so a spoken trigger can expand a full signature or template.
- 🧭 **Cleaner Settings, menu and setup**: Application Profiles show real app names and icons instead of bundle IDs, Paste the Last Dictation lives under Dictation › Triggers, Model Memory is a single three-way choice (Lightweight, Balanced, At Launch), switching to Apple Speech picks a concrete language instead of Auto and switching back restores it, onboarding flags a 🌐 Fn conflict on step 1 and offers a direct button back to setup on step 3, and the menu subtitle drops internal ownership wording.
- ♿ **Easier to click and drive from the keyboard**: close and skip buttons on the capsule, rewrite card and Accessibility guide have 28×28 pt hit areas, recovery cards support ⌘C to copy, and Text Replacements advance and submit on Return.
- 🔋 **Lighter in the background**: Secreteo wakes your Mac less often while idle and gives memory back sooner when the Mac runs short.
- ⚡ **Dictations in a row start faster**: the voice detector stays loaded between dictations instead of loading again each time.
- ⌨️ **Typing never waits on Secreteo**: with Fn or a modifier as the hold key, keystrokes no longer pause while the app is busy.
- 🛡️ **Interrupted dictations keep your words reachable**: if audio capture fails or your Mac sleeps after words were already recognized, Secreteo opens a recovery card with Copy and Discard and protects those words from being overwritten by another trigger until you dismiss it.
- ⚡ **Short hold-to-talk replies land cleanly**: holding Fn, a modifier or a mouse button for quick replies like “Sí” or “OK” delivers from 0.25 s, and a global shortcut held past half a second delivers on release, instead of cancelling silently.
- 📋 **Faster clipboard return and clearer refusal**: verified pastes restore your previous clipboard ~50 ms after confirmation instead of holding it for 1.5 s, and a clipboard that could not be backed up says why before offering Copy or Reinsert.
- ⌨️ **Cards answer the keyboard**: once a recovery or no-speech card has focus, Return reinserts and Escape discards.
- 🔒 **Safer fallback delivery**: session-stream delivery now checks that the focused element belongs to the frontmost app before pasting, so another app's floating panel cannot receive the text.

## 1.3.0

- 🎧 **Bluetooth headsets keep your first words**: the panel says it is listening only once the microphone hears sound, not while a headset is still switching on.
- 🎧 **Headphones no longer eat the first words**: on a MacBook with Bluetooth headphones as the system microphone, dictation listens through the Mac's own microphone, which starts at once and keeps the headphones' sound; a headset you pick in Settings is still used.
- ⚡ **Text arrives sooner**: when you end a dictation after you have stopped speaking, the words no longer wait a full quarter second before they go out.
- ⚡ **No wait after a macOS update**: Secreteo prepares the speech model when it opens, so the first dictation after updating macOS no longer takes several seconds to start.
- 🔗 **Say web addresses**: “x dot com”, “github punto com” and “w w w dot apple dot com” type `x.com`, `github.com` and `www.apple.com`; Literal mode keeps the words as spoken.
- 🔤 **Auto stays in Spanish and English**: with the language on Auto, short dictations no longer come out in another alphabet, such as Cyrillic.

## 1.2.1

- 🤫 **Dictate, paste, done**: words that reach the app leave nothing on screen, no word count and no “Sent, not verified” notice. Only text that could not be sent still opens its card, and a dictation that could not be saved to your history shows on the menu bar icon for a moment.

## 1.2.0

- 🧭 **Setup says what is missing**: the menu's button is the next step itself (turn on, allow the microphone, allow Accessibility, download the model or try it once) and runs it, and Settings fills that step in.
- 🌐 **Hold Fn to dictate, out of the box**: Fn is the default push-to-talk key, and the menu and Settings point to the macOS 🌐 setting only when it would also react.
- 🫳 **Drag the icon to allow Accessibility**: Allow Accessibility opens the right System Settings list with Secreteo's icon beside it to drag in, and the icon goes away once it is on.

## 1.1.0

- ✍️ **Rewrite Selection is a card in the same dark glass**: your selection quoted in serif, Polish and your recipes as chips, the words you say for “Say how” as you say them, and one Replace button once the preview is ready.
- 💬 **Results the size of their words**: after an insertion the capsule shrinks to a pill that says how many words went where and then leaves. Text that was not sent, was sent without confirmation or held no speech opens a dark card as tall as the words, with Reinsert first when the field can take them again.
- 🗂️ **Settings in five tabs**: Dictation, Text, Polish, History and General, with a readiness header that shows what dictation still needs, shortcuts drawn as keys, and the indicator chosen by picture.
- 📋 **The menu is a small dashboard**: what dictation is doing and who owns it, Dictate with its real keys, the last dictation ready to paste again, today's words over the last seven days, and each row's shortcut.
- 🫧 **The dictation panel is a living capsule**: one dark line under your caret whose light rises with your voice. Words you are still saying appear in italics and stand upright once they are settled, with the elapsed time beside them.
- 📖 **Dictation History reads as a day log**: dictations are grouped under Today, Yesterday and each earlier day, with the time, what happened to the text, the app, the mode, the words and the seconds. The statistics show the words of the period, each app's share and the words of every day, and a search marks where the dictations close in meaning begin.
- 🎛️ **The menu bar icon shows what is happening**: ready, listening, loading the model, polishing, inserted, sent, not sent, or another app handling dictation, each as a face between the two parentheses.
- 👋 **Setup ends with a real first dictation**: the three steps show where you are, the speech model fills a capsule as it downloads and says when it was copied from Portavoz, and the last step shows the key you hold and your words landing in the field.
- 🌒 **The small indicator is just the two parentheses**: 30 × 24 pt under your caret, opening with your voice and showing each state as a face, readable on any background. Click it for the full capsule. Settings can add the elapsed time or a dark backdrop.
- 🎨 **A look of its own**: a new icon, two parentheses keeping one voice, and copper and amber colours across the app.

## 1.0.0

- 🎉 **Secreteo 1.0**: dictation has fully moved over from Portavoz. What has been checked only by tests, and not yet on a real Mac, is listed in the [known limits](https://github.com/johnny4young/secreteo/blob/main/docs/GAPS.md).
- 💻 **Requirements**: Apple silicon. Secreteo has been measured only on an M4 Max with 36 GB of memory; smaller Macs are unmeasured.

## 0.1.2

- ♻️ **Prewarm after memory pressure**: with Prewarm on, a speech model that memory pressure unloaded loads again once the pressure ends, so the next dictation does not wait for it.

## 0.1.1

- 🔎 **Search by meaning in Shortcuts and agents**: Search Dictations and the MCP server's `search_dictations` list the dictations that say the same in other words after the ones that hold your words, as Dictation History does.

## 0.1.0

- 🎙️ **First release**: dictate anywhere on your Mac with a shortcut, Fn or a mouse button. Speech recognition runs on this Mac.
- 🎙️ **Take dictation from the menu**: when no app owns dictation, the menu offers Use Secreteo for Dictation instead of sending you to Settings.
- 🎨 **App icon**: Secreteo has its own icon in Finder, the Dock and the installer.
- ℹ️ **About in Settings**: version, license, the authors of the speech models and a link to the source code, next to the third-party notices.
- 🗂️ **Speech models in Settings**: see each model on this Mac, its size and which other apps use it. Remove, for a model dictation is not using, drops Secreteo's copy only; another app keeps its own.
- ♻️ **Models another app installed**: while dictation uses them, Secreteo keeps its own claim, so that app removing its copy no longer deletes them from under Secreteo.
- 🔒 **Deleted dictations stay deleted**: pressing Retry on an undelivered dictation you already deleted from History no longer saves it again.
- 🎙️ **First dictation**: complete a successful practice before taking ownership or dictating globally; completion survives relaunch without saving the practice words.
- ♻️ **Updates with undelivered words**: an accepted update waits until words that were not pasted are copied or discarded, so they are not lost on relaunch.
- ♻️ **Updates during dictation**: an accepted update's relaunch hook waits for dictation, clipboard cleanup, and pending history and statistics saves before continuing.
- 🎙️ **Sleep while polishing**: a dictation still being polished or translated when the Mac sleeps is cancelled instead of pasting after wake, and its words stay available to copy.
- 🎙️ **Sleep during dictation**: cancel preparation and capture when the Mac sleeps, keep recognized words available to copy, and prevent those cancelled sessions from pasting later.
- 🔎 **Search errors**: cancelled searches can be retried without a false error, and older searches no longer replace the latest error state.
- 🔎 **History search**: keep results ordered and up to date after saving or deleting, and continue indexing older dictations when some cannot be processed.
- 🔎 **Search by meaning**: after the dictations that hold your words, Dictation History lists those that say the same thing in other words, in English or Spanish. It runs on this Mac and uses the language model macOS already has.
- 🎙️ **Shared voice detector**: another app cannot remove Silero while dictation loads it or checks speech, including when a check is being cancelled.
- ♻️ **Shared speech models**: another app cannot remove Parakeet's files while Secreteo is loading or using them.
- 🎙️ **Speech engine**: choose Parakeet, Parakeet Ultra or Apple Speech in Settings. Ultra downloads only when you ask, and dictation uses Parakeet until it is ready. Apple Speech never downloads Parakeet.
- ⏹️ **Faster stop on slow displays**: the audio meter freezes when you press Stop, so the words arrive sooner.
- 🤖 **Agents read your history**: a read-only MCP server ships inside Secreteo. Turn on “Let Agents and Shortcuts Read History” in Settings, then add `/Applications/Secreteo.app/Contents/Helpers/secreteo-mcp` to your MCP client. Clients set up for Portavoz have to be pointed at Secreteo by hand.
- 🗂️ **Text mode per app**: give an app its own text mode, recipe and translation in Settings. Importing from Portavoz brings them too.
- ✍️ **Rewrite the selection**: select text in any app, choose Polish, a recipe or say how, check the preview and press Return to replace it. From the menu, or with ⌃⌥⌘R once you turn it on.
- 📊 **Dictation statistics**: if you turn them on, see dictations, words, speaking time and time saved for the last 7 or 30 days, and where you dictate most. They count, never keep what you said.
- 📶 **Download progress**: Settings shows how much of the speech model has downloaded.
- 🧾 **Polish recipes and translation in Settings**: write your own recipes for Polish, pick one as the default, and translate dictation into English or Spanish as it is pasted.
- 🔎 **Search your dictations**: find a saved dictation by its words, with or without accents, while you type.
- ✨ **Polish**: choose Polish as the text mode, and polish with Apple Intelligence or a model in Ollama, both on this Mac.
- ⚡ **Shortcuts actions**: Dictate and Paste Last Dictation run from Shortcuts, and refuse while another app handles dictation. Search Dictations and Open Dictations read the history you share. Shortcuts built with Portavoz's actions have to be rebuilt with Secreteo's.
- 🗂️ **Dictation history**: save your dictations on this Mac if you turn it on, keep them 7, 30 or 90 days, filter them, and copy or delete them from Dictation History in the menu.
- 📥 **Settings from Portavoz**: import your dictation settings from Portavoz in Settings, after seeing what will change.
- ♻️ **Models from Portavoz**: when Portavoz already downloaded the speech model, Secreteo copies it instead of downloading it again.
- 👋 **First-run setup**: turn on dictation and grant its permissions, prepare the speech model for this Mac, and try it, all in three steps.
- 🪶 **Lighter model check**: checking the speech model at launch no longer takes hundreds of megabytes of memory for a moment.
- 🧠 **Model memory**: free the speech model soon after dictating, or load it at launch so the first dictation starts faster. Secreteo also lets it go when the Mac runs low on memory.
- 📋 **Paste the last dictation with a shortcut**: turn on ⌃⌥⌘V in Settings to paste it again from any app.
- 🎤 **Try dictation in Settings**: dictate into a field inside the app, with no Accessibility permission and nothing saved.
- ⚙️ **Dictation settings**: choose your shortcut, a mouse button or a key to hold, the language, the microphone, and text replacements.
- ⏯️ **Model downloads resume**: an interrupted download continues from the next file instead of starting over.
- 🎙️ **Menu bar app**: Secreteo lives in the menu bar, with Settings and Open at Login.
- 🔄 **Quiet updates**: a new version shows as a menu row, and never interrupts you.
