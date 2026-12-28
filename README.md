# Anime Adventures Result Notification

A small Windows app that tells you when your **Anime Adventures** match on Roblox ends, win or loss. You can use other windows without going back to check the game. This Program works on all modes

![Example win and loss notifications](images/notification-example.png)

## How to use

1. Download `Anime-Adventures-Result-Notification.bat` and double-click it. There is nothing to install.
2. If Windows shows a warning, click **More info**, then **Run anyway**.
3. Click **Test detection** to see a sample notification.
4. Open Roblox and play as usual. A card appears at the top center of your screen when the match ends.

**Don't minimize Roblox**, because its screen can't be read while minimized. Covering it with other windows is fine.

## Buttons and shortcuts

| Action | Result |
| --- | --- |
| Play button on the card | Switches to Roblox |
| X on the card | Closes the card. It also closes by itself after 12 seconds |
| Minimize the app window | The app keeps running in the background, with a green icon near the clock |
| **Ctrl + Alt + N** | Shows or hides the app window |
| X on the app window, or right-click the green icon and choose **Exit** | Closes the app |

![The play button when hovered](images/play-button-hover.png)

## Requirements

- Windows 11. The app has only been tested on Windows 11.
- The OCR built into Windows. If the app says OCR is not installed, open **Settings > Time & language > Language & region** and add **English (United States)**.

## How it works

Anime Adventures Result Notification captures an image of the Roblox window and reads its text with the OCR built into Windows. It doesn't press any keys in the game, touch game memory, or send anything to the internet.

Its logs stay on your own computer, in `%LOCALAPPDATA%\AANotif`. They include text read from your Roblox screen, so check them before sharing them with anyone.

Anime Adventures Result Notification is a fan-made app and is not affiliated with Roblox or Anime Adventures.
