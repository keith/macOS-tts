# Installing SpeakText

You need a Mac with Apple Silicon (M1 or newer) and macOS 14 or later.

1. **Unzip SpeakText.zip.** Double-click it in your Downloads folder.
2. **Drag SpeakText into your Applications folder.** If asked, choose **Replace**.
3. **Let macOS open it.** SpeakText isn't signed with an Apple developer certificate, so macOS says it is "damaged and can't be opened". It isn't damaged. Open the Terminal app, paste this line and press Return:

   ```
   xattr -dr com.apple.quarantine /Applications/SpeakText.app
   ```

4. **Open SpeakText.**

The first time you use a voice, SpeakText downloads its model (a few hundred MB for Kokoro, the default), so the first sentence takes a minute or two.

To speak text from any app, select it and press **Control-Option-S**. The first time, macOS asks for Accessibility permission: turn SpeakText on in **System Settings**, **Privacy & Security**, **Accessibility**.

## Updating

SpeakText updates itself: it downloads new versions in the background and asks **Restart Now** or **Later**. Updates don't need the Terminal step. Versions up to 1.4.0 can't update themselves, so install the new version over them by hand, once. Your settings and downloaded models are kept.
