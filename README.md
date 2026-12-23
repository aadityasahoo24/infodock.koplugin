# Infodock

A landscape dashboard plugin for [KOReader](https://github.com/koreader/koreader). It turns an idle e-reader into a wall or desk display with three pages:

1. **Dashboard:** a large clock and the date, current weather with the next hours and days, upcoming calendar events and countdowns, "On this day" from Wikipedia, and a sun-and-moon arc. By day the sun travels from sunrise to sunset; at night the moon, in its current phase, travels from sunset to the next sunrise.
2. **Gallery:** a new picture every time the page comes up: award-winning landscape photos and famous paintings, full screen. A small note gives the place or painting, the artist or photographer, and a fact from Wikipedia. Hold the screen to hide the note.
3. **News:** headlines from any RSS or Atom feed, next to Wikipedia's "In the news".

![Dashboard](screenshots/page1.png)
![Gallery](screenshots/page2.png)

## Installing

Copy the `infodock.koplugin` folder into KOReader's `plugins/` folder and restart KOReader. On a Kindle that is `koreader/plugins/` on the USB drive.

Open it from **Tools → Infodock**, or assign "Infodock" to a gesture under **Settings → Taps and gestures**.

## Using it

- **Swipe left or right** to change page.
- **Swipe up or down** to change the frontlight.
- **Tap** to open the menu: set your location, a calendar link, countdowns, the news feed, units, page cycling, how often to update, and more.

The screen stays awake while Infodock is open and the device does not suspend, so leave it plugged in. A full e-ink refresh runs every 15 minutes to clear ghosting.

### Gallery

Pictures are Wikimedia Commons "featured pictures" (landscapes, mountains, lakes, waterfalls, beaches, forests, sunsets and coasts, plus featured paintings) and a hand-picked list of famous paintings. Photos fill the screen; paintings are never cropped. Choose landscapes, paintings or both with **Pictures** in the menu, and skip ahead with **Next picture**.

Two pictures are downloaded ahead of time, so a new one shows instantly. Picture lists are cached for a month and downloads are spaced out, to stay well within Wikimedia's limits; if Wikimedia asks Infodock to slow down, it waits 15 minutes.

### Calendar

Paste any public or secret iCal (ICS) link. For Google Calendar, that's **Settings → your calendar → Secret address in iCal format**. Infodock understands all-day and timed events and common repeating events (daily, weekly, monthly and yearly). It doesn't handle exceptions to repeating events (`EXDATE`), and times with a `TZID` are read as the device's local time.

### Countdowns

One per line: a name, then `MM-DD` for a date that repeats every year, or `YYYY-MM-DD` for a one-off date, for example `Mum's birthday 03-14`.

### Clock

If the device's timezone doesn't match the location you chose, a warning appears in the status line.

On a jailbroken Kindle where KOReader runs as root, **Sync clock now** sets the system clock from an NTP server, or from the weather server's time if NTP isn't available. Automatic syncing is off by default (`clock_sync` in `settings/infodock.lua`).

## Compatibility

- Built and tested with KOReader 2026.07. Needs Wi-Fi for the weather, calendar, paintings and news, and a screen that can rotate.
- Tested on a Kindle Paperwhite 3 (firmware 5.16) and in the KOReader desktop emulator.
- Should work on Kobo, PocketBook and other KOReader devices. Keeping the screen awake uses KOReader's own mechanism everywhere, plus `lipc` on Kindle. Reports from other devices are welcome.

## Data sources

No accounts or API keys are needed.

- Weather and place search: [Open-Meteo](https://open-meteo.com/) (CC BY 4.0, free for non-commercial use)
- "On this day" and "In the news": [Wikipedia](https://www.wikipedia.org/) (CC BY-SA 4.0)
- Pictures: [Wikimedia Commons](https://commons.wikimedia.org/) featured pictures. Paintings are public domain; photos are under free licenses (mostly CC BY-SA), and each one shows its photographer and license.
- Picture facts: [Wikipedia](https://www.wikipedia.org/) (CC BY-SA 4.0)
- Default news feed: [BBC News – World](https://www.bbc.co.uk/news/world) RSS, for personal use under the BBC's feed terms. Change it in the menu to any feed you like.
- Weather and moon icons: [Weather Icons](https://erikflowers.github.io/weather-icons/) by Erik Flowers, through the Nerd Fonts symbols font that ships with KOReader

## License

AGPL-3.0-or-later, the same as KOReader. See [LICENSE](LICENSE).
