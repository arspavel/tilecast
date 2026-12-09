# UX scenario — LSR signage (webOS TV)

> Draft for the LG Content Store submission. Replace the placeholders in `<angle brackets>` before submitting. Written in English because the review is carried out in English.

## 1. About the application

LSR signage Player shows content prepared in the LSR signage web console (images, video, web pages, playlists with a schedule) on a TV. The TV is linked to a server with a short pairing code; after that the app plays the assigned content without user input.

The app has **two ways to be used**:

- **Demonstration mode** — built into the app, needs no server, account or network. Use this mode for the review.
- **Connected mode** — requires the customer's own LSR signage server and an operator account. A reviewer cannot test it without a server; test credentials/server: `<server address, login — fill in only if a test server is provided>`.

## 2. Remote control map

| Key | Setup screen | Playback / demo | Menu |
| --- | --- | --- | --- |
| Up / Down | Moves focus: address field → Connect → Demo mode | Up shows or hides the service information overlay | Moves focus between menu items |
| OK | Presses the focused button / edits the field | Opens the menu | Presses the focused item |
| Back | Returns to the TV Home screen | Returns to the TV Home screen (if information or menu is open: closes it) | Closes the menu (in a confirmation: back to the menu) |
| Magic Remote pointer | Click on a control | Click on the screen opens the menu | Click on an item; click outside the panel closes the menu |

The red key does nothing in this version.

## 3. Test steps

### A. First launch and demonstration mode (no server needed)

1. Launch the app from the Home screen. The **Connect to server** screen opens with the focus on the address field.
2. Press Down twice: focus moves to **Подключить** (Connect), then to **Демонстрационный режим** (Demonstration mode). The focused control is highlighted.
3. Press OK on **Демонстрационный режим**. Four full-screen slides change every 7 seconds.
4. Press OK: the menu opens with **Выйти из демонстрации** (Leave demonstration), **Выйти из приложения** (Exit the app), **Закрыть меню** (Close menu). Use Up/Down to move, Back to close the menu.
5. Press OK, choose **Выйти из демонстрации**: the Connect screen opens again.
6. Press Back on the Connect screen: the app closes and the TV Home screen is shown.

### B. Magic Remote pointer

1. Launch the app, point at **Демонстрационный режим** and click: demonstration starts.
2. Click anywhere on the screen: the menu opens. Click **Выйти из приложения**: the app closes to the Home screen.

### C. Connected mode (only with a server)

1. On the Connect screen enter the server address and choose **Подключить**.
2. The screen shows a pairing code; the operator confirms it in the web console.
3. After confirmation the app plays the assigned content. OK opens the menu: **Служебная информация** (Service information), **Сменить сервер** (Change server), **Сбросить привязку** (Reset pairing, with confirmation), **Выйти из приложения**, **Закрыть меню**.
4. If the server is unreachable, the app shows a message on the screen; Back leaves to the Home screen, OK opens the menu.

## 4. Network, storage, permissions

- Network: requests only to the server address the user types (HTTPS recommended). No third-party services, no analytics, no advertising.
- Data on the TV: the server address, the pairing credential and the last downloaded playlist, kept in the app's local storage. They can be removed with **Сбросить привязку**.
- No camera, microphone, location or account of the TV is used. `requiredACG` is empty.

## 5. Known limitations

- The app does not start automatically after the TV is switched on (webOS does not allow it for third-party apps).
- Large video files are streamed from the server and are not kept on the TV between runs.
- The interface language is Russian; the demonstration texts are in Russian. `<Add English strings here if the English UI is added before submission.>`

## 6. Contact

`<Support e-mail / phone>`
