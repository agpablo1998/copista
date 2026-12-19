# Accuracy: method and results

## Method

`Tests/accuracy/validate.py` renders HTML pages with known content in headless Google Chrome,
saves each as an image cropped like a region capture, reads it with `copista ocr`, and compares
the Markdown with the truth:

- **Tables:** a cell counts only if its text matches exactly.
- **Prose:** character accuracy, by edit distance.
- **Bold and italic:** precision and recall per word.
- **Symbols:** how many were found, and how many were invented.

Chrome is an independent renderer, so the engine is not being tested on its own drawings. The
pages cover Retina and non-Retina scale, light and dark themes, a dozen fonts, bordered, striped
and unruled tables, and nine languages.

```bash
make accuracy
```

## Sets

| Set | Flag | What it is |
| --- | ---- | ---------- |
| tuning | (none) | Tables, prose, lists and code the engine was developed against |
| holdout | `--holdout` | Unseen tables and prose |
| languages | `--languages` | Prose and tables in nine languages |
| styles | `--styles` | Bold and italic, calibration fonts |
| styles-holdout | `--styles-holdout` | Bold and italic, unseen fonts, sizes and dark mode |
| symbols | `--symbols` | Shortcut tables and symbol lines the symbol reader was developed against |
| symbols-holdout | `--symbols-holdout` | Unseen symbol tables, unruled tables, and controls |
| symbols-holdout-b | `--symbols-holdout-b` | A second unseen set, written after the first was used for fixes |

## Results for 0.1.0

| Set | Pages passed | Table cells | Prose | Other |
| --- | ------------ | ----------- | ----- | ----- |
| tuning | 27 of 28 | 541 of 541 | 99.92% | |
| holdout | 27 of 28 | 537 of 538 | 100% | |
| languages | 10 of 11 | 36 of 36 | 99.69% | |
| styles | | | | bold 100% / 99.2%, italic 100% / 94.6% (precision / recall) |
| styles-holdout | | | | bold 99.8% / 96.5%, italic 100% / 97.3% |
| symbols | 13 of 14 | 120 of 120 | 99.65% | 156 of 158 symbols, 0 invented |
| symbols-holdout | 12 of 16 | 192 of 192 | 97.04% | 100 of 102 symbols, 0 invented |
| symbols-holdout-b | 13 of 20 | 229 of 234 | 99.63% | 136 of 139 symbols, 0 invented |

Across the five sets that contain no symbols (125 pages), none is invented.

## How honest are these numbers

- The engine was adjusted after seeing failures in `styles-holdout`, `symbols-holdout` and
  `symbols-holdout-b`, so their current scores are optimistic. The first run on each, before
  any adjustment, is the fairer estimate for new material:
  - `styles-holdout`: bold 97.1% / 94.4%, italic 99.7% / 90.7%.
  - `symbols-holdout`: 173 of 184 cells, 87 of 102 symbols, 1 invented.
  - `symbols-holdout-b`: 222 of 234 cells, 125 of 139 symbols, 6 invented.
- `holdout` and `languages` were never tuned against.
- These are rendered web pages. Real captures add things the suite does not cover: other
  renderers, photographs, low-contrast themes, text over images. Expect lower numbers there.
- Vision is not perfectly repeatable from run to run. The vote across three scales absorbs most
  of that; a page can still flip occasionally.

## Remaining failures

They are listed as known limits in the README: a dropped full stop in code, a lost accent at
non-Retina scale, a Japanese numeral, superscripts, small ✗ and ± at non-Retina scale, and
lines that Vision merges when short lines end near the right margin.
