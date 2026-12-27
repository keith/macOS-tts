# Changelog

Each release's notes. The release workflow puts the notes for the version
being released on its GitHub release page, and refuses to release a version
that has no section here.

## 1.5.1

- No changes to the app. This version exists to try out automatic updates from 1.5.0.

## 1.5.0

- **The download is a zip.** Unzip it and drag SpeakText to Applications. The first launch still needs the Terminal command in the install steps.
- **Install this one by hand; later ones arrive by themselves.** Updates now come from GitHub, which earlier versions don't check. From this version on, SpeakText downloads updates in the background and asks whether to restart.
- **The macOS voices are removed.** If you used one, SpeakText switches to Kokoro.
- **Clearer Settings.** The two voice models now say what choosing each means, and the "Speed / Quality" slider is now "Speaking Speed", which is all it changes.
- **Libra-TTS and KittenTTS 2 are removed.** If you used one, SpeakText switches back to Kokoro, and their downloaded files (often a few GB) are deleted to free the space. Kokoro and Phonon remain.
- **Installing a model now downloads all of it.** The install finishes by speaking a short test sentence (silently), so the model weights and voice files are fetched then, and your first real sentence starts right away.
- **More disk space back.** SpeakText now also deletes the downloads of every engine it used to offer (Pocket TTS, Supertonic, Qwen3-TTS, Chatterbox, Dia, Bark and others), which could add up to many GB.
- SpeakText is now built for Apple Silicon Macs only, through and through: the Intel code that came with the update framework is gone, which makes the download a little smaller.

## 1.4.0

- **Automatic updates.** SpeakText now checks for updates when it starts and every hour, and downloads them in the background. When an update is ready it asks whether to restart now or later (never while it's speaking); if you choose Later, the update installs the next time you quit. You can also choose **SpeakText → Check for Updates…**. This is the last version you need to install by hand.

## 1.3.0

- **New engine: Phonon 31M** (Gradium), replacing Pocket TTS. It's Pocket TTS's successor, sounds as natural as Kokoro in SpeakText's tests, offers 23 of its best English voices (Delia is the default), and installs in about 200 MB with no PyTorch, so it starts quickly and is much less likely to break when other packages update.
- **New engine: Libra-TTS**, replacing Qwen3-TTS. A multilingual model (16 languages, chosen per sentence) that runs on the Mac's GPU, scored as natural as Kokoro with no misread words, and uses about half the memory of Qwen3-TTS. Its first use downloads about 1 GB.
- **Removed: Supertonic 3.** It was the slowest CPU engine on Macs and is no longer updated.
- If you used Pocket TTS you're switched to Phonon, and Qwen3-TTS users to Libra-TTS; Supertonic users go back to Kokoro. The removed engines' installs are deleted to free disk space.

## 1.2.2

- **Fixed: Pocket TTS stopped working** with an error about `get_vocab_size`. A new release of one of its dependencies (tokenizers 1.0) broke it; SpeakText now installs a compatible version. Existing installs repair themselves the next time you use Pocket TTS.
- **Click a word to start from it.** Click anywhere in the text, then press Speak (or Return) to start from that word: the button reads "Speak from here". While paused, Resume continues where you left off, or click another word and choose "Play from here". Select text to speak just the selection. Clicking at the very start or end still reads everything.
- **More reliable pausing with the macOS voices.** After stopping or restarting speech, SpeakText now uses a fresh speech engine, because a stopped one can stay silent, and the status no longer shows "idle" while new speech is playing.
- Pausing, resuming and restarting are now tested automatically on every build, for both the macOS voices and the AI models.

## 1.2.1

- **Better KittenTTS 2 voices.** All 38 English voices were scored for naturalness, and the 30 best are now offered, best first: new voices include Dante, Frank, Elliot, Serena, Raven, Martha, Otis and Claire. The weakest voices were removed. Bella stays the default; it is tied for the top score.
- **Release notes and install steps in the download.** The disk image and zip now include a "Read Me.txt" with these notes and clearer step-by-step install instructions, including what to do when macOS says the app is "damaged" (it isn't; it's quarantined).

## 1.2.0

- **Fixed:** SpeakText no longer crashes when opening Settings.
- **Word highlighting.** The word being spoken is highlighted in the editor as it plays. Timing is exact for the macOS voices and Kokoro, and closely estimated for the other models.
- **Pause, Resume and Stop.** The status bar always shows clear Speak, Pause, Resume and Stop buttons. Resume, or pressing Return on unchanged text, continues from the same spot.
- **Fixed:** pressing Stop while a model was still generating no longer lets the audio start playing later.
- **Much faster speech.** Models stay loaded between requests, and long text is spoken sentence by sentence, so playback starts after the first sentence. With Kokoro, speech starts in under a second once the model is loaded.
- **Instant repeats and edits.** Each sentence's audio is cached, so repeating text is instant, and after editing a long text only the changed sentences are generated again.
- **Only the best models.** The engines are now Kokoro (default), Pocket TTS, Supertonic 3, Qwen3-TTS and KittenTTS 2. Slower or outdated engines were removed, and their downloads are deleted to free disk space. If you used a removed engine, SpeakText switches to Kokoro.
- **Better default voices.** Each engine now defaults to its best-sounding voice (Kokoro now uses Heart, its highest-rated voice), voice lists are sorted best first, and each engine remembers its own voice.

## 1.1.0

- First downloadable release, with updated speech models and a disk image to install from.
- Known issue: opening Settings crashes the app. Fixed in 1.2.0.
