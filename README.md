# PageBay

![Reading a plan with notes in it, choosing a picture on a page, making a form of a paper form, checking a signature, compressing and converting to Word](docs/screenshots/tour.webp)

A native macOS app (Swift, SwiftUI and AppKit) for the everyday work with PDF files: read them and
write notes in them, put pages together and take them apart, change their text and pictures, fill in
forms and make them, make files small enough to send, make scans searchable, turn them into Word
documents and Excel sheets, turn pictures into PDFs and back, number and stamp pages, sign them with
a certificate and check who signed, black out what others should not read, set passwords and take
out personal details. Everything happens on your Mac, and your originals stay as they are.

<picture><source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/read-dark.webp"><img src="docs/screenshots/read-light.webp" alt="Read a PDF: a page with a highlighted sentence, words written on a picture and an oval around a house, with all notes listed beside it"></picture>

## What it does

- **Read.** One page or two, side by side or running on, as large as you like, in a night look, or
  full screen as slides. Search without typing the accents and still find them, go by the outline
  or small pictures of the pages, print with the notes or without, and have the text read aloud.
- **Write in it.** Highlight, underline, strike out, stick a note, type on the page, draw, put
  shapes, arrows and stamps, and link to a page or a website. All notes are in one list, which can
  be saved as text. Other programs see them as real PDF notes. Change the outline, or let PageBay
  suggest one from the headings, such as *Chương* and *Điều* in a law.
- **Pages.** Drop PDFs, pictures or whole folders and see every page as a sheet of paper, with a
  colour for the file it came from. Drag pages into order, turn them, take them out, undo. Save
  all of them or only the chosen ones as one PDF, or split them: every page its own file, a few
  pages in each, or the ranges you write. Outlines, links and forms come along, and with several
  files each gets its own part of the outline. Crop the margins, put in blank pages, make a page
  twice, or scan a sheet of paper with your iPhone.
- **Edit text and pictures.** Click a paragraph and type. New words take the font of the document,
  or the same one from your Mac where the document's own lacks a letter, and lines break and fill up
  as they did. Change the font, size, colour and alignment, drag a paragraph elsewhere, move what
  stands below it down, or write where there was nothing. Every change is made in the page itself,
  so what you see is what you get. It works on a scan too: the old words are covered in the colour
  of the paper. Find words in the whole document and replace them all in one step. Pictures can be
  moved, turned, made larger, exchanged, added and taken away.
- **Forms.** Fill them in on the page itself, with every Vietnamese accent, going from box to box
  with Tab; sums are worked out as you type. Other programs can read the entries and fill in
  further, or the answers become part of the page. Or make a form: PageBay finds the dotted lines,
  empty squares and empty cells of a paper form and puts a named box on each, and you add and move
  boxes by hand.
- **Compress.** Four levels, each with its size before you press the button, worked out from the
  pictures in your files, and a bar for every page. Or name a limit in megabytes, and PageBay finds
  the best level that stays under it; when nothing does, it says how small the file gets. Text and
  drawings stay sharp: of them only what is there twice goes, and the letters of a font that the
  document never uses.
- **Text.** Makes a scan searchable, so its words can be found, selected and copied, with the
  text recognition of macOS. The page keeps looking the same, and pages that have text already
  are left alone. macOS often mistakes one Vietnamese tone mark for another; PageBay compares
  doubtful words with a list of word pairs and corrects the tone. It also takes a second look at ink
  macOS passed over, such as single figures in a table. The words alone can be saved as a `.txt`
  file.
- **Word, Excel, web.** A `.docx` with real paragraphs, tables, headers, footers, footnotes, stamps
  and pictures, not a text box for every line, whose lines break where they did wherever that is
  possible. An `.xlsx` with every table on a sheet of its own, also one that goes over many pages,
  and its numbers as numbers. A web page in one file, which fits a phone too, or Markdown. Scans are
  read first.
- **Pictures.** Pictures to PDF, on A4 or at their own size, turned upright and searchable if you
  like; every page of a TIFF counts. PDF to JPEG or PNG, at the resolution you choose. The place
  and the camera of a photo do not go into the PDF.
- **Numbers and marks.** Page numbers, headers and footers in six places, a watermark made of words
  or a picture, and your signature, drawn on the trackpad, typed, or from a photo with its paper
  left out. You see them on the page before anything is written, and drag the signature into place.
- **Digital signatures.** See who signed a document, when, and whether it was changed since. Sign
  one yourself with a certificate from a `.p12` file or from your Keychain, with or without a box on
  the page. Signatures already there stay as they are, and PageBay checks its own before it hands
  you the file.
- **Black out.** Draw boxes over names, numbers and faces, or mark every place of a word. What is
  under a box is taken out of the new file, not painted over, and the rest of the page stays sharp.
  PageBay looks at the result as another program would; where it cannot be certain, the page becomes
  a picture with the black in it, and its words are read anew from that picture. The outline,
  attachments, form entries and hidden details stay behind too.
