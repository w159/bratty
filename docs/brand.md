# Bratty brand guide

Bratty is a real word that ends in tty. Write it "Bratty" in a sentence, and `bratty` as the command and the wordmark.

The line: **The terminal for agents that want attention.**

## The mark

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="../assets/brand/mark-dark.svg">
  <img src="../assets/brand/mark.svg" alt="The Bratty mark: a winking face made of terminal parts" width="160">
</picture>

A face made of terminal parts:

| part | is | means |
|---|---|---|
| the prompt `>` | the winking eye | you are in a terminal |
| the block cursor | the open eye | something is waiting for input |
| the smirk | one curved stroke | the personality |
| the tongue | raspberry, with a fold | the brat |

Use the files as they are. Do not redraw the mark.

## Clear space and smallest size

- Keep a margin around the mark or lockup at least as wide as the cursor block (one sixth of the mark's width).
- Mark alone: at least 20 px (or pt) wide. Below that, use the app icon.
- Lockup (icon tile and wordmark): at least 100 px wide.

## Colours

| name | hex | use |
|---|---|---|
| Ink | `#17121F` | text and line art on light; dark backgrounds |
| Aubergine | `#2E2140` | app icon and tile, dark surfaces |
| Cream | `#FFF4E8` | line art and text on dark |
| Raspberry | `#FF3D71` | accent on dark backgrounds, the tongue |
| Raspberry, on light | `#E0245A` | accent on light backgrounds |
| Fold | `#C41F50` | the crease of the tongue only |

On cream, `#E0245A` is below 4.5:1: use it for large text and graphics, and ink for small text.

Inside the app, colours that carry meaning (needs input, error, done) are not the accent. Token values are in [design/TOKENS.md](../design/TOKENS.md).

## Wordmark

`bratty`, all lowercase, drawn with one round stroke. One crossbar joins the two t's. "bra" is ink on light and cream on dark; "tty" is raspberry. It is drawn as paths, so it needs no font.

## Do and do not

Do:

- pick the light or dark file to match the background;
- use `mark-mono.svg` where only one colour can be printed;
- leave the mark still unless it has just appeared or been clicked.

Do not:

- redraw, stretch, rotate, outline or recolour the mark;
- add shadows, glows or other decoration;
- capitalize the wordmark, or set it in a font;
- loop the animation inside the app. The animated logo is for web pages and the README.

## Voice

Dry, short, confident. One joke per page at most. Never in an error, a permission question, a security text or anything about data. No innuendo: a manager at a bank must be able to read every word aloud.

| where | write | not |
|---|---|---|
| a headline | "The terminal for agents that want attention." | "The ultimate AI-powered terminal experience!" |
| an empty list | "No sessions yet. Run `claude` or `codex` in a pane." | "Crickets... your agents are ghosting you" |
| an error | "Couldn't save the file. The server's copy is unchanged." | "Oops! Somebody's being difficult." |

## Files

All in [`assets/brand`](../assets/brand).

| file | what it is |
|---|---|
| `mark.svg` | the mark, for light backgrounds |
| `mark-dark.svg` | the mark, for dark backgrounds |
| `mark-mono.svg` | one colour (black) |
| `logo.svg`, `logo-dark.svg` | icon tile and wordmark, light and dark |
| `logo-animated.svg`, `logo-animated-dark.svg` | the same, with a wink and a tongue pop |
| `social-preview.svg` | 1280 x 640 banner with the line |
| `make-brand.py` | draws all of the above, plus `icon.svg` for the app: `python3 assets/brand/make-brand.py OUTDIR` |
