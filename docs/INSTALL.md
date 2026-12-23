# Installing SpeakText

You need a Mac with Apple Silicon (M1 or newer) running macOS 14 Sonoma or later.

1. **Open SpeakText.dmg.** Double-click it in your Downloads folder. A window opens showing SpeakText and an Applications folder.
2. **Drag SpeakText onto the Applications folder.** If you're asked about replacing an older copy, choose **Replace**.
3. **Eject the disk image.** In the Finder sidebar, click the eject button next to "SpeakText".
4. **Let macOS open it (first time only).** SpeakText isn't notarized by Apple yet, so the first time you open it, macOS blocks it. You may see *"SpeakText" Not Opened* or *"SpeakText" is damaged and can't be opened*. The app is not damaged: macOS quarantines downloaded apps that Apple hasn't checked. To allow it:
   1. Open **Terminal** (in Applications, inside the Utilities folder).
   2. Copy this line, paste it into Terminal and press Return:
      ```
      xattr -dr com.apple.quarantine /Applications/SpeakText.app
      ```
   3. Open SpeakText from Applications as usual. You won't need to do this again until you install a new version.

   Prefer not to use Terminal? If the message did **not** say "damaged": click **Done**, open **System Settings**, go to **Privacy & Security**, scroll down, click **Open Anyway** next to the SpeakText message, and confirm with your password.
5. **Speak something.** Type or paste text and press Return. The first time you use a voice model, SpeakText downloads it, a few hundred MB for Kokoro (the default). So the first sentence takes a minute or two; after that, speech starts within about a second.
6. **Optional: speak text from any app.** Select text anywhere and press **Control-Option-S**. The first time, SpeakText asks for Accessibility permission. Allow it in **System Settings**, **Privacy & Security**, **Accessibility** by turning on SpeakText.

## Updating

From version 1.4.0, SpeakText updates itself: it downloads new versions in the background and asks **Restart Now** or **Later** when one is ready. If macOS asks whether SpeakText may *find and connect to devices on your local network*, click **Allow**: that's how it reaches the update server. (Clicked Don't Allow? Turn SpeakText on in **System Settings**, **Privacy & Security**, **Local Network**.)

To update by hand, or from a version before 1.4.0, quit SpeakText, then repeat steps 1 to 4 with the new download. Your settings, voices and downloaded models are kept.

## Using the zip instead

SpeakText.zip contains the same app. Double-click it to unzip, drag SpeakText.app into Applications, then continue from step 4.
