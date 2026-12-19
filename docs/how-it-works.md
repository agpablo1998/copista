# How Copista works

## The image shortcuts

These hand straight to macOS's own `screencapture` tool, the one behind the built-in
screenshot shortcuts. Copista only decides where the result goes: the clipboard, or a file plus
the clipboard. Global shortcuts are registered with Carbon's `RegisterEventHotKey`, which needs
no Accessibility permission.

## Text capture

`screencapture` saves the selected region to a temporary image, which goes through these steps
(`Sources/copista/OCR.swift` and `Symbols.swift`) and is then deleted.

### 1. Symbols Vision cannot read

Apple's recogniser returns ⌘ as "H", ⇧ as "T" or a Chinese character, and drops others. So
before recognition:

- The image is split into glyphs: ink is found against a local background estimate (a running
  median along each row, then down each column, so striped tables and filled cells do not
  confuse it), and connected shapes are grouped.
- Each glyph is compared with templates of every supported symbol, drawn at start-up from the
  fonts macOS itself falls back to, at several sizes. The comparison is a normalised
  cross-correlation on a 16×16 grid.
- A match must clear a per-symbol threshold **and** beat every ordinary character it could be
  confused with (a "t" for ↑, an "x" for ✗). Thresholds come from the highest score any ordinary
  glyph reached on 125 symbol-free test pages.
- Matches are painted over with a `#` of the right size, which Vision reads reliably, and
  swapped back after recognition. Whether a symbol touches the next word ("⌘C") or stands apart
  ("⏎ Return") is decided from the pixel gap.

### 2. Three readings, one vote

Vision's `RecognizeDocumentsRequest` runs on the image at three scales in parallel. Its errors
depend on glyph size, so they differ between scales. The readings are compared word by word and
cell by cell and the majority wins. A reading with far less text than the best one gets no
vote, because Vision occasionally misses part of an image. In mostly Latin text, a reading with
a stray Cyrillic or Greek look-alike loses to a clean one.

### 3. Tables

When Vision reports a table, its rows and columns are used. It often misses tables drawn
without grid lines, especially on dark backgrounds, and returns loose paragraphs instead. Those
are rebuilt from layout: consecutive rows of text whose pieces fall into the same columns with
clear gutters between them. Two guards keep prose from becoming a table: one column must hold
short entries, and text set in two or three columns of running prose is recognised as such.
A header row Vision left outside its table is put back.

### 4. Bold and italic

Vision reports no font style, so both are measured on each word's pixels:

- **Weight** is twice the ink area divided by the outline length, which is the mean stroke
  width. A word is bold when its strokes are clearly thicker than the regular text of the same
  size and script in the same capture.
- **Slant** is the shear angle that makes the vertical strokes line up into the sharpest
  columns. Seven degrees or more is italic, if the word has enough upright stems to measure.

Emphasis is only reported against plain text: a capture that is entirely bold gets no markers.

### 5. Markdown

Tables are padded so they also read as aligned plain text where Markdown is not rendered, and
numeric columns are right-aligned. Soft-wrapped lines of a paragraph are joined; real line
breaks are kept.

## Speed

A typical region takes 300 to 350 ms on Apple silicon, nearly all of it inside Vision. The
symbol pass adds a few milliseconds. Vision's models are loaded once at start-up so the first
capture is as fast as the rest.