- **Protect and clean.** Set a password (AES-256), and say whether others may print, copy or change
  the document, or remove one you know. Write the title, the author, the subject and the keywords.
  Take out the author, the program, the dates and hidden descriptions, those inside pages and
  pictures too. Make notes, stamps and filled-in boxes part of the page. Convert to PDF/A (2b), the
  kind that archives ask for; a page that would not look the same is kept as a picture with its
  text.
- **Queue.** Many files at once, with the time left. One that fails doesn't stop the others, and
  says why.
- **Watched folders.** PDFs that arrive in a folder, from a scanner for example, are made
  searchable, smaller or into PDF/A by themselves. Results go to a folder inside it. PageBay watches
  while it is open, and can open at login.
- **Shortcuts.** Eleven actions, to put into shortcuts of your own: compress, make searchable, get
  the text, convert to Word, Excel, web or Markdown, put together, split, number, watermark, PDF/A,
  set and remove a password.
- **From Finder.** Open With, the Dock icon, and three entries in the Services menu of chosen
  files: *Put Together with PageBay*, *Make Smaller with PageBay* and *Make Searchable with
  PageBay*.

A result gets a name of its own beside the original, or goes to a folder you choose, and no other
file is ever replaced without asking. If you turn on "Replace the original" in Settings, the
original goes to the Trash once the new file is complete.

It runs in English and Vietnamese, light and dark.

<table>
  <tr>
    <td width="50%"><picture><source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/pages-dark.webp"><img src="docs/screenshots/pages-light.webp" alt="Pages: seventeen pages from four files laid out as sheets of paper, three of them chosen"></picture></td>
    <td width="50%"><picture><source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/edit-dark.webp"><img src="docs/screenshots/edit-light.webp" alt="Edit text: a picture chosen on the page, with its handles, and find and replace beside it"></picture></td>
  </tr>
  <tr>
    <td width="50%"><picture><source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/forms-dark.webp"><img src="docs/screenshots/forms-light.webp" alt="Forms: twenty-two boxes found on a paper form, each named after the words beside it"></picture></td>
    <td width="50%"><picture><source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/sign-dark.webp"><img src="docs/screenshots/sign-light.webp" alt="Digital signatures: who signed the document, when, that it was not changed since, and that the certificate was made by the signer"></picture></td>
  </tr>
  <tr>
    <td width="50%"><picture><source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/compress-dark.webp"><img src="docs/screenshots/compress-light.webp" alt="Compress: four levels with their sizes, and what every page of three files weighs before and after"></picture></td>
    <td width="50%"><picture><source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/text-dark.webp"><img src="docs/screenshots/text-light.webp" alt="Text: pages that have text already, and pages that are still only pictures"></picture></td>
  </tr>
  <tr>
    <td width="50%"><picture><source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/export-dark.webp"><img src="docs/screenshots/export-light.webp" alt="Word, Excel, web: two files, one of them a scan that is read first"></picture></td>
    <td width="50%"><picture><source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/black-dark.webp"><img src="docs/screenshots/black-light.webp" alt="Black out: a name, a telephone number and an address covered in an agreement"></picture></td>
  </tr>
  <tr>
    <td width="50%"><picture><source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/marks-dark.webp"><img src="docs/screenshots/marks-light.webp" alt="Numbers and marks: page numbers and a slanted watermark, seen on the page before anything is written"></picture></td>
    <td width="50%"><picture><source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/protect-dark.webp"><img src="docs/screenshots/protect-light.webp" alt="Protect and clean: set or remove a password, write the title and author, take out the details, make it PDF/A"></picture></td>
  </tr>
</table>

The documents in the pictures were made up.

## Requirements

macOS 14 Sonoma or later, Apple silicon or Intel.

- Developed and tested on an Apple silicon Mac with macOS 27.3. Older versions of macOS have not
  been tried.
- **The Intel build has not been tried on a real Intel Mac**, only under Rosetta.
- Which languages can be read depends on your version of macOS.

## Install

