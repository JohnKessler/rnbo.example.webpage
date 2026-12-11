# Increment.lsp: an automatic numbering tool for AutoCAD LT

A single AutoLISP file that numbers text and block attributes. It works in **AutoCAD LT 2024 or later**, and in full AutoCAD.

- Written in pure AutoLISP. It uses no ActiveX (`vla-`/`vlax-`), no reactors, no Express Tools and no App Store plugin.
- The dialog box is native DCL, which LT 2024+ supports. The script writes the `.dcl` file to your TEMP folder itself, so `Increment.lsp` is the only file you need.
- If dialogs aren't available, every setting is offered at the command line instead, for example on AutoCAD for Mac or with the environment variable `IncrementLspNoDialog` set to `1`.

## Install

1. Copy `Increment.lsp` to a folder of your choice, e.g. `C:\CAD\Lisp`.
2. Add that folder to the trusted locations so AutoCAD doesn't show a security warning: **OPTIONS → Files → Trusted Locations**. Keep `SECURELOAD` at 1.
3. Load it once with `APPLOAD`. To load it in every drawing, add it to the **Startup Suite** (the *Contents…* button in APPLOAD).

## Commands

| Command | What it does |
|---|---|
| `INCR` | Dialog box. Pick the function and all settings, then press OK to run it |
| `INCTXT` | Inserts incremented TEXT one point at a time, or along a curve (Divide / Measure) |
| `INCATT` | Inserts a block and writes the incremented value into an attribute |
| `INCSUF` | Pick a starting text (e.g. `Drawing9`). Each text or attribute you pick next gets the following value: `Drawing10`, `Drawing11`… A setting makes each object add the increment to its own value instead (`A-09` → `A-10`) |
| `INCSEL` | Renumbers: the value inside each selected object is replaced by the running counter and the rest of the text is kept (`V-12 PUMP` → `V-1 PUMP`, `V-2 PUMP`…) |
| `INCADD` | Adds the counter as a prefix or suffix to each selected object, or replaces its text with it |
| `INCAUTO` | Select a window of objects. They are sorted by X/Y and numbered in that order |
| `INCSET` | Changes the settings at the command line without the dialog |

Options while a command is running:

- **Settings** opens the dialog (or the command-line settings) without leaving the command.
- **Undo** reverts the last object and steps the counter back.
- **Copy properties** (a setting): the layer, colour, height and style of the first object you pick are applied to every object after it.
- **Window** (selection commands) selects many objects at once. They are numbered in the sort order.
- **Divide / Measure** (`INCTXT` and `INCATT`) select a line, arc, circle, polyline or spline. The native DIVIDE or MEASURE command works out the points.

When you finish, the **start value moves on to the next value**, so the next run continues where you stopped. Settings are remembered between sessions; they are stored with `SETENV` under the name `IncrementLsp`.

## Value types

| Setting | Example |
|---|---|
| Digits | `1, 2 … 9, 10`; `007 → 008` (leading zeros are kept) |
| Upper / Lower | `A … Z, AA, AB` (spreadsheet-style) |
| Digits + Upper | `A8, A9, B0, B1` |
| Hexadecimal | `0E, 0F, 10` (keeps lower case if you type it) |
| Roman | `I, II, III, IV` (a start value of `1` is accepted and converted) |

Only the **right-most** run of matching characters is incremented. Everything else, such as `P-` in `P-01`, stays as it is. A negative increment counts down. The command stops before going below zero.

## Seeing what will happen

The bottom of the `INCR` dialog has a **What will happen** box. It updates as you change any setting and shows two lines:

- **How**: what you will click (points, a starting text, texts in order, or a window).
- **Result**: an example built from your actual start value, increment, prefix, suffix, separator and action, e.g. `"V-12 PUMP" becomes "V-1 PUMP", the next one "V-2 PUMP"`.

Every command prints the same two lines at the command line when it starts. The prompt then names the exact value the next object will get, e.g. `Insertion point for "P3" [Settings/Divide/Measure/Undo] <exit>:`.

To work faster:

- The cursor starts in **Start value**.
- Pressing Enter in any field is the same as OK.
- Settings you can't use with the chosen function are greyed out.
- The next run continues from where you stopped.

## How the dialog maps to your screenshots

DCL has no tabs, so the four tabs are laid out side by side. The parts that don't apply to the chosen function are greyed out:

- **Attribute tab** → *Block (INCATT)* and *Inserting*
- **Text tab** → *Text properties (INCTXT)* and *Inserting*
- **Selection tab** → *Target objects* and *Action*. Use `INCADD`, or `INCSEL` to renumber.
- **Auto tab** → *Target objects*, *Action* and *Sorting* (Top to bottom, Left to right, …). Use `INCAUTO`.

Objects whose first sort key differs by less than half the text height count as the same row or column, so slightly misaligned text still sorts correctly.

## Limitations

- MTEXT with inline formatting codes (e.g. `\H2.5;`) can confuse value detection. Plain MTEXT works fine.
- Multiline attributes are not supported.
- Objects on locked layers are skipped and reported.
