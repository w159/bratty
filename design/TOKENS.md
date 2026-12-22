# Design tokens

The source is `App/Sources/BrattyTokens/Tokens.swift`. This page records the colors and why.

## Brand

| Name | Hex | Use |
| --- | --- | --- |
| Ink | `#17121F` | the mark's lines on light, icon tile bottom |
| Aubergine | `#2E2140` | icon tile top |
| Cream | `#FFF4E8` | the mark's lines on dark |
| Raspberry | `#FF3D71` | the tongue |
| Fold | `#C41F50` | the crease on the tongue |

`BrattyTokens.Brand` holds the ones the app draws with (`BrattyMark`).

## Accent

Buttons, focus and links. A user override in Settings > Colors wins.

| Token | Light | Dark |
| --- | --- | --- |
| `accent` | `#AE1955` | `#FF94B1` |
| `onAccent` | `#ECEFF4` | `#2E3440` |
| `focusRing` | `#AE1955` at 38% | `#FF94B1` at 38% |

The brand raspberries (`#E0245A` on light, `#FF3D71` on dark) are under 4.5:1 on the app's Nord
grays, so `accent` is a darker shade on light and a lighter one on dark. It must stay at 4.5:1 or
more on the window, sidebar, elevated and selected-row surfaces (`[brand]` checks in
`bratty-apptest --settings`).

## Colors that carry meaning

| Token | Light | Dark | Means |
| --- | --- | --- | --- |
| `stateNeedsInput` | `#37628A` | `#88C0D0` | needs input |
| `stateFailed` | `#A9444E` | `#D57780` | error |
| `stateDone` | `#5A7F43` | `#A3BE8C` | done |

These are not the accent and do not follow it. Each state also has its own glyph or label.

## Unchanged

Surfaces, text, row fills and workspace colors use the Nord palette (MIT, Arctic Ice Studio and
Sven Greb). The terminal theme default is separate from these tokens.

## Themes

With a terminal theme loaded, the color tokens come from `ChromePalette` (`App/Sources/BrattyTokens/ChromePalette.swift`), derived from the theme file and the color overrides in Bratty's config. The values in `Tokens.swift` are the fallback when no theme is loaded. Checks: `App/scripts/apptest.sh --theme`, `--theme-shots D`.
