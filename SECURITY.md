# Security policy

## Reporting a vulnerability

Please report security issues privately, not in a public issue:

- **GitHub:** Security tab → **Report a vulnerability** on this repository, or
- **Contact form** on [dangkhoabach.vn](https://dangkhoabach.vn), asking for a private channel.

Include the app version (About PageBay), your macOS version and the steps to reproduce. Please do not attach a
document that holds anyone's private data. You will get a reply within a week. Please give a fix the chance to ship
before you disclose the issue publicly.

## Supported versions

Only the latest release gets security fixes. It reaches you through **Check for Updates…**, or download it from
[apps.dangkhoabach.vn/pagebay](https://apps.dangkhoabach.vn/pagebay).

## Scope

PageBay opens documents from anywhere and handles passwords. These are in scope:

- **Leaving the sandbox:** a document that makes `pdfwork` or `qpdf` reach the network, or write outside the folder of
  its job and the system's cache for `pdfwork`.
- **The original:** any change to a file the user did not choose to replace, or a result written over an existing file
  without being asked.
- **Passwords:** a password that ends up in a log, in the list of running programs or in a file that stays behind; a
  file that says it is protected and is not.
- **Traces:** contents of a document left on disk after the work is done (pages you edit stay in the app's temporary
  folder until PageBay quits, or until its next start after a crash); details that were to be removed still being in the
  result; the place a photo was taken carried into a PDF.
- **Edited text and forms:** words that were replaced still being in the file as text; an answer that shows on the page
  and differs from the one the file holds.
- **Blacking out:** anything that was under a box still being in the new file, as text, as a picture, or in its outline,
  attachments, forms or details.
- **Watched folders:** a file in one that makes PageBay read, move or change anything other than that file and its
  result.
- **Updates:** installing an update that is not signed with the release key.

Out of scope:

- A Mac that is already compromised, or someone using it while it is unlocked.
- Whether a digital signature is valid: PageBay only says that a file has one.
- Showing pages: the small pictures in the window are drawn by macOS, in the app itself.
