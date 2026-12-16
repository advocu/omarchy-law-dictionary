# Law Dictionary

A bar widget for the Omarchy shell. Click the icon, type a legal term or a few English words, and read the meaning. It works offline.

![Law Dictionary panel: the Home tab with the search box, five terms of the day and a Shuffle button](preview.png)

This is a historical and linguistic reference, not legal advice.

## Install

```sh
omarchy plugin add https://github.com/advocu/omarchy-law-dictionary --enable
```

The widget goes to the right side of the bar.

## Use

- Search as you type. A term matches by its start, by a variant spelling, or by any later word in it. English words match the first words of a meaning. A small typo is forgiven when nothing else matches.
- A bracketed word is optional: `Finium regundorum (actio)` is found as `finium regundorum` or with `actio`.
- Accents and ligatures make no difference: `aequitas` finds `Æquitas`.
- Under the search box: Home, Famous, A-Z and Quiz. Home shows a short how-to, up to five terms of the day (from the local date) and a Shuffle button. Famous lists about fifty well-known terms, A to Z. A-Z browses by first letter. Quiz shows a term and three meanings; pick the one that matches, then press Next.
- Open a result to read the full meaning. Long meanings scroll. Back returns to the list. Copy puts the term and its meaning on the clipboard.

| Key | Action |
| --- | --- |
| Type | Search |
| Down / Up | Move through a list |
| Enter | Open the selected result (from the search line, the first result, or the first term of the day on Home) |
| Left, Backspace or Esc | Back from a result |
| Esc | Clear the search; on an empty search, close the panel |
| Ctrl+Left / Ctrl+Right | Previous or next tab |

## Privacy

The dictionary ships inside the plugin. The plugin makes no network requests, starts no other programs, and writes no files. A small index loads the first time you open the panel, and the short Famous list the first time you open that tab. The Quiz tab opens the remaining letter files the first time you open it. A letter file loads the first time you open an entry under that letter. Both stay in memory until the shell restarts. Nothing loads, and nothing runs, until the panel is first opened.

## Remove

```sh
omarchy plugin remove io.github.advocu.law-dictionary
```

The plugin writes no files of its own, so removing it leaves nothing behind.

## Check a local copy

```sh
omarchy plugin validate ./omarchy-law-dictionary
qmllint -I "$OMARCHY_PATH/shell" BarWidget.qml Panel.qml
```

## License

The plugin code is MIT licensed. See [LICENSE](LICENSE). The dictionary data is in the public domain; see [DATA-CREDITS.md](DATA-CREDITS.md).