Download the latest version from
[apps.dangkhoabach.vn/pagebay](https://apps.dangkhoabach.vn/pagebay) or from
[Releases](https://github.com/dangkhoabach/PageBay/releases), and drag PageBay to Applications.

- The app is signed with an Apple Development certificate, not a Developer ID, and is not
  notarized, so macOS blocks the first launch. Open it once from
  **System Settings → Privacy & Security → Open Anyway**.
- macOS may ask whether PageBay may read your Desktop, Documents or Downloads folder. It is needed
  to save a result beside a file there.
- Updates arrive through **Check for Updates…**, signed with the release key.

## Privacy

- Your files never leave your Mac. No account, no telemetry, no analytics.
- The only connection is the update check (Sparkle) to `updates.dangkhoabach.vn`, which can be
  turned off.
- The work on your files is done by a separate program in a sandbox that has no network and may
  write only to the folder of its job and to its cache. That folder is deleted when the work is
  done; pages whose text you are changing stay in it until you quit. The pictures of the pages are
  drawn by macOS, in the app itself.
- Passwords are kept in memory only, and never appear in the list of running programs or in a log.
  One you write into a shortcut is kept there by Shortcuts.
- Of a watched folder, PageBay keeps the names of the files it has seen, so that none is done twice.

## Limitations

- A signature you draw, type or photograph is a picture, not a digital signature. Any change of a
  digitally signed file breaks its signatures, so the new file loses them and the original keeps
  them; only signing it once more does not.
- Whether a certificate was called back since is not looked up, because PageBay does not go online for
  your files. A certificate on a USB token works only when macOS shows it in the Keychain, which was
  not tried with a real token. How Adobe Acrobat shows signatures made here was not tried either.
- Editing text works one paragraph at a time. Text does not flow on to the next page, and lines and
  drawings cannot be changed. Text that runs downwards, and scripts such as Arabic and Hindi, are left
  alone.
- Forms made only for Adobe Acrobat (XFA) cannot be filled in, and of the scripts in others only sums
  and the shape of numbers and dates are understood. Look through the boxes PageBay suggests: on
  scans it misses more of them.
- A Word document made from a PDF is a close copy, not the file the PDF came from. Lines and pages
  can break elsewhere, drawings come out as pictures, and formulas can lose their layout.
- An Excel file holds the tables only, unless the document has none. The files made here were looked at
  in LibreOffice and the previews of macOS, not in Microsoft Word and Excel themselves.
- PageBay cannot turn Word documents into PDFs. Word, Pages and TextEdit do that themselves.
- Look through a blacked-out file before you send it. Finding a word needs a page with text, and
  the length of a box can still hint at what was under it.
- PDF/A files are checked against their originals page by page, but not by a validator. In tests 230 of
  232 passed one (veraPDF); in the other two a font lacks a letter that the page asks for.
- Recognised text can be wrong, names and numbers above all. Check them before you quote from a
  scan. Handwriting is not what it is made for.
- A password may use letters without accents, digits and signs only: Preview does not accept others,
  even when they are right.
- Compressing does less for a file without pictures. A letter that a compressed document never used is
  no longer in its font, so when you type it later, a font of your Mac stands in.
- Very unusual files, such as those that break the PDF format on purpose, can look different
  afterwards. The original is there to compare.

## How it works

- **`PageBayCore`** (Swift package): reads what a file is made of, arranges pages, works out and
  applies compression, places the recognised text, finds the paragraphs and tables of a page, sets
  changed text, writes Word, Excel and web documents, checks and makes signatures, and names
  and delivers the results. It is tested headless, against real files it makes itself.
- **`pdfwork`** runs that package as a program of its own, one job after the other, so a damaged
  file can never take the app down with it.
- **[qpdf](https://github.com/qpdf/qpdf)** changes the PDF files themselves. It is built from the
  unmodified source in [`ThirdParty`](ThirdParty) when the app builds.
- **`PageBayApp`** (SwiftUI and AppKit): the window, the queue, the Services and updates.
- Text is recognised by the Vision framework of macOS. The table behind the correction of tone
  marks counts syllables and pairs in Vietnamese laws from the official gazette; see
  [`scripts/build-tone-table.py`](scripts/build-tone-table.py).

## Build from source

Requirements: Xcode 26 or later, and CMake (`brew install cmake`) for qpdf.

```zsh
cp Local.xcconfig.example Local.xcconfig   # then pick a signing identity in it
open PageBay.xcodeproj
```

Tests:

```zsh
./scripts/build-qpdf.sh                    # once, for the package's own tests
cd PageBayCore && swift test && cd ..
xcodebuild test -project PageBay.xcodeproj -scheme PageBayApp -destination 'platform=macOS'
```

The tests draw their own documents and work in temporary folders. A debug build can open on a page
with files and settings of its own, for a look or a screenshot:
`PageBay -page compress -files "/a.pdf:/b.pdf" -settings /tmp/settings.json`.

The app icon is `PageBayApp/Resources/AppIcon.icon`, an Icon Composer document with a default, a
dark and a tinted look; Xcode also makes the icon for macOS 14 and 15 from it.
`swift scripts/generate-app-icon.swift` draws the same picture as PNG files, for use outside the
app.

Releases are built, verified and packaged locally: see [docs/release.md](docs/release.md).

## Forking

Change these before you ship your own build, so it doesn't share data or updates with the
official app:

- `PRODUCT_BUNDLE_IDENTIFIER` in the Xcode project.
- `SUFeedURL` and `SUPublicEDKey` in `PageBayApp/Info.plist`, with your own Sparkle key.

## Security

Please report vulnerabilities privately, as described in [SECURITY.md](SECURITY.md).

## Contributing

Issues are welcome. This is a personal project, so pull requests are read but may not be merged.

## License

[MIT](LICENSE) for the source code. The PageBay name and app icon are not covered by the license;
use your own for a fork.

PageBay contains qpdf (Apache 2.0), libjpeg-turbo (IJG and BSD) and Sparkle (MIT);
their notices are in
[`ThirdPartyNotices.txt`](PageBayApp/Resources/ThirdPartyNotices.txt) and in the app under
Settings.
