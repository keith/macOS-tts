# Changelog

Each release's notes. The release workflow puts the notes for the version
being released on its GitHub release page and in the "Read Me.txt" inside the
download, and refuses to release a version that has no section here.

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
